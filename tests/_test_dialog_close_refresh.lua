-- tests/_test_dialog_close_refresh.lua
-- Ghostbusters (Anti-ghosting) for KOReader's own dialogs over the shelf: a
-- button dialog, confirm box, text viewer... closed over the shelf gets a
-- full refresh of its area, as Bookshelf's own popups do. Elsewhere, or with
-- Ghostbusters off, KOReader's own refresh alone (reported: the MangaDex
-- title dialog's text left on the shelf of a Kobo Libra Colour).
-- Usage (from plugin root): lua tests/_test_dialog_close_refresh.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local M = dofile("lib/bookshelf_dialog_close_refresh.lua")
local dirty, busting, shelf_below, colour = {}, true, true, nil
local deps = {
    UIManager = { setDirty = function(_s, w, fn) local k, r, d = fn(); dirty[#dirty + 1] = { kind = k, region = r, dither = d } end },
    GZ = { shelfBelow = function() return shelf_below and { name = "bookshelf" } or nil end },
    Ghost = { busting = function() return busting end, dither = function(m) return m == "full" and colour or nil end },
}
local function class(name)
    local C = { closes = 0, name = name }
    function C:onCloseWidget() C.closes = C.closes + 1 end
    return C
end
local function inst(C, fields)
    return setmetatable(fields or {}, { __index = C })
end
local Dialog = class("dialog")
local Sub = setmetatable({}, { __index = Dialog })   -- inherits onCloseWidget
local Toast = class("toast")
M.install({ UIManager = deps.UIManager, GZ = deps.GZ, Ghost = deps.Ghost, classes = { Dialog, Sub, Toast } })

t.test("over the shelf, under Ghostbusters: KOReader's refresh, then a full one of its area", function()
    dirty = {}; busting, shelf_below = true, true
    local area = { x = 10, y = 20, w = 300, h = 200 }
    inst(Dialog, { movable = { dimen = area } }):onCloseWidget()
    eq(Dialog.closes, 1, "KOReader's own close did not run")
    eq(#dirty, 1); eq(dirty[1].kind, "full"); eq(dirty[1].region, area)
end)

t.test("on a colour panel the close's flash is the colour one (AntiGhost.dither)", function()
    dirty = {}; busting, shelf_below, colour = true, true, true
    inst(Dialog, { movable = { dimen = { x = 1, y = 1, w = 9, h = 9 } } }):onCloseWidget()
    eq(dirty[1].kind, "full"); eq(dirty[1].dither, true, "the greyscale flash, which ghosts on a Kobo Libra Colour")
    colour = nil
    dirty = {}
    inst(Dialog, { movable = { dimen = { x = 1, y = 1, w = 9, h = 9 } } }):onCloseWidget()
    eq(dirty[1].dither, nil)
end)

t.test("a dialog with no frame of its own: the whole screen", function()
    dirty = {}
    inst(Dialog, {}):onCloseWidget()
    eq(#dirty, 1); eq(dirty[1].region, nil)
end)

t.test("Ghostbusters off, or not over the shelf: nothing added", function()
    dirty = {}; busting = false
    inst(Dialog, {}):onCloseWidget()
    eq(#dirty, 0)
    busting, shelf_below = true, false
    inst(Dialog, {}):onCloseWidget()
    eq(#dirty, 0, "over a book or the file browser")
    shelf_below = true
end)

t.test("a toast is left alone", function()
    dirty = {}
    inst(Toast, { toast = true }):onCloseWidget()
    eq(#dirty, 0)
end)

t.test("a subclass inheriting the close refreshes once, and a dialog shown again refreshes again", function()
    dirty = {}
    local d = inst(Sub, {})
    d:onCloseWidget()
    eq(#dirty, 1, "wrapped twice")
    d:onCloseWidget()
    eq(#dirty, 2, "a second close of the same dialog")
end)

t.test("installed at start-up, for the dialogs Bookshelf opens", function()
    local main = io.open("main.lua"):read("*a")
    assert(main:find('require("lib/bookshelf_dialog_close_refresh").install()', 1, true))
    local have = {}
    for _i, m in ipairs(M.CLASSES) do have[m] = true end
    for _i, m in ipairs({ "ui/widget/buttondialog", "ui/widget/confirmbox", "ui/widget/inputdialog",
                          "ui/widget/textviewer", "ui/widget/infomessage", "ui/widget/spinwidget" }) do
        assert(have[m], m .. " is not covered")
    end
end)

t.done()
