-- tests/_test_picker_shrink_repaint.lua
-- A paired colour picker that gets smaller on a rebuild (Background after
-- Text, whose Auto chip makes it taller, on a greyscale device) left the old
-- frame's title and buttons showing above and below it: only the picker was
-- painted again, never what is under it. PW5 report; reproduced on the rig.
-- Run from the plugin root: lua tests/_test_picker_shrink_repaint.lua
package.path = "./?.lua;" .. package.path
local t = dofile("tests/_helpers.lua").runner()
local src = io.open("lib/bookshelf_color_palette.lua"):read("*a")
local body = assert(src:match("\nfunction ColorPaletteWidget:_box%(prev%)\n(.-)\nend\n"), "_box moved")

t.test("a rebuild that leaves the picker smaller repaints what the old frame covered", function()
    -- In the refresh function, which runs AFTER the paint: a nextTick from
    -- update() ran before it on the PW5, saw the old frame, and did nothing.
    assert(body:find("not d:contains(prev)", 1, true), "no check that the new frame covers the old")
    assert(body:find('UIManager:setDirty("all", function() return "ui", prev end)', 1, true),
        "the area the old frame left is not painted from below")
    local upd = assert(src:match("\nfunction ColorPaletteWidget:update%(%)\n(.-)\nend\n"), "update moved")
    assert(upd:find("UIManager:setDirty(self, self:_box(prev))", 1, true), "update no longer asks with the old frame")
end)

t.done()
