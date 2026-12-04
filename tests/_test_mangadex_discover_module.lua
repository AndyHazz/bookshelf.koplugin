-- tests/_test_mangadex_discover_module.lua
-- The MangaDex "Discover" micro-module: a random title, fetched only on a
-- tap, kept in the module's store, its details a tap away offline.
-- Nothing but the roll may start a job.
-- Run from the plugin root: lua tests/_test_mangadex_discover_module.lua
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
package.loaded["readhistory"] = { hist = {} }
package.loaded["docsettings"] = { open = function() return { readSetting = function() end } end }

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
        o.line_height_px = o.line_height_px or 20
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

-- The module's own store, in memory.
local mstore = {}
package.loaded["lib/bookshelf_module_kit"] = {
    COLOR_PRIMARY = "P", COLOR_MUTED = "M", CARD_BG = "BG",
    sc = function(p) return function(n) return math.max(1, math.floor(n * (p or 100) / 100 + 0.5)) end end,
    face = function() return {} end,
    shape = function(w, h)
        if not h or h <= 0 then return w >= 300 and "wide" or "square" end
        local r = w / h
        return r >= 1.6 and "wide" or (r <= 0.7 and "tall" or "square")
    end,
    isStrip = function(w, h) return h and h > 0 and w >= h * 2.4 or false end,
    progressBar = function(o) return Widget("bar"):new(o) end,
    fitText = function(o) return Widget("text"):new{ width = o.width, height = math.min(o.max_h or 60, 60) } end,
    moduleStore = function(key)
        local prefix = key .. "_"
        return {
            get = function(_s, n, d) local v = mstore[prefix .. n] if v == nil then return d end return v end,
            set = function(_s, n, v) mstore[prefix .. n] = v end,
            delete = function(_s, n) mstore[prefix .. n] = nil end,
        }
    end,
}

local spec = dofile("micromodules/mangadex_discover.lua")
local T = spec._test
local UI = require("lib/bookshelf_mangadex_ui")

local shown, online, rolls = {}, 0, 0
local real_random = Src.requestRandom
local function reset()
    os.execute("rm -rf '" .. TMP .. "/cache' '" .. TMP .. "/settings'")
    Store._reset()
    T.reset()
    settings = { mangadex_enabled = true }
    mstore = {}
    enqueued, online, rolls = 0, 0, 0
    Shared._reset()
    pcall(function() Src._reset() end)
    Src.requestRandom = function() rolls = rolls + 1 end
end

local function title(o)
    local r = { id = "m-abc", title = "A Sample Title", authors = { "Someone" },
        tags = { "Action", "Comedy", "Fantasy", "Romance" }, cover_file = "c.jpg",
        rating = "safe", status = "ongoing", year = 2019, description = "About it." }
    for k, v in pairs(o or {}) do r[k] = v end
    return r
end

local function storePick(rec)
    mstore["mangadex_discover_pick"] = { rec = rec, at = os.time() - 60, recent = { rec.id } }
end

local function holdCover(rec)
    local path = Store.coverPath(rec.id, rec.cover_file)
    os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'")
    local f = io.open(path, "wb") f:write("jpg") f:close()
    return path
end

local function ctxOf(o)
    local c
    c = { width = 560, height = 200, scale = 100, set_tap_regions = function(r) c.regions = r end }
    for k, v in pairs(o or {}) do c[k] = v end
    return c
end

