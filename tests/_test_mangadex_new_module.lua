-- tests/_test_mangadex_new_module.lua
-- The MangaDex "New chapters" micro-module: the cached New for you list as a card, and the
-- one tap that checks.
-- Nothing but the check tap may start a job.
-- Run from the plugin root: lua tests/_test_mangadex_new_module.lua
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

local Kit = package.loaded["lib/bookshelf_module_kit"]
Kit.isStrip = function(w, h) return h and h > 0 and w >= h * 2.4 or false end
Kit.valueCard = function(o) return Widget("card"):new{ width = o.width, height = 60, card = o } end
Kit.radioRow = function(o) return { text = tostring(o.label), callback = o.on_pick, active = o.active } end
Kit.withClose = function(o) return o end

local spec = dofile("micromodules/mangadex_new.lua")
local T = spec._test
local Account = require("lib/bookshelf_mangadex_account")
local UI = require("lib/bookshelf_mangadex_ui")

local signed = true
Account.signedIn = function() return signed end

local KEY, shown, online
local function reset()
    os.execute("rm -rf '" .. TMP .. "/cache' '" .. TMP .. "/settings'")
    Store._reset()
    T.reset()
    settings = { mangadex_enabled = true }
    signed, enqueued, online = true, 0, 0
    Shared._reset()
    pcall(function() Src._reset() end)
    KEY = Src.levelKey({ list = "updates" })
end

local function rec(id, n, rating)
    return { id = id, title = "Title " .. id, authors = { "A" }, rating = rating or "safe", new_chapters = n }
