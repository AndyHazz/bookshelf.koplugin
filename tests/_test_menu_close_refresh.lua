-- tests/_test_menu_close_refresh.lua
-- KOReader's menu flashes the whole screen as it closes (TouchMenu:
-- onCloseWidget, against ghosting). Over the shelf it refreshes only where it
-- was, no flash (maintainer: "is that necessary?"); over a book or the file
-- browser, KOReader's own flash as ever.
-- Usage (from plugin root): lua tests/_test_menu_close_refresh.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local dirty = {}
local UIManager = { setDirty = function(_s, w, kind, region, dither) dirty[#dirty + 1] = { w = w, kind = kind, region = region, dither = dither } end }
local shelf_below
local GZ = { shelfBelow = function(w) return shelf_below end }
local Screen = { getWidth = function() return 600 end, getHeight = function() return 800 end,
                 scaleBySize = function(_s, v) return v end }
local M = dofile("lib/bookshelf_menu_close_refresh.lua")

local function TouchMenuClass()
    local TM = { flashed = 0 }
    function TM:onCloseWidget() TM.flashed = TM.flashed + 1 end
    return TM
end

t.test("over the shelf: the whole screen, refreshed without a flash (572)", function()
    -- Not just the menu's area: a dialog a menu item opens on the next tick
    -- (other plugins' do) is drawn in the same pass, and only a whole-screen
    -- refresh reaches it, as KOReader's flash did. "ui", not "flashui".
    dirty = {}
    local TM = TouchMenuClass()
    M.install(TM, { UIManager = UIManager, GZ = GZ, Screen = Screen })
    shelf_below = { name = "bookshelf" }
    local menu = setmetatable({ show_parent = {}, dimen = { x = 10, y = 0, w = 580, h = 400 } }, { __index = TM })
    menu:onCloseWidget()
    eq(TM.flashed, 0, "KOReader's full-screen flash ran")
    eq(#dirty, 1); eq(dirty[1].kind, "ui")
    eq(dirty[1].region, nil, "a region left a next-tick dialog stale")
end)

t.test("over a book or the file browser: KOReader's flash", function()
    dirty = {}
    local TM = TouchMenuClass()
    M.install(TM, { UIManager = UIManager, GZ = GZ, Screen = Screen })
    shelf_below = nil
    local menu = setmetatable({ show_parent = {}, dimen = { x = 0, y = 0, w = 600, h = 400 } }, { __index = TM })
    menu:onCloseWidget()
    eq(TM.flashed, 1); eq(#dirty, 0)
end)

t.test("a menu never painted (no place yet): KOReader's flash", function()
    dirty = {}
    local TM = TouchMenuClass()
    M.install(TM, { UIManager = UIManager, GZ = GZ, Screen = Screen })
    shelf_below = { name = "bookshelf" }
    local menu = setmetatable({ show_parent = {} }, { __index = TM })
    menu:onCloseWidget()
    eq(TM.flashed, 1)
end)

t.test("installed once", function()
    local TM = TouchMenuClass()
    M.install(TM, { UIManager = UIManager, GZ = GZ, Screen = Screen })
    local f = TM.onCloseWidget
    M.install(TM, { UIManager = UIManager, GZ = GZ, Screen = Screen })
    eq(TM.onCloseWidget, f)
end)

t.test("main.lua installs it", function()
    local m = io.open("main.lua"):read("*a")
    assert(m:find('require("lib/bookshelf_menu_close_refresh").install()', 1, true))
end)


-- Ghostbusters on a colour panel: KOReader's flash after all, sent as the
-- colour waveform (AntiGhost.dither). The greyscale one left the menu's tab
-- bar ghosted on a Kobo Libra Colour (maintainer).
t.test("under Ghostbusters on a colour panel, the close flashes in colour", function()
    dirty = {}
    local TM = TouchMenuClass()
    local Ghost = { refresh = function() return "full" end,
                    dither = function(m) return m == "full" and true or nil end }
    M.install(TM, { UIManager = UIManager, GZ = GZ, Screen = Screen, Ghost = Ghost })
    shelf_below = { name = "bookshelf" }
    local menu = setmetatable({ show_parent = {}, dimen = { x = 10, y = 0, w = 580, h = 400 } }, { __index = TM })
    menu:onCloseWidget()
    eq(#dirty, 1); eq(dirty[1].kind, "full")
    eq(dirty[1].dither, true, "the greyscale flash, which left the menu's ghost")
end)

t.done()
