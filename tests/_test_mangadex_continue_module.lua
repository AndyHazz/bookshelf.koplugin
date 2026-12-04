-- tests/_test_mangadex_continue_module.lua
-- The MangaDex "Continue reading" micro-module: which book it picks from the
-- reading history, how far in it is, what comes next, and where its taps go.
-- Everything is local: no render, tap or signature may start a job.
-- Run from the plugin root: lua tests/_test_mangadex_continue_module.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

local TMP = os.tmpname()
os.remove(TMP)
os.execute("mkdir -p '" .. TMP .. "/books'")

package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
local contexts = {}
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end,
    pgettext = function(c, s) contexts[#contexts + 1] = c .. "|" .. s return s end }
package.loaded["ffi/util"] = { template = function(s, ...)
    local a = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
end }
local settings = {}
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(k) return settings[k] end,
    save = function(k, v) settings[k] = v end,
    flush = function() end,
    generation = function() return 0 end,
}
package.loaded["lib/bookshelf_paths"] = {
    cacheDir = function() return TMP .. "/cache" end,
    settingsDir = function() return TMP .. "/settings" end,
}
package.loaded["lib/bookshelf_home_dir"] = { get = function() return TMP .. "/home" end }
package.loaded["ui/widget/buttondialog"] = { new = function(_s, o) return o end }
package.loaded["ui/widget/confirmbox"] = { new = function(_s, o) return o end }
package.loaded["ui/widget/notification"] = { new = function(_s, o) return o end }
package.loaded["ui/uimanager"] = { show = function() end, close = function() end,
    scheduleIn = function() end, unschedule = function() end, nextTick = function(_s, f) f() end }
package.loaded["lib/bookshelf_scan_progress"] = {
    active = function() return false end, begin = function() return {} end,
    update = function() end, finish = function() end, stopped = function() return false end,
    holdAwake = function() end, reading = function() return false end, liveShelf = function() end,
}
package.loaded["lib/bookshelf_book_repository"] = {
    invalidateWalkCache = function() end,
    buildBookMeta = function(path) return { filepath = path, title = "rec" } end,
}
package.loaded["lib/bookshelf_tab_model"] = { load = function() return {} end }

-- KOReader's history and sidecars.
local hist = {}
package.loaded["readhistory"] = { hist = hist }
local sidecars, opens = {}, 0
package.loaded["docsettings"] = {
    open = function(_s, path)
        opens = opens + 1
        local tb = sidecars[path] or {}
        return { readSetting = function(_x, k) return tb[k] end,
                 saveSetting = function() end, flush = function() end, purge = function() end }
    end,
}

local Store = require("lib/bookshelf_mangadex_store")
local Jobs = require("lib/bookshelf_mangadex_jobs")
local Src = require("lib/bookshelf_mangadex_source")
local Shared = require("lib/bookshelf_mangadex_modules")
Jobs._inline = true
Store._write_now = true

-- Count every job any path tries to start.
local enqueued = 0
local real_enqueue = Jobs.enqueue
Jobs.enqueue = function(...) enqueued = enqueued + 1 return real_enqueue(...) end