end
local function putLevel(items)
    Store.putLevel(KEY, { items = items, total = #items, complete = true })
end

local function ctxOf(o)
    local c
    c = { width = 400, height = 200, scale = 100, set_tap_regions = function(r) c.regions = r end }
    for k, v in pairs(o or {}) do c[k] = v end
    return c
end

-- Capture what is shown, and count whenOnline.
shown, online = {}, 0
package.loaded["ui/uimanager"].show = function(_s, w) shown[#shown + 1] = w end
local real_online = Src.whenOnline
Src.whenOnline = function(fn) online = online + 1 fn() end

t.test("spec shape", function()
    eq(spec.key, "mangadex_new")
    eq(spec.pack, "MangaDex")
    eq(type(spec.available), "function")
    eq(type(spec.show_settings), "function")
    assert(spec.summary and spec.summary ~= "", "summary set")
    eq(spec.on_minute, nil)
    eq(spec.wants_minute_tick, nil)
end)

t.test("all caught up: the headline, its bubble the check at the bottom right", function()
    reset()
    putLevel({ rec("a", 0) })
    for _i, o in ipairs({ { width = 560, height = 520 }, { width = 560, height = 200 } }) do
        local c = ctxOf(o)
        assert(spec.render(c))
        eq(#c.regions, 1); eq(c.regions[1].id, "check")
        local r = c.regions[1]
        eq(r.x + r.w, o.width)
        eq(r.y + r.h, o.height)
    end
end)

t.test("signed out wins over a cached list", function()
    reset()
    putLevel({ rec("a", 3) })
    signed = false
    eq(T.model().state, "signed_out")
end)

t.test("unchecked when the level for these settings is missing", function()
    reset()
    putLevel({ rec("a", 3) })
    eq(T.model().state, "ok")
    settings.mangadex_lang = "fr"
    eq(T.model().state, "unchecked")
end)

t.test("totals and rows from the cached level", function()
    reset()
    putLevel({ rec("a", 3), rec("b", 1), rec("c", 2) })
    local m = T.model()
    eq(m.state, "ok"); eq(m.total, 6); eq(#m.titles, 3)
    eq(m.titles[1].id, "a"); eq(m.titles[2].id, "b"); eq(m.titles[3].id, "c")
    eq(m.at, Store.level(KEY).at)
end)

t.test("rating filter", function()
    reset()
    settings.mangadex_rating = "suggestive"
    KEY = Src.levelKey({ list = "updates" })
    putLevel({ rec("a", 3), rec("s", 4, "suggestive") })
    eq(T.model().total, 7)
    settings.mangadex_rating = "safe"
    KEY = Src.levelKey({ list = "updates" })
    -- Same level, lowered setting: the level key differs, so it reads as unchecked.
    eq(T.model().state, "unchecked")
    -- A cached higher-rated record inside a level kept under the safe key.
    putLevel({ rec("a", 3), rec("s", 4, "suggestive") })
    local m = T.model()
    eq(m.total, 3); eq(#m.titles, 1); eq(m.titles[1].id, "a")
    eq(#T.rows(m, 5), 1)
end)

t.test("rows obey the count setting", function()
    reset()
    putLevel({ rec("a", 3), rec("b", 1), rec("c", 2), rec("d", 1) })
    local m = T.model()
    eq(#T.rows(m, 0), 0)
    eq(#T.rows(m, 3), 3)
    eq(#T.rows(m, "fit"), 3)
    eq(#T.rows(m, "fit", 2), 2)
    eq(#T.rows(m, 5, 4), 4)
end)

t.test("render enqueues nothing, in every state", function()
    reset()
    online = 0
    settings.mangadex_enabled = false
    assert(spec.render(ctxOf()), "off")
    settings.mangadex_enabled = true
    signed = false
    assert(spec.render(ctxOf()), "signed out")
    signed = true
    local c = ctxOf()
    assert(spec.render(c), "unchecked")
    eq(c.regions[1].id, "check")
    assert(spec.render(ctxOf({ preview = true })), "preview with nothing")
    putLevel({ rec("a", 3), rec("b", 1) })
    c = ctxOf()
    assert(spec.render(c), "card")
    local ids = {}
    for _i, r in ipairs(c.regions) do ids[r.id] = true end
    assert(ids["m:a"] and ids["m:b"] and ids.check, "row and check regions")
    assert(spec.render(ctxOf({ height = false, max_height = 160 })), "start menu")
    c = ctxOf({ width = 500, height = 100 })
    assert(spec.render(c), "strip")
    local has = false
    for _i, r in ipairs(c.regions) do if r.id == "check" then has = true end end
    assert(has, "a check region in a cell with no room for the footer")
    c = ctxOf({ width = 500, height = 50 })
    assert(spec.render(c), "tiny strip")
    has = false
    for _i, r in ipairs(c.regions) do if r.id == "check" then has = true end end
    assert(has, "a check region when the footer is dropped")
    assert(spec.render(ctxOf({ preview = true })), "preview")
    putLevel({})
    assert(spec.render(ctxOf()), "nothing new")
    eq(enqueued, 0); eq(online, 0)
end)

t.test("check is the only network path", function()
    reset()
    online = 0
    T.model(); spec.render(ctxOf())
    eq(online, 0); eq(enqueued, 0)
    local seen
    local real = Src.requestList
    Src.requestList = function(source, off, limit, cb) seen = source enqueued = enqueued + 1 end
    assert(T.check())
    Src.requestList = real
    eq(online, 1); eq(enqueued, 1); eq(seen.list, "updates")
end)

t.test("busy check ignores a second tap", function()
    reset()
    online = 0
    local jobs, pending_cb = 0, nil
    local real = Src.requestList
    Src.requestList = function(_s, _o, _l, cb) jobs = jobs + 1 pending_cb = cb end
    assert(T.check() == true)
    eq(T.check(), false)
    eq(jobs, 1); eq(online, 1)
    pending_cb({ items = {} })
    assert(T.check() == true, "free again once answered")
    Src.requestList = real
    eq(jobs, 2)
end)

t.test("checks in a row leave one stale-busy look scheduled", function()
    reset()
    local UI = package.loaded["ui/uimanager"]
    local pending = {}
    local real_in, real_un = UI.scheduleIn, UI.unschedule
    UI.scheduleIn = function(_s, _d, fn) pending[fn] = true end
    UI.unschedule = function(_s, fn) pending[fn] = nil end
    local real = Src.requestList
    local cbs = {}
    Src.requestList = function(_s, _o, _l, cb) cbs[#cbs + 1] = cb end
    for _i = 1, 3 do
        assert(T.check() == true)
        local n = 0
        for _k in pairs(pending) do n = n + 1 end
        eq(n, 1, "one look while a check is out")
        cbs[#cbs]({ items = {} })
        eq(next(pending), nil, "the answer drops it")
    end
    Src.requestList, UI.scheduleIn, UI.unschedule = real, real_in, real_un
end)

t.test("tap on a row opens its details offline", function()
    reset()
    putLevel({ rec("a", 3) })
    local got
    local real = UI.folderDialog
    UI.folderDialog = function(r) got = r end
    spec.on_tap(ctxOf({ tapped_region = "m:a" }))
    UI.folderDialog = real
    eq(got.md_manga, "a")
    eq(enqueued, 0); eq(online, 0)
end)

t.test("nil tap opens the New for you shelf, or offers one", function()
    reset()
    putLevel({ rec("a", 3) })
    local selected
    local bw = { _selectChip = function(_s, id) selected = id end }
    package.loaded["lib/bookshelf_tab_model"].load = function()
        return { { id = "t1", source = { kind = "mangadex", list = "updates" } } }
    end
    spec.on_tap(ctxOf({ bw = bw }))
    eq(selected, "t1")
    -- No such shelf: a dialog with the two choices.
    package.loaded["lib/bookshelf_tab_model"].load = function() return {} end
    shown = {}
    selected = nil
    spec.on_tap(ctxOf({ bw = bw }))
    eq(selected, nil)
    local d = shown[#shown]
    local texts = {}
    for _i, row in ipairs(d.buttons) do for _j, b in ipairs(row) do texts[b.text] = true end end
    assert(texts["Check for new chapters"] and texts["Add a New for you shelf"], "two buttons")
    eq(online, 0)
end)

t.test("keep_open only for the check", function()
    eq(spec.keep_open({ tapped_region = "check" }), true)
    eq(spec.keep_open({ tapped_region = "m:a" }), false)
    eq(spec.keep_open({}), false)
end)

t.test("a tall cell gives each title a cover row; a strip lists them beside the count", function()
    reset()
    putLevel({ rec("a", 3), rec("b", 1) })
    local c = ctxOf({ width = 560, height = 800 })
    spec.render(c)
    local r
    for _i, x in ipairs(c.regions) do if x.id == "m:a" then r = x end end
    assert(r and r.h >= 56, "a cover row")
    eq(r.x, 0)
    c = ctxOf({ width = 860, height = 200 })
    spec.render(c)
    r = nil
    for _i, x in ipairs(c.regions) do if x.id == "m:a" then r = x end end
    assert(r and r.x > 860 * 0.4, "the rows in their own column at the right")
end)

t.test("tap regions stay inside the card", function()
    reset()
    local items = {}
    for i = 1, 8 do items[i] = rec("t" .. i, i) end
    putLevel(items)
    for _i, o in ipairs({ { width = 560, height = 200 }, { width = 860, height = 200 }, { width = 400, height = 130 },
            { width = 560, height = 90 }, { width = 560, height = 520 }, { width = 560, height = 800 },
            { width = 500, height = 50 } }) do
        local c = ctxOf(o)
        spec.render(c)
        for _j, r in ipairs(c.regions) do
            assert(r.x >= 0 and r.y >= 0 and r.x + r.w <= o.width and r.y + r.h <= o.height,
                ("%s at %dx%d: %d,%d %dx%d"):format(r.id, o.width, o.height, r.x, r.y, r.w, r.h))
        end
    end
end)

t.done()