package.loaded["ui/uimanager"].show = function(_s, w) shown[#shown + 1] = w end
Src.whenOnline = function(fn) online = online + 1 fn() end

t.test("spec shape", function()
    eq(spec.key, "mangadex_discover")
    eq(spec.pack, "MangaDex")
    eq(type(spec.available), "function")
    eq(spec.on_minute, nil)
    eq(spec.wants_minute_tick, nil)
    eq(spec.min_w, 2)
    local has = false
    for _i, h in ipairs(spec.network or {}) do if h == "api.mangadex.org" then has = true end end
    assert(has, "network lists api.mangadex.org")
    assert(spec.summary:sub(-#"Needs internet.") == "Needs internet.", spec.summary)
end)

t.test("off when MangaDex is off", function()
    reset()
    settings.mangadex_enabled = false
    eq(T.model().state, "off")
    eq(spec.available(), false)
end)

t.test("no pick yet", function()
    reset()
    eq(T.model().state, "none")
end)

t.test("a stored pick shows, with its held cover", function()
    reset()
    local rec = title()
    storePick(rec)
    local path = holdCover(rec)
    local m = T.model()
    eq(m.state, "ok")
    eq(m.rec.id, "m-abc")
    eq(m.cover, path)
    eq(m.record.cover_image_path, path)
end)

t.test("a pick above the setting is hidden", function()
    reset()
    settings.mangadex_rating = "safe"
    storePick(title({ rating = "suggestive" }))
    eq(T.model().state, "none")
    settings.mangadex_rating = "suggestive"
    eq(T.model().state, "ok", "shows again when the setting is raised")
end)

t.test("roll fetches once and stores the pick", function()
    reset()
    storePick(title({ id = "m-old" }))
    local got_cb, avoid
    Src.requestRandom = function(cb, a) rolls = rolls + 1 got_cb, avoid = cb, a end
    assert(T.roll() == true)
    eq(T.roll(), false, "busy: a second tap does nothing")
    eq(rolls, 1); eq(online, 1)
    eq(avoid[1], "m-old", "the kept ids are avoided")
    eq(T.model().state, "ok"); eq(T.model().busy, true)
    local long = string.rep("word ", 400)
    got_cb(title({ id = "m-new", description = long, people = { { id = "p", name = "x" } } }))
    local p = T.kept()
    eq(p.rec.id, "m-new")
    eq(p.rec.people, nil, "kept slim")
    assert(#p.rec.description < 620, "description cut short")
    eq(p.recent[#p.recent], "m-new")
    eq(p.recent[1], "m-old")
    eq(T.model().rec.id, "m-new"); eq(T.model().busy, false)
    assert(T.roll() == true, "free again once answered")
    eq(rolls, 2)
end)

t.test("a failed roll tells the reader and frees the card", function()
    reset()
    local said
    local real_notify = Src.notify
    Src.notify = function(s) said = s end
    Src.requestRandom = function(cb) rolls = rolls + 1 cb(nil, "offline") end
    T.roll()
    Src.notify = real_notify
    assert(said and said:find("Wi%-Fi"), tostring(said))
    eq(T.model().state, "none")
    eq(T.kept().rec, nil)
end)

t.test("the recent list is capped", function()
    reset()
    for i = 1, 25 do
        Src.requestRandom = function(cb) cb(title({ id = "m" .. i })) end
        T.roll()
    end
    local p = T.kept()
    eq(#p.recent, 20)
    eq(p.recent[20], "m25")
end)

t.test("a cover landing redraws the card", function()
    reset()
    local rec = title()
    storePick(rec)
    local fired = 0
    -- Held, as the host holds it: the watch list keeps refreshes weakly.
    local refresh = function() fired = fired + 1 end
    spec.render(ctxOf({ refresh = refresh, entry = {} }))
    Shared._check()
    eq(fired, 0)
    holdCover(rec)
    Store.coverArrived(rec.id, rec.cover_file)
    Shared._check()
    eq(fired, 1)
    eq(type(refresh), "function")
end)

t.test("render and preview enqueue nothing", function()
    reset()
    local sizes = { {}, { width = 860 }, { width = 400, height = 130 }, { width = 560, height = 90 },
        { width = 560, height = 520 }, { width = 560, height = 800 },
        { height = false, max_height = 420, clamp = true }, { preview = true, width = 420, height = 260 } }
    local function all(label)
        for _i, o in ipairs(sizes) do
            local c = ctxOf(o)
            if o.height == false then c.height = nil end
            assert(spec.render(c), label)
            assert(c.regions and #c.regions > 0, label .. ": regions")
        end
    end
    settings.mangadex_enabled = false
    assert(spec.render(ctxOf()), "off")
    settings.mangadex_enabled = true
    all("none")
    storePick(title())
    T.reset()
    all("ok")
    storePick(title({ tags = {}, authors = {}, description = nil, status = nil, year = nil }))
    T.reset()
    all("bare")
    eq(enqueued, 0); eq(online, 0); eq(rolls, 0)
end)

t.test("title tap opens details offline", function()
    reset()
    local rec = title()
    storePick(rec)
    local seen
    local real = UI.folderDialog
    UI.folderDialog = function(r) seen = r end
    spec.on_tap(ctxOf({ tapped_region = "title" }))
    UI.folderDialog = real
    assert(seen, "details shown")
    eq(seen.md_manga, rec.id)
    eq(Src.mangaOf(rec.id).title, rec.title)
    eq(enqueued, 0); eq(online, 0); eq(rolls, 0)
end)

t.test("nil and another taps roll, keep_open true", function()
    reset()
    storePick(title())
    spec.on_tap(ctxOf({ tapped_region = "another" }))
    eq(rolls, 1)
    T.reset()
    spec.on_tap(ctxOf())
    eq(rolls, 2)
    eq(spec.keep_open({ tapped_region = "another" }), true)
    eq(spec.keep_open({}), true)
    eq(spec.keep_open({ tapped_region = "title" }), false)
    -- No pick: the whole card is the roll.
    reset()
    local c = ctxOf()
    spec.render(c)
    eq(#c.regions, 1); eq(c.regions[1].id, "another")
    spec.on_tap(ctxOf({ tapped_region = "title" }))
    eq(rolls, 1, "a title tap with no pick rolls")
end)

t.test("bubbles in sentence case; sample strings carry a context", function()
    reset()
    eq(T.bubbleText({ rec = { id = "x" } }), "Roll again")
    eq(T.bubbleText({}), "Roll the dice")
    eq(T.bubbleText({ busy = true }), "Finding a title...")
    contexts = {}
    assert(spec.render(ctxOf({ preview = true })))
    local seen = table.concat(contexts, ",")
    assert(seen:find("sample manga|Title", 1, true) and seen:find("sample manga|Author", 1, true), seen)
end)

t.test("a pick's card has title and roll regions", function()
    reset()
    storePick(title())
    for _i, o in ipairs({ {}, { width = 560, height = 520 } }) do
        local c = ctxOf(o)
        spec.render(c)
        local ids = {}
        for _j, r in ipairs(c.regions) do ids[r.id] = true end
        assert(ids.title and ids.another, "both regions")
    end
end)

Src.requestRandom = real_random
t.done()
