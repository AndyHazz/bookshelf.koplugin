-- tests/_test_mangadex_reading_list_module.lua
-- The MangaDex "Reading list" micro-module: the reader's reading statuses, counted, as a
-- card, each row a way into that status's shelf, and the one tap that checks.
-- Nothing but the check tap may start a job.
-- Run from the plugin root: lua tests/_test_mangadex_reading_list_module.lua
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
    fitText = function(o) return Widget("text"):new{ width = o.width, height = 20, text = o.text } end,
}

local Kit = package.loaded["lib/bookshelf_module_kit"]
Kit.isStrip = function(w, h) return h and h > 0 and w >= h * 2.4 or false end

local spec = dofile("micromodules/mangadex_reading_list.lua")
local T = spec._test
local Account = require("lib/bookshelf_mangadex_account")
local UI = require("lib/bookshelf_mangadex_ui")

local signed = true
Account.signedIn = function() return signed end

local shown, online = {}, 0
local function reset()
    os.execute("rm -rf '" .. TMP .. "/cache' '" .. TMP .. "/settings'")
    Store._reset()
    T.reset()
    settings = { mangadex_enabled = true }
    signed, enqueued, online = true, 0, 0
    Shared._reset()
    pcall(function() Src._reset() end)
    package.loaded["lib/bookshelf_tab_model"].load = function() return {} end
end

-- Statuses as Task 1 keeps them on disk.
local function saveStatuses(map, at)
    Store._mkdirs(Store.cacheDir())
    require("lib/bookshelf_mangadex_serial").writeFile(Store.cacheDir() .. "/statuses.lua",
        { map = map, at = at or os.time() - 3600 })
    Src._reset()
end

local function ctxOf(o)
    local c
    c = { width = 400, height = 200, scale = 100, set_tap_regions = function(r) c.regions = r end }
    for k, v in pairs(o or {}) do c[k] = v end
    return c
end

