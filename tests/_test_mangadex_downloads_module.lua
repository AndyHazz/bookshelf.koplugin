-- tests/_test_mangadex_downloads_module.lua
-- The MangaDex "Downloads" micro-module: what is on the device, its size, the
-- download queue and the reading updates waiting to go up.
-- Nothing but the sync tap may reach the network; older downloads' sizes are
-- filled after a render, a batch at a time, never in it.
-- Run from the plugin root: lua tests/_test_mangadex_downloads_module.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

local TMP = os.tmpname()
os.remove(TMP)
os.execute("mkdir -p '" .. TMP .. "/books'")

package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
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
local scheduled = {}
package.loaded["ui/uimanager"] = { show = function() end, close = function() end,
    scheduleIn = function(_s, _t, f) scheduled[#scheduled + 1] = f end,
    unschedule = function() end, nextTick = function(_s, f) f() end }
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
package.loaded["readhistory"] = { hist = {} }
package.loaded["docsettings"] = {
    open = function() return { readSetting = function() end, saveSetting = function() end,
        flush = function() end, purge = function() end } end,
}

-- A file system of made-up files, counting every look at it.
local files, stats, sizes = {}, 0, 0
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, what)
        stats = stats + 1
        if what == "size" then sizes = sizes + 1 end
        if files[path] then
            if what == "mode" then return "file" end
            if what == "size" then return files[path] end
            return { mode = "file", size = files[path] }
        end
        local pre = path .. "/"
        for p in pairs(files) do
            if p:sub(1, #pre) == pre then return what == "mode" and "directory" or { mode = "directory" } end
        end
        return nil
    end,
    dir = function(path)
        stats = stats + 1
        local names, pre = { ".", ".." }, path .. "/"
        for p in pairs(files) do
            if p:sub(1, #pre) == pre and not p:sub(#pre + 1):find("/") then names[#names + 1] = p:sub(#pre + 1) end
        end
        local i = 0
        return function() i = i + 1 return names[i] end
    end,
    mkdir = function() return true end,
}

local Store = require("lib/bookshelf_mangadex_store")
local Jobs = require("lib/bookshelf_mangadex_jobs")
local Src = require("lib/bookshelf_mangadex_source")
local Shared = require("lib/bookshelf_mangadex_modules")
Jobs._inline = true
Store._write_now = true

local enqueued = 0
local real_enqueue = Jobs.enqueue
Jobs.enqueue = function(...) enqueued = enqueued + 1 return real_enqueue(...) end
local pending = 0
Jobs.pending = function(lane) return lane == "download" and pending or 0 end

-- Widgets as boxes with a size; every text drawn is kept.
local texts = {}
local function Widget(kind)
    local cls = { kind = kind }
    cls.new = function(c, o)
        o = o or {}
        o.kind = kind
        if o.text then texts[#texts + 1] = o.text end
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
package.loaded["lib/bookshelf_module_kit"] = {
    COLOR_PRIMARY = "P", COLOR_MUTED = "M", CARD_BG = "BG",
    sc = function(p) return function(n) return math.max(1, math.floor(n * (p or 100) / 100 + 0.5)) end end,
    face = function() return {} end,
    isStrip = function(w, h) return h and h > 0 and w >= h * 2.4 or false end,
    fitText = function(o) texts[#texts + 1] = o.text return Widget("text"):new{ width = o.width, height = 20 } end,
}

local spec = dofile("micromodules/mangadex_downloads.lua")
local T = spec._test
local Account = require("lib/bookshelf_mangadex_account")
local signed = true
Account.signedIn = function() return signed end

local online
local real_online = Src.whenOnline
Src.whenOnline = function(fn) online = online + 1 fn() end

local function reset()
    os.execute("rm -rf '" .. TMP .. "/cache' '" .. TMP .. "/settings'")
    files = {}
    Store._reset()
    T.reset()
    settings = { mangadex_enabled = true }
    signed, enqueued, online, pending, stats = true, 0, 0, 0, 0
    scheduled, texts = {}, {}
    Shared._reset()
    pcall(function() Src._reset() end)
end

local function manga(id, rating) return { id = id, title = "Title " .. id, authors = { "A" }, rating = rating or "safe" } end
local function chapter(id, n) return { id = id, chapter = tostring(n), pages = 10, lang = "en" } end
-- add(chapter_id, manga, bytes) -- a downloaded chapter, its file present.
local function add(cid, m, bytes)
    local path = TMP .. "/books/" .. m.id .. "/" .. cid .. ".cbz"
    files[path] = bytes or 1000
    Store.addDownload(chapter(cid, 1), m, path, bytes)
end
local function ctxOf(o)
    local c
    c = { width = 400, height = 200, scale = 100, refresh = function() end,
          set_tap_regions = function(r) c.regions = r end }
    for k, v in pairs(o or {}) do c[k] = v end
    return c
end
local function drawn(s)
    for _i, x in ipairs(texts) do if tostring(x):find(s, 1, true) then return true end end
    return false
end

t.test("spec shape", function()
    eq(spec.key, "mangadex_downloads")
    eq(spec.pack, "MangaDex")
    eq(type(spec.available), "function")
    assert(spec.summary and spec.summary ~= "", "summary set")
    eq(spec.on_minute, nil)
    eq(spec.wants_minute_tick, nil)
end)

t.test("counts match the Downloaded shelf", function()
    reset()
    settings.mangadex_rating = "safe"
    add("a1", manga("a"), 100); add("a2", manga("a"), 100)
    add("s1", manga("s", "suggestive"), 100)
    local m = T.model()
    eq(m.titles, 1); eq(m.books, 2)
    local recs = Src.fetch({ list = "downloaded" }, nil, 0, 500)
    local books = 0
    for _i, r in ipairs(recs) do books = books + (r.book_count or 0) end
    eq(#recs, m.titles); eq(books, m.books)
end)

t.test("volumes and chapters both count as books", function()
    reset()
    local m1 = manga("a")
    local vpath = TMP .. "/books/a/vol1.cbz"
    files[vpath] = 5000
    Store.addVolume(m1, "1", vpath, { title = "Vol 1", pages = 100, bytes = 5000 })
    add("c1", m1, 100); add("c2", m1, 100)
    local m = T.model()
    eq(m.books, 3); eq(m.titles, 1); eq(m.bytes, 5200); eq(m.unknown, 0)
end)

t.test("size wording", function()
    eq(T.size(0), "0 MB")
    eq(T.size(320 * 2 ^ 20), "320 MB")
    eq(T.size(1.4 * 2 ^ 30), "1.4 GB")
    eq(T.size(2 * 2 ^ 30), "2 GB")
    reset()
    add("a1", manga("a"), 100); add("a2", manga("a"))   -- one without a size
    assert(T.model().unknown > 0)
    spec.render(ctxOf())
    assert(drawn("+"), "an unknown size shows +")
end)

t.test("queue from the download lane", function()
    reset()
    add("a1", manga("a"), 100)
    pending = 3
    eq(T.model().queue, 3)
    spec.render(ctxOf())
    assert(drawn("Downloading: 3 left"), "queue line")
    -- Nothing on the device yet, but queued: the card, not the empty one.
    reset()
    pending = 2
    eq(T.model().state, "ok")
end)

t.test("sync line only when signed in and sync on", function()
    reset()
    add("a1", manga("a"), 100)
    Store.queueRead("a1", "a", true)
    Store.queueStart("a", "reading")
    eq(T.model().pending_sync, 2)
    local c = ctxOf()
    spec.render(c)
    assert(drawn("Tap to send 2 reading updates"), "sync bubble")
    local ids = {}
    for _i, r in ipairs(c.regions) do ids[r.id] = true end
    assert(ids.sync, "sync region")
    signed = false
    eq(T.model().pending_sync, 0)
    signed = true
    settings.mangadex_sync_read = false
    eq(T.model().pending_sync, 0)
end)

t.test("tap on sync is the only network path", function()
    reset()
    add("a1", manga("a"), 100)
    local synced = 0
    local real = Src.syncNow
    Src.syncNow = function(force) if force then synced = synced + 1 end end
    spec.on_tap(ctxOf({ tapped_region = "sync" }))
    eq(online, 1); eq(synced, 1)
    package.loaded["lib/bookshelf_tab_model"].load = function() return {} end
    spec.on_tap(ctxOf({}))
    Src.syncNow = real
    eq(online, 1); eq(synced, 1)
    eq(spec.keep_open({ tapped_region = "sync" }), true)
    eq(spec.keep_open({}), false)
end)

t.test("nil tap opens or offers the Downloaded shelf", function()
    reset()
    add("a1", manga("a"), 100)
    local selected
    local bw = { _selectChip = function(_s, id) selected = id end }
    package.loaded["lib/bookshelf_tab_model"].load = function()
        return { { id = "t1", source = { kind = "mangadex", list = "downloaded" } } }
    end
    spec.on_tap(ctxOf({ bw = bw }))
    eq(selected, "t1")
    package.loaded["lib/bookshelf_tab_model"].load = function() return {} end
    local shown = {}
    local UIManager = package.loaded["ui/uimanager"]
    local real_show = UIManager.show
    UIManager.show = function(_s, w) shown[#shown + 1] = w end
    selected = nil
    spec.on_tap(ctxOf({ bw = bw }))
    UIManager.show = real_show
    eq(selected, nil)
    assert(shown[1] and shown[1].text:find("Downloaded manga", 1, true), "offers the shelf")
    eq(online, 0); eq(enqueued, 0)
end)

t.test("legacy sizes are filled in batches after render, never in it", function()
    reset()
    local m1 = manga("a")
    for i = 1, 23 do add("c" .. i, m1) end      -- 23 without a size
    Store.downloadCount()                        -- the index is loaded
    stats = 0
    local redraws = 0
    local ctx = ctxOf({ refresh = function() redraws = redraws + 1 end })
    spec.render(ctx)
    eq(stats, 0)
    eq(#scheduled, 1)
    spec.render(ctx)
    eq(#scheduled, 1)                            -- one at a time
    -- Each step: up to ten stats, then the next step by itself while the
    -- card is watched, with no redraw until the last.
    sizes = 0
    table.remove(scheduled, 1)()
    eq(sizes, 10)
    eq(T.model().unknown, 13)
    eq(#scheduled, 1)
    eq(redraws, 0)
    sizes = 0
    table.remove(scheduled, 1)()
    eq(sizes, 10)
    eq(#scheduled, 1)
    eq(redraws, 0)
    sizes = 0
    table.remove(scheduled, 1)()
    eq(sizes, 3)
    eq(T.model().unknown, 0)
    eq(#scheduled, 0)
    eq(redraws, 1)                               -- once, at the end
    spec.render(ctx)
    eq(#scheduled, 0)
    texts = {}
    spec.render(ctx)
    assert(not drawn("counting"), "no counting hint once done")
end)

t.test("the size back-fill stops when the card is gone", function()
    reset()
    for i = 1, 23 do add("c" .. i, manga("a")) end
    Store.downloadCount()
    local ctx = ctxOf()
    spec.render(ctx)
    eq(#scheduled, 1)
    Shared._reset()                              -- no card watched any more
    table.remove(scheduled, 1)()
    eq(#scheduled, 0)
    eq(T.model().unknown, 13)
end)

t.test("a cover landing does not recount; a download does", function()
    reset()
    add("a1", manga("a"), 100)
    local calls, real = 0, Store.downloadedManga
    Store.downloadedManga = function(...) calls = calls + 1 return real(...) end
    T.model()
    eq(calls, 1)
    Store.coverArrived("a", "c.jpg")
    Store.bump()
    T.model()
    eq(calls, 1)
    add("a2", manga("a"), 100)
    eq(T.model().books, 2)
    eq(calls, 2)
    Store.downloadedManga = real
end)

t.test("a stored rating change recounts", function()
    reset()
    settings.mangadex_rating = "safe"
    add("s1", manga("s", "safe"), 100)
    Store.dl_manga["s"] = nil
    Store.putLevel("lv", { items = { manga("s", "safe") }, total = 1 })
    eq(T.model().titles, 1)
    Store.putLevel("lv", { items = { manga("s", "erotica") }, total = 1 })
    eq(T.model().titles, 0)
end)

t.test("a size fill leaves dl_gen alone but recounts the sizes", function()
    reset()
    add("a1", manga("a"))
    add("a2", manga("a"))
    for _id, d in pairs(Store.downloads) do d.bytes = nil end
    local g0 = Store.dl_gen
    eq(Store.fillSizes(1), 1)
    eq(Store.dl_gen, g0)
    eq(T.model().unknown, 1)
    eq(Store.fillSizes(1), 0)
    eq(Store.dl_gen, g0)
    eq(T.model().unknown, 0)
end)

t.test("render enqueues nothing", function()
    reset()
    settings.mangadex_enabled = false
    assert(spec.render(ctxOf()), "off")
    settings.mangadex_enabled = true
    assert(spec.render(ctxOf()), "empty")
    assert(spec.render(ctxOf({ preview = true })), "preview with nothing")
    add("a1", manga("a"))
    Store.queueRead("a1", "a", true)
    pending = 2
    for _i, c in ipairs({ ctxOf(), ctxOf({ width = 860, height = 200 }), ctxOf({ width = 560, height = 90 }),
            ctxOf({ height = false, max_height = 160 }), ctxOf({ preview = true }) }) do
        assert(spec.render(c))
    end
    eq(enqueued, 0); eq(online, 0)
end)

t.test("content rating hides a cached higher-rated title", function()
    reset()
    settings.mangadex_rating = "suggestive"
    add("s1", manga("s", "suggestive"), 100)
    eq(T.model().titles, 1)
    settings.mangadex_rating = "safe"
    local m = T.model()
    eq(m.titles, 0); eq(m.books, 0); eq(m.state, "empty")
end)

t.test("recent titles: newest download first, within the content setting", function()
    reset()
    add("a1", manga("ma")); add("b1", manga("mb")); add("b2", manga("mb")); add("c1", manga("mc", "erotica"))
    Store.downloads.a1.at = 100; Store.downloads.b1.at = 50; Store.downloads.b2.at = 300
    Store.downloads.c1.at = 900
    Store.bump()
    local m = T.model()
    eq(#m.recent, 2)
    eq(m.recent[1].manga.id, "mb"); eq(m.recent[1].chapters, 2); eq(m.recent[1].at, 300)
    eq(m.recent[2].manga.id, "ma")
end)

t.test("a tall cell lists the recent titles; a strip beside the count", function()
    reset()
    add("a1", manga("ma")); add("b1", manga("mb"))
    local c = ctxOf({ width = 560, height = 800 })
    texts = {}
    spec.render(c)
    local ids = {}
    for _i, r in ipairs(c.regions) do ids[r.id] = r end
    assert(ids["m:ma"] and ids["m:mb"], "a row per title")
    assert(drawn("Title ma"), "its title")
    eq(ids["m:ma"].x, 0)
    c = ctxOf({ width = 860, height = 200 })
    spec.render(c)
    local row
    for _i, r in ipairs(c.regions) do if r.id == "m:ma" then row = r end end
    assert(row and row.x > 860 * 0.4, "the rows in their own column at the right")
end)

t.test("a title row opens its details offline", function()
    reset()
    add("a1", manga("ma"))
    local opened
    local UI = require("lib/bookshelf_mangadex_ui")
    local real = UI.folderDialog
    UI.folderDialog = function(rec) opened = rec end
    spec.on_tap(ctxOf({ tapped_region = "m:ma" }))
    UI.folderDialog = real
    assert(opened, "details shown")
    eq(online, 0); eq(enqueued, 0)
end)

t.test("tap regions stay inside the card", function()
    reset()
    for i = 1, 6 do add("c" .. i, manga("m" .. i)) end
    pending = 2
    signed = true
    Store.queueRead("c1", "m1", true)
    for _i, o in ipairs({ { width = 560, height = 200 }, { width = 860, height = 200 }, { width = 400, height = 130 },
            { width = 560, height = 90 }, { width = 560, height = 520 }, { width = 560, height = 800 } }) do
        local c = ctxOf(o)
        spec.render(c)
        for _j, r in ipairs(c.regions) do
            assert(r.x >= 0 and r.y >= 0 and r.x + r.w <= o.width and r.y + r.h <= o.height,
                ("%s at %dx%d: %d,%d %dx%d"):format(r.id, o.width, o.height, r.x, r.y, r.w, r.h))
        end
    end
end)

t.done()
