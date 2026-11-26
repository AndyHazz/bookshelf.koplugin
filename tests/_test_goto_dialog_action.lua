-- tests/_test_goto_dialog_action.lua
-- KOReader's "Go to page" gesture action sends ShowGotoDialog (GitHub issue
-- 631). The shelf had no handler, so the event went on to the file browser,
-- whose list opened its own dialog over the shelf: the page typed there
-- turned the hidden file list. The shelf answers it with its own dialog.
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t = H.runner()
local src = io.open("lib/bookshelf_widget.lua"):read("*a")
local fn = src:match("(function BookshelfWidget:onShowGotoDialog%(%).-\nend\n)")

t.test("the shelf handles the action with its own page dialog and keeps the event", function()
    assert(fn, "no onShowGotoDialog: the event falls through to the file browser's list")
    local BW = load("local BookshelfWidget = {}\n" .. fn .. "\nreturn BookshelfWidget")()
    local opened = 0
    local kept = BW.onShowGotoDialog({ _openPageJump = function() opened = opened + 1 end })
    H.eq(opened, 1, "the shelf's dialog did not open")
    H.eq(kept, true, "an event that is not kept is forwarded, and the file list's dialog opens too")
end)

t.test("it is not gated on the tap-the-page-number switch", function()
    assert(fn and not fn:find("Gestures.on", 1, true),
        "the switch is about the tap; a bound gesture action asked for the dialog")
end)

t.done()
