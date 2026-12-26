-- tests/_test_drill_ghostbusters.lua
-- Anti-ghosting > Ghostbusters covers drilling in and out. Opening a series,
-- group, folder, search or sub-shelf turns the shelf menu into a breadcrumb,
-- and going back turns it into the menu again; those steps repainted the
-- whole screen with a quiet "ui", and the old tabs (the filled selected one,
-- and a second row the one-row breadcrumb no longer covers) stayed on the
-- panel as a ghost.
--
-- Every such step now ends in _rebuildRefreshBelowHero, as a tapped shelf
-- switch does: the band below the (unchanged) hero, the shelf menu at its
-- top, flashed under Ghostbusters. On a colour panel the flash goes out as
-- the colour waveform (AntiGhost.dither): the greyscale one that carried the
-- change left the tabs behind on a Kobo Libra Colour, the colour one none.
-- Driven against the real method bodies (extracted by name, as
-- _test_shelf_of_shelves_nav does) and the real Anti-ghosting module.
-- Run from the plugin root: lua tests/_test_drill_ghostbusters.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local mode, eink, kaleido, colour = "off", true, false, false
local saved = {}
package.loaded["lib/bookshelf_settings_store"] = {
    read   = function(k) if k == "anti_ghosting" then return mode end end,
    isTrue = function() return false end,
    save   = function() end,
    saveDeferred = function(k, v) saved[k] = v end,
}
package.loaded["device"] = {
    hasEinkScreen  = function() return eink end,
    hasKaleidoWfm  = function() return kaleido end,
    screen = { isColorEnabled = function() return colour end },
}
package.loaded["lib/bookshelf_anti_ghost"] = nil
local AntiGhost = require("lib/bookshelf_anti_ghost")

local src = io.open("lib/bookshelf_widget.lua"):read("*a")

local function compile(code, env, chunkname)
    if _G.setfenv then
        local f = assert(_G.loadstring(code, chunkname))
        _G.setfenv(f, env)
        return f
    end
    return assert(load(code, chunkname, "t", env))
end

-- BookshelfWidget:name(args) as a function of (self, args...).
local function methodOf(name, env)
    local args, body = src:match("\nfunction BookshelfWidget:" .. name
        .. "%(([^)]*)%)\n(.-)\nend\n")
    assert(body, "could not find BookshelfWidget:" .. name .. " - renamed?")
    local params = (args ~= "" and ("self, " .. args) or "self")
    return compile("return function(" .. params .. ")\n" .. body .. "\nend", env, name)()
end

-- Every refresh asked for: the widget, the mode (or refresh function), a
-- region and a dither flag.
local dirty = {}
local UIManager = { setDirty = function(_self, widget, refresh, region, dither)
    dirty[#dirty + 1] = { widget = widget, mode = refresh, region = region, dither = dither }
end }
local Geom = { new = function(_self, o) return o end }
local env = setmetatable({
    AntiGhost = AntiGhost,
    BookshelfSettings = package.loaded["lib/bookshelf_settings_store"],
    UIManager = UIManager,
    Geom = Geom,
    Size = { border = { thick = 2 } },
    Screen = { scaleBySize = function(_self, n) return n end },
}, { __index = _G })

local W = {}
for _i, name in ipairs({ "_drillInto", "_drillBackTo", "_openShelf", "_selectChip", "_rebuildRefreshBelowHero",
                         "_goToItem", "_setSpineCursor", "_spineSkip", "_spineListKey", "_spineHist", "_spinePlace" }) do
    W[name] = methodOf(name, env)
end

local function widget()
    local w = { chip = "home", _cursor = 3, _drilldown_path = {}, width = 600, height = 800 }
    for k, f in pairs(W) do w[k] = f end
    w.band = 0
    w._clearDpadFocus = function() end
    w._syncPageFromCursor = function() end
    w._rebuild = function() end
    w._markOpdsNav = function() end
    w._noteBusy = function() end
    return w
end

t.test("every step in and out of a drill or sub-shelf, and a shelf picked, refreshes below the hero", function()
    local w = widget()
    w._rebuildRefreshBelowHero = function(s) s.band = s.band + 1 end
    w:_drillInto{ kind = "series", label = "Dune", payload = {} }
    eq(#w._drilldown_path, 1)
    w:_drillBackTo(0)
    eq(#w._drilldown_path, 0)
    w:_openShelf("inner", true)
    eq(w.chip, "inner")
    w:_openShelf("home")
    w:_selectChip("other")
    eq(w.chip, "other")
    eq(w.band, 5, "a step refreshed another way (the whole screen, the unchanged hero flashed)")
    eq(#dirty, 0, "a step asked for a refresh of its own besides the band")
end)

-- The band's own refresh, as a navigation step asks for it.
local function band(dithered)
    dirty = {}
    local w = widget()
    w.dithered = dithered
    w._hero_parent = { { dimen = { y = 20, h = 300 } } }
    w._hero_dims = { PAD = 20, hero_h = 300 }
    w._chip_bar = { dimen = { y = 330 } }
    w:_rebuildRefreshBelowHero()
    eq(#dirty, 1)
    local fn = dirty[1].mode
    assert(type(fn) == "function", "the band is not a refresh function")
    return fn()
end

t.test("Ghostbusters on a colour panel flashes the band as the colour flash", function()
    mode, eink, kaleido, colour = "ghostbusters", true, true, true
    local m, region, dither = band(nil)
    eq(m, "full")
    eq(region.y, 324, "not from just above the shelf menu")
    eq(dither, true, "the greyscale flash, which left the old tabs behind")
end)

t.test("on a greyscale panel the flash keeps the shelf's own dither", function()
    mode, eink, kaleido, colour = "ghostbusters", true, false, false
    local m, _r, dither = band(nil)
    eq(m, "full")
    eq(dither, nil)
    -- A Kaleido panel with colour off is greyscale to KOReader too.
    kaleido, colour = true, false
    local _m2, _r2, d2 = band(nil)
    eq(d2, nil)
end)

t.test("Off and Auto keep the band quiet, as before", function()
    eink, kaleido, colour = true, true, true
    for _i, m in ipairs({ "off", "auto" }) do
        mode = m
        local got, _r, dither = band(true)
        eq(got, "ui", m)
        eq(dither, true, m .. ": the shelf's own dither (Colour panel dithering) went")
    end
end)

t.test("a quiet drill back resets the path and queues no refresh", function()
    mode, eink = "ghostbusters", true
    local w = widget()
    w._rebuildRefreshBelowHero = function(s) s.band = s.band + 1 end
    w:_drillInto{ kind = "series", label = "Dune", payload = {} }
    w.band = 0
    w:_drillBackTo(0, true)
    eq(#w._drilldown_path, 0)
    eq(w.band, 0, "a refresh queued that Go home's own show would flush onto the book page")
end)

t.test("Go home resets quietly and refreshes below the hero", function()
    local main = io.open("main.lua"):read("*a")
    local home = main:match("\nfunction Bookshelf:onBookshelfGoHome%(%)\n(.-)\nend\n")
    assert(home, "onBookshelfGoHome moved")
    assert(home:find("_live_widget:_drillBackTo(0, true)", 1, true), "the drill reset queues its own refresh")
    local _n, quiet = home:gsub('setDirty%(_live_widget, "ui"%)', "")
    eq(quiet, 0, "a Go home route still repaints the shelf with a plain ui")
    local _m, band_calls = home:gsub("_live_widget:_rebuildRefreshBelowHero%(%)", "")
    eq(band_calls, 2, "the parked and the showing routes")
end)

t.done()