-- Widgets the card is built from, as boxes with a size.
local function Widget(kind)
    local cls = { kind = kind }
    cls.new = function(c, o)
        o = o or {}
        o.kind = kind
        -- A class that sizes itself (the kit's widgets) keeps its own.
        if not c.getSize then
            o.getSize = function() return { w = o.max_width or o.width or 20, h = o.height or 20 } end
        end
        if not c.getBaseline then o.getBaseline = function() return 14 end end
        if not c.free then o.free = function() end end
        return setmetatable(o, { __index = c })
    end
    cls.extend = function(c, o) o = o or {} return setmetatable(o, { __index = c }) end
    return cls
end
for _i, n in ipairs({ "ui/widget/verticalgroup", "ui/widget/verticalspan", "ui/widget/horizontalgroup",
        "ui/widget/horizontalspan", "lib/bookshelf_colour_text", "lib/bookshelf_spine_widget",
        "ui/widget/widget", "ui/widget/textboxwidget" }) do
    package.loaded[n] = Widget(n)
end
package.loaded["ui/geometry"] = { new = function(_s, o) return o end }
package.loaded["lib/bookshelf_spine_widget"].badgeOverhang = function() return 0 end
package.loaded["lib/bookshelf_module_kit"] = {
    COLOR_PRIMARY = "P", COLOR_MUTED = "M", CARD_BG = "BG",
    sc = function(p) return function(n) return math.max(1, math.floor(n * (p or 100) / 100 + 0.5)) end end,
    face = function() return {} end,
    shape = function(w, h)
        if not h or h <= 0 then return w >= 300 and "wide" or "square" end
        local r = w / h
        return r >= 1.6 and "wide" or (r <= 0.7 and "tall" or "square")
    end,
    progressBar = function(o) return Widget("bar"):new(o) end,
    fitText = function(o) return Widget("text"):new{ width = o.width, height = 20 } end,
}

local spec = dofile("micromodules/mangadex_continue.lua")
local T = spec._test

-- A title, a few chapters (3 of them held in the chapter list), files on disk.
local MANGA = { id = "m1", title = "Sample Title", authors = { "A" }, status = "ongoing", rating = "safe" }
local SPICY = { id = "m2", title = "Spicy Title", authors = { "B" }, status = "ongoing", rating = "suggestive" }
local function file(name)
    local p = TMP .. "/books/" .. name
    local f = io.open(p, "wb") f:write("x") f:close()
    return p
end
local function chapter(id, num, extra)
    local c = { id = id, chapter = num, volume = nil, pages = 10, lang = "en" }
    for k, v in pairs(extra or {}) do c[k] = v end
    return c
end

local function reset()
    os.execute("rm -rf '" .. TMP .. "/cache' '" .. TMP .. "/settings'")
    Store._reset()
    if T.reset then T.reset() end
    settings = { mangadex_enabled = true }
    for i = #hist, 1, -1 do hist[i] = nil end
    sidecars, opens, enqueued = {}, 0, 0
    Shared._reset()
    local ok = pcall(function() Src._reset() end)
    local _ = ok
end

local function ctxOf(o)
    local c
    c = { width = 400, height = 150, scale = 100, shape = "wide", opens = {},
        set_tap_regions = function(r) c.regions = r end }
    c.open_book = function(p) c.opens[#c.opens + 1] = p end
    for k, v in pairs(o or {}) do c[k] = v end
    return c
end

t.test("spec shape", function()
    eq(spec.key, "mangadex_continue")
    eq(spec.pack, "MangaDex")
    eq(type(spec.available), "function")
    assert(spec.summary and spec.summary ~= "", "summary set")
    eq(spec.on_minute, nil)
    eq(spec.wants_minute_tick, nil)
    eq(spec.min_w, 2)
end)

t.test("picks the newest MangaDex book in history", function()
    reset()
    local a, b = file("a.cbz"), file("b.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    Store.addDownload(chapter("cb", "2"), MANGA, b)
    -- Newest first: a plain epub, chapter A (the older download), chapter B.
    hist[1] = { file = TMP .. "/books/plain.epub", time = 30 }
    hist[2] = { file = a, time = 20 }
    hist[3] = { file = b, time = 10 }
    local p = T.pick(hist)
    eq(p.kind, "chapter"); eq(p.path, a); eq(p.chapter_id, "ca"); eq(p.manga.id, "m1")
    eq(p.entry, hist[2])
end)

t.test("skips a title above the content setting", function()
    reset()
    local a, b = file("a.cbz"), file("b.cbz")
    Store.addDownload(chapter("cs", "5"), SPICY, a)
    Store.addDownload(chapter("cb", "2"), MANGA, b)
    hist[1] = { file = a, time = 20 }
    hist[2] = { file = b, time = 10 }
    settings.mangadex_rating = "safe"
    eq(T.pick(hist).path, b)
    hist[2] = nil
    eq(T.pick(hist), nil)
end)

t.test("a chapter inside a volume resolves to the volume file", function()
    reset()
    local v = file("vol3.cbz")
    Store.addVolume(MANGA, "3", v, { title = "Vol 3", pages = 30, ranges = {
        { id = "c7", chapter = "7", start = 1 }, { id = "c8", chapter = "8", start = 11 } } })
    hist[1] = { file = v, time = 5 }
    local p = T.pick(hist)
    eq(p.kind, "volume"); eq(p.volume, "3"); eq(p.path, v)
end)

t.test("progress reads the sidecar once per history signature", function()
    reset()
    local a = file("a.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    sidecars[a] = { percent_finished = 0.45 }
    hist[1] = { file = a, time = 10 }
    local m = T.model(hist)
    eq(m.pct, 0.45); eq(m.finished, false)
    eq(opens, 1)
    Store.bump()                       -- the store moved, the history did not
    T.model(hist)
    eq(opens, 1)
    hist[1] = { file = a, time = 11 }  -- read again
    T.model(hist)
    eq(opens, 2)
end)

local function held(chapters) Store.putChapters("m1", { chapters = chapters }) end

t.test("finished chapter offers the next one on the device", function()
    reset()
    local a, b = file("a.cbz"), file("b.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    Store.addDownload(chapter("cb", "2"), MANGA, b)
    held({ chapter("ca", "1"), chapter("cb", "2") })
    sidecars[a] = { percent_finished = 1, summary = { status = "complete" } }
    hist[1] = { file = a, time = 10 }
    local m = T.model(hist)
    eq(m.finished, true)
    local n = T.nextOf(m.pick)
    eq(n.on_device, true); eq(n.path, b); eq(n.label, "Chapter 2")
    local ctx = ctxOf()
    spec.on_tap(ctx)
    eq(ctx.opens[1], b)
    eq(enqueued, 0)
end)

t.test("next not downloaded offers a book record, no job", function()
    reset()
    local a = file("a.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    held({ chapter("ca", "1"), chapter("cb", "2") })
    hist[1] = { file = a, time = 10 }
    local n = T.nextOf(T.pick(hist))
    eq(n.on_device, false)
    eq(n.book.md_chapter, "cb")
    eq(enqueued, 0)
end)

t.test("caught up and completed", function()
    reset()
    local a = file("a.cbz")
    local done = {}
    for k, v in pairs(MANGA) do done[k] = v end
    done.status = "completed"
    Store.addDownload(chapter("ca", "1"), done, a)
    held({ chapter("ca", "1") })
    hist[1] = { file = a, time = 10 }
    local n = T.nextOf(T.pick(hist))
    eq(n.caught_up, true); eq(n.completed, true)
    eq(T.nextLine(n), "Caught up, series completed")
end)

t.test("a stored status change refreshes the card; a size fill does not", function()
    reset()
    local a = file("a.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    held({ chapter("ca", "1") })
    hist[1] = { file = a, time = 10 }
    -- The record is held by the store alone, as after a list landing.
    Store.dl_manga[MANGA.id] = nil
    local ongoing = {}
    for k, v in pairs(MANGA) do ongoing[k] = v end
    ongoing.status = "ongoing"
    Store.putLevel("lv", { items = { ongoing }, total = 1 })
    local m1 = T.model(hist)
    local done = {}
    for k, v in pairs(ongoing) do done[k] = v end
    done.status = "completed"
    Store.putLevel("lv", { items = { done }, total = 1 })
    local m2 = T.model(hist)
    assert(m1 ~= m2, "status change must rebuild the card")
    eq(T.nextLine(m2.next), "Caught up, series completed")
    -- The same record again changes nothing.
    Store.putLevel("lv", { items = { done }, total = 1 })
    assert(T.model(hist) == m2, "an unchanged record must not rebuild")
    -- Sizes alone are not shown here.
    Store.dl_manga[MANGA.id] = nil
    Store.downloads[next(Store.downloads)].bytes = nil
    Store.fillSizes(5)
    assert(T.model(hist) == m2, "a size fill must not rebuild the card")
end)

t.test("no chapters held gives no next line", function()
    reset()
    local a = file("a.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    hist[1] = { file = a, time = 10 }
    eq(T.nextOf(T.pick(hist)), nil)
end)

t.test("tap on next not on device opens the download choice", function()
    reset()
    local a = file("a.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    held({ chapter("ca", "1"), chapter("cb", "2") })
    hist[1] = { file = a, time = 10 }
    local seen
    local real_open = Src.open
    Src.open = function(book) seen = book return true end
    local ctx = ctxOf({ tapped_region = "next" })
    local ok, err = pcall(spec.on_tap, ctx)
    Src.open = real_open
    assert(ok, err)
    eq(seen.md_chapter, "cb")
    eq(#ctx.opens, 0)
    eq(enqueued, 0)
end)

t.test("nil region resumes, or goes next when finished", function()
    reset()
    local a, b = file("a.cbz"), file("b.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    Store.addDownload(chapter("cb", "2"), MANGA, b)
    held({ chapter("ca", "1"), chapter("cb", "2") })
    sidecars[a] = { percent_finished = 0.3 }
    hist[1] = { file = a, time = 10 }
    local ctx = ctxOf()
    spec.on_tap(ctx)
    eq(ctx.opens[1], a)
    -- Finished: the same tap goes on.
    sidecars[a] = { percent_finished = 1, summary = { status = "complete" } }
    hist[1] = { file = a, time = 11 }
    ctx = ctxOf()
    spec.on_tap(ctx)
    eq(ctx.opens[1], b)
    -- The book region always resumes.
    ctx = ctxOf({ tapped_region = "book" })
    spec.on_tap(ctx)
    eq(ctx.opens[1], a)
end)

t.test("the sample title carries a context", function()
    reset()
    contexts = {}
    assert(spec.render(ctxOf({ preview = true })), "preview renders")
    local seen = table.concat(contexts, ",")
    assert(seen:find("sample manga|Title", 1, true), seen)
end)

t.test("a cover landing does not rebuild the card; a download or chapter list does", function()
    reset()
    local a = file("a.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    held({ chapter("ca", "1"), chapter("cb", "2") })
    hist[1] = { file = a, time = 10 }
    local m = T.model()
    assert(m.pick, "picked")
    Store.coverArrived("m1", "c.jpg")
    Store.bump()
    assert(T.model() == m, "same model after a store change elsewhere")
    held({ chapter("ca", "1"), chapter("cb", "2"), chapter("cc", "3") })
    local m2 = T.model()
    assert(m2 ~= m, "a new chapter list rebuilds")
    Store.addDownload(chapter("cb", "2"), MANGA, file("b.cbz"))
    assert(T.model() ~= m2, "a new download rebuilds")
end)

t.test("render enqueues nothing and states render", function()
    reset()
    -- Off.
    settings.mangadex_enabled = false
    assert(spec.render(ctxOf()), "off state renders")
    settings.mangadex_enabled = true
    -- Empty history.
    assert(spec.render(ctxOf()), "empty state renders")
    -- Preview with nothing read: a sample.
    assert(spec.render(ctxOf({ preview = true })), "preview renders")
    -- A card, wide, stacked, and in the start menu (no height).
    local a = file("a.cbz")
    Store.addDownload(chapter("ca", "1"), MANGA, a)
    held({ chapter("ca", "1"), chapter("cb", "2") })
    sidecars[a] = { percent_finished = 0.3 }
    hist[1] = { file = a, time = 10 }
    local wide = ctxOf()
    assert(spec.render(wide), "wide card renders")
    local ids = {}
    for _i, r in ipairs(wide.regions) do ids[r.id] = true end
    assert(ids.book and ids.next, "book and next regions declared")
    assert(spec.render(ctxOf({ shape = "square", width = 300, height = 300 })), "stacked renders")
    assert(spec.render(ctxOf({ height = false, max_height = 160 })), "start menu renders")
    assert(spec.render(ctxOf({ preview = true })), "preview with history renders")
    eq(enqueued, 0)
end)

t.test("a title above the content setting is gone from the card", function()
    reset()
    local a = file("a.cbz")
    Store.addDownload(chapter("cs", "5"), SPICY, a)
    hist[1] = { file = a, time = 10 }
    settings.mangadex_rating = "suggestive"
    eq(T.model(hist).pick.path, a)
    settings.mangadex_rating = "safe"
    eq(T.model(hist).pick, nil)
end)

t.done()