package.loaded["ui/uimanager"].show = function(_s, w) shown[#shown + 1] = w end
Src.whenOnline = function(fn) online = online + 1 fn() end

t.test("spec shape", function()
    eq(spec.key, "mangadex_reading_list")
    eq(spec.pack, "MangaDex")
    eq(type(spec.available), "function")
    assert(spec.summary and spec.summary ~= "", "summary set")
    eq(spec.on_minute, nil)
    eq(spec.wants_minute_tick, nil)
    eq(spec.min_w, 2)
end)

t.test("off when MangaDex is off", function()
    reset()
    settings.mangadex_enabled = false
    eq(T.model().state, "off")
    eq(spec.available(), false)
end)

t.test("signed out", function()
    reset()
    saveStatuses({ a = "reading" })
    signed = false
    eq(T.model().state, "signed_out")
end)

t.test("unchecked with no statuses", function()
    reset()
    eq(T.model().state, "unchecked")
end)

t.test("empty with an empty map", function()
    reset()
    saveStatuses({})
    eq(T.model().state, "empty")
end)

t.test("rows in MangaDex order, zero counts left out", function()
    reset()
    saveStatuses({ c1 = "completed", r1 = "reading", r2 = "reading" }, 1000)
    local m = T.model()
    eq(m.state, "ok")
    eq(#m.rows, 2)
    eq(m.rows[1].status, "reading"); eq(m.rows[1].count, 2); eq(m.rows[1].label, "Reading")
    eq(m.rows[2].status, "completed"); eq(m.rows[2].count, 1); eq(m.rows[2].label, "Completed")
    eq(m.at, 1000)
end)

t.test("reads the persisted map after a restart", function()
    reset()
    saveStatuses({ p1 = "plan_to_read", p2 = "plan_to_read", h1 = "on_hold" })
    Src._reset()
    T.reset()
    local m = T.model()
    eq(m.state, "ok")
    eq(m.rows[1].status, "plan_to_read"); eq(m.rows[1].count, 2)
    eq(m.rows[2].status, "on_hold"); eq(m.rows[2].count, 1)
    eq(enqueued, 0); eq(online, 0)
end)

t.test("the statuses do not reach the shelves' read state", function()
    reset()
    saveStatuses({ c1 = "completed" })
    eq(T.model().state, "ok")
    eq(Src.statusOf("c1"), nil)
end)

t.test("a new answer redraws the card", function()
    reset()
    saveStatuses({ r1 = "reading" })
    local fired = 0
    -- Held, as the host holds it: the watch list keeps refreshes weakly.
    local refresh = function() fired = fired + 1 end
    spec.render(ctxOf({ refresh = refresh, entry = {} }))
    Shared._check()
    eq(fired, 0)
    saveStatuses({ r1 = "reading", r2 = "reading" })
    Shared._check()
    eq(fired, 1)
    eq(type(refresh), "function")
end)

t.test("row tap opens that status shelf or offers one", function()
    reset()
    saveStatuses({ r1 = "reading" })
    local selected
    local bw = { _selectChip = function(_s, id) selected = id end }
    package.loaded["lib/bookshelf_tab_model"].load = function()
        return { { id = "t9", source = { kind = "mangadex", list = "status", status = "completed" } },
                 { id = "t1", source = { kind = "mangadex", list = "status", status = "reading" } } }
    end
    spec.on_tap(ctxOf({ bw = bw, tapped_region = "s:reading" }))
    eq(selected, "t1")
    -- No such shelf: a confirm, then UI.addShelf.
    package.loaded["lib/bookshelf_tab_model"].load = function() return {} end
    shown, selected = {}, nil
    local added_label, added
    local real = UI.addShelf
    UI.addShelf = function(label, src) added_label, added = label, src end
    spec.on_tap(ctxOf({ bw = bw, tapped_region = "s:reading" }))
    eq(selected, nil)
    eq(added, nil)
    shown[#shown].ok_callback()
    UI.addShelf = real
    eq(added.kind, "mangadex"); eq(added.list, "status"); eq(added.status, "reading")
    eq(added_label, "Reading")
    eq(enqueued, 0); eq(online, 0)
end)

t.test("nil tap is the first row's action", function()
    reset()
    saveStatuses({ c1 = "completed", h1 = "on_hold" })
    local selected
    package.loaded["lib/bookshelf_tab_model"].load = function()
        return { { id = "tc", source = { kind = "mangadex", list = "status", status = "completed" } } }
    end
    spec.on_tap(ctxOf({ bw = { _selectChip = function(_s, id) selected = id end } }))
    eq(selected, "tc")
    eq(online, 0)
end)

t.test("check is the only network path", function()
    reset()
    online = 0
    T.model(); spec.render(ctxOf())
    eq(online, 0); eq(enqueued, 0)
    local force, got_cb
    local real = Src.requestStatuses
    Src.requestStatuses = function(f, cb) force, got_cb = f, cb enqueued = enqueued + 1 end
    assert(T.check() == true)
    eq(T.check(), false, "busy: a second tap does nothing")
    eq(online, 1); eq(enqueued, 1); eq(force, true); eq(type(got_cb), "function")
    got_cb({ a = "reading" })
    assert(T.check() == true, "free again once answered")
    Src.requestStatuses = real
    eq(online, 2)
end)

t.test("tap on check, or on an unchecked card, checks", function()
    reset()
    local calls = 0
    local real = Src.requestStatuses
    Src.requestStatuses = function(_f, cb) calls = calls + 1 cb(nil, "offline") end
    local real_notify = Src.notify
    Src.notify = function() end
    local c = ctxOf()
    spec.render(c)
    eq(c.regions[1].id, "check")
    spec.on_tap(ctxOf({ tapped_region = "check" }))
    eq(calls, 1)
    spec.on_tap(ctxOf())
    eq(calls, 2, "nil tap on an unchecked card checks")
    Src.requestStatuses, Src.notify = real, real_notify
end)

t.test("render enqueues nothing, in every state", function()
    reset()
    local real = Src.requestStatuses
    local asked = 0
    Src.requestStatuses = function() asked = asked + 1 end
    settings.mangadex_enabled = false
    assert(spec.render(ctxOf()), "off")
    settings.mangadex_enabled = true
    signed = false
    assert(spec.render(ctxOf()), "signed out")
    signed = true
    assert(spec.render(ctxOf()), "unchecked")
    assert(spec.render(ctxOf({ preview = true })), "preview with nothing")
    saveStatuses({})
    assert(spec.render(ctxOf()), "empty")
    saveStatuses({ a = "reading", b = "plan_to_read", c = "completed", d = "on_hold",
                   e = "re_reading", f = "dropped" })
    for _i, o in ipairs({ {}, { width = 560, height = 520 }, { width = 560, height = 800 },
            { width = 860, height = 200 }, { width = 560, height = 90 }, { width = 400, height = 130 },
            { height = false, max_height = 160, clamp = true }, { preview = true } }) do
        local c = ctxOf(o)
        if o.height == false then c.height = nil end
        assert(spec.render(c), "card")
        local ids = {}
        for _j, r in ipairs(c.regions or {}) do ids[r.id] = true end
        assert(ids["s:reading"], "a reading row region")
        if not o.preview then assert(ids.check, "a check region") end
    end
    Src.requestStatuses = real
    eq(enqueued, 0); eq(online, 0); eq(asked, 0)
end)

t.test("keep_open only for the check", function()
    eq(spec.keep_open({ tapped_region = "check" }), true)
    eq(spec.keep_open({ tapped_region = "s:reading" }), false)
    eq(spec.keep_open({}), false)
end)

t.test("the empty card says a tap checks again", function()
    reset()
    saveStatuses({})
    local seen = {}
    local Kit = package.loaded["lib/bookshelf_module_kit"]
    local TW = package.loaded["lib/bookshelf_colour_text"]
    local real, real_tw = Kit.fitText, TW.new
    Kit.fitText = function(o) seen[#seen + 1] = o.text return real(o) end
    TW.new = function(c, o) seen[#seen + 1] = o and o.text return real_tw(c, o) end
    local c = ctxOf()
    spec.render(c)
    Kit.fitText, TW.new = real, real_tw
    local all = table.concat(seen, " ")
    assert(all:lower():find("tap to check", 1, true), all)
    eq(c.regions[1].id, "check")
end)

-- The status rows a render placed, in order.
local function placed(c)
    local out = {}
    for _i, r in ipairs(c.regions or {}) do
        if r.id:sub(1, 2) == "s:" then out[#out + 1] = r.id:sub(3) end
    end
    return out
end

t.test("a cell too small for every status shows the busiest and a +N", function()
    reset()
    saveStatuses((function()
        local map, n = {}, 0
        for st, c in pairs({ reading = 2, plan_to_read = 30, completed = 104, on_hold = 3,
                re_reading = 1, dropped = 7 }) do
            for _k = 1, c do n = n + 1 map["id" .. n] = st end
        end
        return map
    end)())
    local texts = {}
    local TW = package.loaded["lib/bookshelf_colour_text"]
    local real = TW.new
    TW.new = function(cl, o) texts[#texts + 1] = o and o.text return real(cl, o) end
    -- (The stub's text is 20 px tall: a 200 px cell holds three rows.)
    local c = ctxOf({ width = 400, height = 200 })
    spec.render(c)
    TW.new = real
    local ids = placed(c)
    assert(#ids < 6, "not all fit: " .. table.concat(ids, ","))
    eq(ids[1], "completed"); eq(ids[2], "plan_to_read")
    local more
    for _i, x in ipairs(texts) do if type(x) == "string" and x:match("^%+%d+ more$") then more = x end end
    eq(more, "+" .. (6 - #ids) .. " more")
    -- Room for all: MangaDex's order, no +N.
    c = ctxOf({ width = 560, height = 800 })
    spec.render(c)
    ids = placed(c)
    eq(#ids, 6); eq(ids[1], "reading")
end)

t.test("a tall cell with few statuses: rows from the top, the bubble at the bottom right", function()
    reset()
    saveStatuses({ r1 = "reading", r2 = "reading", c1 = "completed" })
    local c = ctxOf({ width = 560, height = 800 })
    spec.render(c)
    local last, chk
    for _i, r in ipairs(c.regions) do
        if r.id == "s:completed" then last = r end
        if r.id == "check" then chk = r end
    end
    assert(last.y < 400, "rows in the top half, not spread down the cell: " .. last.y)
    eq(chk.x + chk.w, 560); eq(chk.y + chk.h, 800)
end)

t.done()
