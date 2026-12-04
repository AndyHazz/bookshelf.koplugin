-- tests/_test_mangadex_modules_shared.lua
-- What the MangaDex micro modules share (lib/bookshelf_mangadex_modules):
-- the wording of "how long ago", reading the switch without loading
-- MangaDex, the watcher that refreshes a card only when what it shows
-- changed, opening or offering a shelf, and a title's cover record.
-- Run from the plugin root: lua tests/_test_mangadex_modules_shared.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

local TMP = os.tmpname()
os.remove(TMP)
os.execute("mkdir -p '" .. TMP .. "'")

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
-- KOReader's dialogs: the last ConfirmBox shown.
local shown = {}
package.loaded["ui/widget/confirmbox"] = { new = function(_s, o) return o end }
package.loaded["ui/uimanager"] = { show = function(_s, w) shown[#shown + 1] = w end, close = function() end,
    scheduleIn = function() end, unschedule = function() end, nextTick = function(_s, f) f() end }
-- The source registry: the listeners registered.
local listeners = {}
package.loaded["lib/bookshelf_sources"] = {
    onChanged = function(name, fn) listeners[#listeners + 1] = { name = name, fn = fn } end,
    changed = function() end,
}
local tabs = {}
package.loaded["lib/bookshelf_tab_model"] = { load = function() return tabs end }

local Shared = require("lib/bookshelf_mangadex_modules")

local function reset()
    Shared._reset()
    listeners, shown, tabs, settings = {}, {}, {}, {}
end

t.test("ago: wording by age", function()
    local now = 1000000
    eq(Shared.ago(now, now), "just now")
    eq(Shared.ago(now - 120, now), "2 min ago")
    eq(Shared.ago(now - 3 * 3600, now), "3 h ago")
    eq(Shared.ago(now - 30 * 3600, now), "yesterday")
    eq(Shared.ago(now - 3 * 86400, now), "3 days ago")
    eq(Shared.ago(nil), nil)
end)

t.test("enabled reads the setting without loading the source", function()
    reset()
    eq(Shared.enabled(), false)
    settings.mangadex_enabled = true
    eq(Shared.enabled(), true)
    eq(package.loaded["lib/bookshelf_mangadex_source"], nil)
    eq(package.loaded["lib/bookshelf_mangadex_store"], nil)
end)

t.test("watch refreshes only cards whose signature changed", function()
    reset()
    local sa, sb = "a", "b"
    local na, nb = 0, 0
    local ra = function() na = na + 1 end
    local rb = function() nb = nb + 1 end
    Shared.watch(ra, function() return sa end)
    Shared.watch(rb, function() return sb end)
    sa = "a2"
    Shared._check()
    eq(na, 1); eq(nb, 0)
    Shared._check()
    eq(na, 1); eq(nb, 0)
    -- Through the registered listener, for the MangaDex source only.
    sb = "b2"
    listeners[1].fn("other")
    eq(nb, 0)
    listeners[1].fn("mangadex")
    eq(nb, 1)
    -- A poke checks too.
    sa = "a3"
    Shared.poke()
    eq(na, 2)
end)

t.test("a render re-watching takes the signature it drew", function()
    reset()
    local s, n = "a", 0
    local r = function() n = n + 1 end
    Shared.watch(r, function() return s end)
    s = "b"
    Shared.watch(r, function() return s end)   -- rendered again meanwhile
    Shared._check()
    eq(n, 0)
end)

t.test("a rebuilt card's new refresh replaces the old one", function()
    reset()
    local owner = {}
    local s, n_old, n_new = "a", 0, 0
    local old = function() n_old = n_old + 1 end
    local new = function() n_new = n_new + 1 end
    Shared.watch(old, function() return s end, owner)
    Shared.watch(new, function() return s end, owner)
    s = "b"
    Shared._check()
    eq(n_old, 0); eq(n_new, 1)
end)

t.test("watched: a card on the list, until rebuilt under its owner", function()
    reset()
    local owner = {}
    local old, new = function() end, function() end
    eq(Shared.watched(old), false)
    eq(Shared.watched(nil), false)
    Shared.watch(old, function() return "a" end, owner)
    eq(Shared.watched(old), true)
    Shared.watch(new, function() return "a" end, owner)
    eq(Shared.watched(old), false)
    eq(Shared.watched(new), true)
end)

t.test("watch installs one listener", function()
    reset()
    for _i = 1, 3 do Shared.watch(function() end, function() return 1 end) end
    eq(#listeners, 1)
    eq(listeners[1].name, "mangadex_modules")
end)

t.test("a collected refresh drops out", function()
    reset()
    local hits = 0
    do
        local r = function() hits = hits + 1 end
        Shared.watch(r, function() return os.clock() end)
    end
    collectgarbage(); collectgarbage()
    local ok, err = pcall(Shared._check)
    assert(ok, tostring(err))
    eq(hits, 0)
end)

t.test("busyFlag: one stale look per flag, however many taps, cleared on answer", function()
    reset()
    local UI = package.loaded["ui/uimanager"]
    local pending, delays = {}, {}
    local real_in, real_un = UI.scheduleIn, UI.unschedule
    UI.scheduleIn = function(_s, d, fn) pending[fn] = true delays[#delays + 1] = d end
    UI.unschedule = function(_s, fn) pending[fn] = nil end
    local function count() local n = 0 for _k in pairs(pending) do n = n + 1 end return n end
    local f = Shared.busyFlag()
    eq(f.on(), false)
    f.start(); f.start(); f.start()
    eq(f.on(), true)
    eq(count(), 1, "rapid taps leave one look scheduled")
    eq(delays[1], Shared.STALE_BUSY_S + 1)
    eq(Shared.STALE_BUSY_S, 60)
    f.clear()
    eq(f.on(), false)
    eq(count(), 0, "an answer drops the look")
    -- Two cards' flags do not unschedule each other.
    local g = Shared.busyFlag()
    f.start(); g.start()
    eq(count(), 2)
    -- A start long ago reads as not busy.
    f.at = os.time() - Shared.STALE_BUSY_S - 1
    eq(f.on(), false)
    UI.scheduleIn, UI.unschedule = real_in, real_un
end)

t.test("findShelf matches source kind and predicate", function()
    reset()
    tabs = {
        { id = 1, source = { kind = "other", list = "updates" } },
        { id = 2, source = { kind = "mangadex", list = "popular" } },
        { id = 3, source = { kind = "mangadex", list = "updates" } },
    }
    local tab = Shared.findShelf(function(s) return s.list == "updates" end)
    eq(tab and tab.id, 3)
    eq(Shared.findShelf(function(s) return s.list == "follows" end), nil)
    eq(Shared.findShelf().id, 2)
end)

t.test("openOrOffer opens an existing shelf", function()
    reset()
    tabs = { { id = 7, source = { kind = "mangadex", list = "status", status = "reading" } },
             { id = 8, source = { kind = "mangadex", list = "status", status = "completed" } } }
    local selected
    local bw = { _selectChip = function(_s, id) selected = id end }
    Shared.openOrOffer({ bw = bw }, { kind = "mangadex", list = "status", status = "completed" }, "Completed")
    eq(selected, 8)
    eq(#shown, 0)
end)

t.test("openOrOffer offers when missing", function()
    reset()
    local added
    package.loaded["lib/bookshelf_mangadex_ui"] = { addShelf = function(label, source)
        added = { label = label, source = source }
        return { id = 9 }
    end }
    local selected
    local bw = { _selectChip = function(_s, id) selected = id end }
    Shared.openOrOffer({ bw = bw }, { list = "updates" }, "New for you")
    eq(selected, nil)
    eq(#shown, 1)
    eq(shown[1].text, "Add a shelf of New for you?")
    assert(added == nil, "nothing before OK")
    shown[1].ok_callback()
    assert(added, "added on OK")
    eq(added.label, "New for you")
    eq(added.source.kind, "mangadex"); eq(added.source.list, "updates")
    package.loaded["lib/bookshelf_mangadex_ui"] = nil
end)

t.test("titleRecord uses a held cover only", function()
    reset()
    local Store = require("lib/bookshelf_mangadex_store")
    local Jobs = require("lib/bookshelf_mangadex_jobs")
    local enq = 0
    local real = Jobs.enqueue
    Jobs.enqueue = function() enq = enq + 1 end
    local m = { id = "00000000-0000-4000-8000-000000000001", title = "T", authors = { "A" },
                cover_file = "c.jpg" }
    local rec = Shared.titleRecord(m)
    eq(rec.cover_image_path, nil)
    eq(rec.title, "T"); eq(rec.md_manga, m.id); eq(rec.is_folder, nil)
    -- On the device: used.
    local path = Store.coverPath(m.id, m.cover_file)
    os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'")
    local fh = assert(io.open(path, "wb")); fh:write("x"); fh:close()
    Store._reset()   -- forget the "not there" answer
    local m2 = { id = m.id, title = "T", authors = { "A" }, cover_file = "c.jpg" }
    rec = Shared.titleRecord(m2)
    eq(rec.cover_image_path, path)
    Jobs.enqueue = real
    eq(enq, 0)
end)

t.test("ratingOk is the source's", function()
    reset()
    settings.mangadex_rating = "safe"
    eq(Shared.ratingOk({ id = "x", rating = "suggestive" }), false)
    eq(Shared.ratingOk({ id = "x", rating = "safe" }), true)
end)


t.test("a refresh that fails is logged, and the others still run", function()
    reset()
    local warned = 0
    local real = package.loaded["logger"].warn
    package.loaded["logger"].warn = function() warned = warned + 1 end
    local s, n = "a", 0
    -- Held here: the watch list keys refreshes weakly (a card that goes
    -- away takes its entry with it), so an unheld one may be collected.
    local bad = function() error("boom") end
    local good = function() n = n + 1 end
    Shared.watch(bad, function() return s end)
    Shared.watch(good, function() return s .. "2" end)
    s = "b"
    Shared._check()
    package.loaded["logger"].warn = real
    eq(warned, 1); eq(n, 1)
    assert(bad and good)
end)

t.test("clampRegions cuts regions to the card", function()
    local out = Shared.clampRegions({
        { id = "a", x = -4, y = -4, w = 50, h = 30 },
        { id = "b", x = 90, y = 190, w = 40, h = 30 },
        { id = "gone", x = 120, y = 0, w = 10, h = 10 },
    }, 100, 200)
    eq(#out, 2)
    eq(out[1].x, 0); eq(out[1].y, 0); eq(out[1].w, 46); eq(out[1].h, 26)
    eq(out[2].w, 10); eq(out[2].h, 10); eq(out[2].id, "b")
    eq(Shared.clampRegions({ { id = "c", x = 0, y = 500, w = 10, h = 10 } }, 100, nil)[1].y, 500)
end)

-- ── The quiet card (message) ──────────────────────────────────────────────
-- The real kit (lib/bookshelf_mangadex_style) on stub widgets: text 20 px
-- tall and as wide as it may be; the kit's own widgets keep their sizes.
local function withWidgets(fn)
    local names = { "lib/bookshelf_module_kit", "lib/bookshelf_mangadex_style", "lib/bookshelf_colour_text",
        "ui/widget/verticalgroup", "ui/widget/verticalspan", "ui/widget/horizontalgroup",
        "ui/widget/horizontalspan", "ui/widget/widget", "ui/widget/textboxwidget", "ui/geometry",
        "lib/bookshelf_spine_widget", "lib/bookshelf_color" }
    local saved = {}
    for _i, n in ipairs(names) do saved[n] = package.loaded[n] end
    local function Widget(kind)
        local cls = { kind = kind }
        cls.new = function(c, o)
            o = o or {}
            o.kind = kind
            if not c.getSize then
                o.getSize = function() return { w = o.max_width or o.width or 100, h = o.height or 20 } end
            end
            if not c.getBaseline then o.getBaseline = function() return 14 end end
            if not c.free then o.free = function() end end
            return setmetatable(o, { __index = c })
        end
        cls.extend = function(c, o) o = o or {} return setmetatable(o, { __index = c }) end
        return cls
    end
    for _i, n in ipairs(names) do package.loaded[n] = Widget(n) end
    package.loaded["ui/geometry"] = { new = function(_s, o) return o end }
    package.loaded["lib/bookshelf_color"] = { paintRect = function() end, paintBorder = function() end,
        paintRoundedRect = function() end, blendInk = function() end }
    package.loaded["lib/bookshelf_module_kit"] = {
        COLOR_PRIMARY = "P", COLOR_MUTED = "M", CARD_BG = "BG",
        sc = function(p) return function(n) return math.max(1, math.floor(n * (p or 100) / 100 + 0.5)) end end,
        face = function() return {} end,
        fitText = function(o) return package.loaded["lib/bookshelf_colour_text"]:new{ width = o.width,
            height = math.min(o.max_h or 40, 40) } end,
    }
    package.loaded["lib/bookshelf_mangadex_style"] = nil
    local Style = require("lib/bookshelf_mangadex_style")
    Style.headFace = function() return {}, false end
    Style.numFace = function() return {}, false end
    local headers = 0
    local real_header = Style.header
    Style.header = function(o) headers = headers + 1 return real_header(o) end
    local ok, err = pcall(fn, function() return headers end)
    for _i, n in ipairs(names) do package.loaded[n] = saved[n] end
    if not ok then error(err, 0) end
end
local MSG = { tab = "New for you", title = "Not checked yet", hint = "Needs Wi-Fi.", action = "Tap to check" }

t.test("message: the header, the headline and the bubble at the bottom right", function()
    withWidgets(function()
        local g, bx = Shared.message({ width = 560, height = 300, scale = 100 }, MSG)
        eq(g:getSize().h, 300)
        assert(bx, "the bubble's box")
        eq(bx.x + bx.w, 560); eq(bx.y + bx.h, 300)
    end)
end)

t.test("message: no action, no bubble and no box", function()
    withWidgets(function()
        local _g, bx = Shared.message({ width = 560, height = 200, scale = 100 },
            { tab = "MangaDex", title = "MangaDex is off", hint = "Turn it on." })
        eq(bx, nil)
    end)
end)

t.test("message: a short cell drops the header before the action", function()
    withWidgets(function(headers)
        local before = headers()
        local g, bx = Shared.message({ width = 560, height = 70, scale = 100 }, MSG)
        assert(g:getSize().h <= 70, "fits: " .. g:getSize().h)
        assert(bx, "the action kept")
        assert(headers() > before, "the header was tried")
        -- The last build (the one returned) went without it: the bubble is
        -- the only thing under the headline.
        assert(bx.y < 70 and bx.y + bx.h <= 70)
    end)
end)

t.test("message: a tall cell keeps the same frame, filling it", function()
    withWidgets(function()
        local g, bx = Shared.message({ width = 560, height = 800, scale = 100 }, MSG)
        eq(g:getSize().h, 800)
        eq(bx.y + bx.h, 800); eq(bx.x + bx.w, 560)
    end)
end)

t.test("message: the start menu (no cell) takes its natural height", function()
    withWidgets(function()
        local g = Shared.message({ width = 640, max_height = 420, scale = 100 }, MSG)
        assert(g:getSize().h < 420, "natural: " .. g:getSize().h)
    end)
end)

t.test("memoWidget: the same widget while nothing changed, its regions again", function()
    reset()
    local saved = package.loaded["lib/bookshelf_module_kit"]
    local Kit = { COLOR_PRIMARY = "P", COLOR_MUTED = "M", CARD_BG = "BG" }
    package.loaded["lib/bookshelf_module_kit"] = Kit
    local built, freed = 0, 0
    local function build(ctx)
        built = built + 1
        if ctx.set_tap_regions then ctx.set_tap_regions({ { id = "r" .. built } }) end
        return { n = built, free = function() freed = freed + 1 end }
    end
    local entry = {}
    local got
    local function ctxOf(o)
        local c = { entry = entry, width = 300, height = 200, scale = 100,
                    set_tap_regions = function(r) got = r end }
        for k, v in pairs(o or {}) do c[k] = v end
        return c
    end
    local a = Shared.memoWidget(ctxOf(), "s1", build)
    got = nil
    local b = Shared.memoWidget(ctxOf(), "s1", build)
    assert(a == b, "same widget"); eq(built, 1); eq(got[1].id, "r1")
    -- Anything in the key: another build.
    assert(Shared.memoWidget(ctxOf({ scale = 90 }), "s1", build) ~= a, "scale")
    assert(Shared.memoWidget(ctxOf(), "s2", build) ~= a, "sig")
    Kit.CARD_BG = "NIGHT"
    assert(Shared.memoWidget(ctxOf(), "s1", build) ~= a, "colours")
    Kit.CARD_BG = "BG"
    -- No entry (the preview): always builds.
    local n0 = built
    Shared.memoWidget(ctxOf({ entry = false }), "s1", build)
    Shared.memoWidget(ctxOf({ entry = false }), "s1", build)
    eq(built, n0 + 2)
    package.loaded["lib/bookshelf_module_kit"] = saved
end)

t.test("memoWidget: freed only when its last holder lets go, then never handed out", function()
    reset()
    local saved = package.loaded["lib/bookshelf_module_kit"]
    package.loaded["lib/bookshelf_module_kit"] = { COLOR_PRIMARY = "P", COLOR_MUTED = "M", CARD_BG = "BG" }
    local really = 0
    local function build() return { free = function() really = really + 1 end } end
    local ctx = { entry = {}, width = 10, height = 10, scale = 100 }
    local a = Shared.memoWidget(ctx, "s", build)
    local b = Shared.memoWidget(ctx, "s", build)      -- a refresh: the old cell still holds it
    assert(a == b)
    a:free()                                          -- the old cell goes
    eq(really, 0)
    b:free()                                          -- and the new one
    eq(really, 1)
    local c = Shared.memoWidget(ctx, "s", build)
    assert(c ~= a, "a freed widget is not handed out again")
    -- A few keys a card; one dropped from the memo is still the holder's to free.
    local ws = {}
    for i = 1, 6 do ws[i] = Shared.memoWidget(ctx, "k" .. i, build) end
    really = 0
    for i = 1, 6 do ws[i]:free() end
    eq(really, 6)
    package.loaded["lib/bookshelf_module_kit"] = saved
end)

t.test("every MangaDex module starts with no border on a spine shelf", function()
    for _i, f in ipairs({ "mangadex_new", "mangadex_downloads", "mangadex_reading_list",
                          "mangadex_continue", "mangadex_discover" }) do
        local src = io.open("micromodules/" .. f .. ".lua"):read("*a")
        assert(src:find("shelf_border = false", 1, true), f .. " lets its border default stand")
    end
    local w = io.open("lib/bookshelf_widget.lua"):read("*a")
    assert(w:find("if def and def.shelf_border == false then", 1, true), "the spine shelf's add reads it")
end)

t.done()
os.execute("rm -rf '" .. TMP .. "'")
