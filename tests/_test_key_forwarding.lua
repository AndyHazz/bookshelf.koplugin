-- tests/_test_key_forwarding.lua
-- A key a Bookshelf window leaves is passed to KOReader's host under it, for
-- its menu key and hotkeys. It also reached the file browser's list, out of
-- sight: a page button in a popup turned the hidden list's pages (issue 1's
-- way to an ANR on Android), Shift + Press long-pressed something in it. Over
-- a parked book it would have turned the pages of that book.
--
-- Usage (from plugin root): lua tests/_test_key_forwarding.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

package.loaded["device"] = { input = { group = {
    PgFwd = { "RPgFwd", "LPgFwd" }, PgBack = { "RPgBack", "LPgBack" }, Back = { "Back" } } } }
local FM, RUI, parked, menus = {}, {}, false, 0
package.loaded["apps/filemanager/filemanager"] = FM
package.loaded["apps/reader/readerui"] = RUI
package.loaded["lib/bookshelf_reader_park"] = {
    isParked = function() return parked end,
    finishToMenu = function() menus = menus + 1 end,
}
local GZ = dofile("lib/bookshelf_gesture_zones.lua")

local function press(name, mods)
    local k = { key = name, modifiers = mods or {}, [name] = true }
    for m in pairs(mods or {}) do k[m] = true end
    return { handler = "onKeyPress", args = { k } }
end

-- A file browser as KOReader dispatches: its list first, then itself.
local function browser()
    local fm = { got = {}, list_got = {}, file_chooser = {} }
    local class = { handleEvent = function(_s, ev) fm.list_got[#fm.list_got + 1] = ev.args[1].key; return true end }
    setmetatable(fm.file_chooser, { __index = class })
    function fm:handleEvent(ev)
        if self.file_chooser:handleEvent(ev) then return true end
        self.got[#self.got + 1] = ev.args[1].key
        return true
    end
    return fm
end

local function reader()
    local r = { got = {} }
    function r:handleEvent(ev) self.got[#self.got + 1] = ev.args[1].key; return true end
    return r
end

t.test("the file browser's own keys get through, its hidden list hears none but Back", function()
    local fm = browser()
    FM.instance, RUI.instance = fm, nil
    for _i, k in ipairs({ "RPgFwd", "Menu", "Home", "Tab", "Q" }) do GZ.forwardToLive(press(k), {}) end
    GZ.forwardToLive(press("Press", { Shift = true }), {})
    eq(fm.list_got, {})
    eq(fm.got, { "RPgFwd", "Menu", "Home", "Tab", "Q", "Press" })
    GZ.forwardToLive(press("Back"), {})
    eq(fm.list_got, { "Back" })
    eq(rawget(fm.file_chooser, "handleEvent"), nil, "the list was left deaf")
end)

t.test("a book under the window keeps its place: no page buttons, no arrows", function()
    local r = reader()
    FM.instance, RUI.instance, parked = nil, r, true
    for _i, k in ipairs({ "RPgFwd", "LPgBack", "Left", "Press", "Q", "Home" }) do
        eq(GZ.forwardToLive(press(k), {}), false, k)
    end
    eq(GZ.forwardToLive(press("RPgFwd", { Shift = true }), {}), false)
    eq(r.got, {})
    GZ.forwardToLive(press("Up", { ScreenKB = true }), {})   -- a hotkey
    eq(r.got, { "Up" })
end)

t.test("what a focus makes of a key stays in the window", function()
    local r = reader()
    FM.instance, RUI.instance, parked = nil, r, true
    for _i, h in ipairs({ "onHold", "onPress", "onFocusMove" }) do
        eq(GZ.forwardToLive({ handler = h, args = {} }, {}), false, h)
    end
    eq(r.got, {})
end)

t.test("Menu over a parked book opens the file browser's menu; over an open one, its own", function()
    local r = reader()
    FM.instance, RUI.instance, parked, menus = nil, r, true, 0
    eq(GZ.forwardToLive(press("Menu"), {}), true)
    eq(menus, 1); eq(r.got, {})
    parked = false
    GZ.forwardToLive(press("Menu"), {}, { open_book = true })
    eq(menus, 1); eq(r.got, { "Menu" })
end)

t.test("a page button turns the window's own pages, and never goes further", function()
    local fm = browser()
    FM.instance = fm
    local base = { handleEvent = function() return false end }
    local w = { turned = {}, onPageKey = function(s, d) s.turned[#s.turned + 1] = d end }
    package.loaded["ui/uimanager"] = { _window_stack = { { widget = w } } }
    eq(GZ.overlayEvent(w, press("LPgFwd"), base), true)
    eq(GZ.overlayEvent(w, press("RPgBack"), base), true)
    eq(w.turned, { 1, -1 })
    eq(GZ.overlayEvent({}, press("RPgFwd"), base), true, "a window with no pages keeps it")
    eq(fm.got, {})
    -- One the window's own controls took (a body that scrolls) is theirs.
    eq(GZ.overlayEvent(w, press("RPgFwd"), { handleEvent = function() return true end }), true)
    eq(#w.turned, 2)
end)

t.test("over Arrange it turns the shelf's page", function()
    local turned, w = {}, {}
    local shelf = { name = "bookshelf", onNextPage = function() turned[#turned + 1] = "on" end,
                    onPrevPage = function() turned[#turned + 1] = "back" end }
    package.loaded["ui/uimanager"] = { _window_stack = { { widget = shelf }, { widget = w } } }
    GZ.shelfPageKey(w, 1); GZ.shelfPageKey(w, -1)
    eq(turned, { "on", "back" })
end)

t.done()
