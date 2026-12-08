-- tests/_test_series_box_outline.lua
-- A series box's sticker (its first cover, corners rounded, a notch for the
-- read count, a light edge) is painted row by row inside an outline. The
-- outline's spans depend on the sticker's sizes alone, but were worked out
-- twice a row on every paint of every box: some 3,400 span calls a page turn
-- on the rig with a PW5's settings. They are now worked out once a shape.
-- Run from the plugin root: lua tests/_test_series_box_outline.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
F.configure(require("lib/bookshelf_spine_shelf"))
local Boxes = require("lib/bookshelf_series_boxes")
local Box = require("lib/bookshelf_series_box_widget")

do
    local BB = require("ffi/blitbuffer")
    local new = BB.new
    BB.TYPE_BB8 = BB.TYPE_BB8 or 1
    BB.new = function(w, h, ...)
        local m = new(w, h, ...)
        m.fill = m.fill or function() end
        m.invertRect = m.invertRect or function() end
        m.scale = m.scale or function(self, w2, h2) return BB.new(w2, h2) end
        return m
    end
end

-- A sticker box for series A, its rect paints recorded.
local function stickerBox()
    package.loaded["lib/bookshelf_spine_widget"] = F.Widget:extend{ CARD_BORDER = 1 }
    package.loaded["lib/bookshelf_image_source"] = { resolveStackImage = function() end }
    local members = {}
    for i = 1, 3 do
        members[i] = { filepath = "a" .. i .. ".cbz", has_cover = true, series_name = "A", series_num = i }
    end
    local book = Boxes.box(members, "A")
    local shape = Boxes.geometry(book, { w = 160, h = 248, aspect = 1.5 }, { row_h = 300, content_w = 800 })
    return Box:new{ entry = { book = book, series_box = shape }, width = shape.w, height = 300 }, shape
end
local function paint(box, shape)
    local bb = F.surface(shape.w, 300)
    function bb:paintRectRGB32(x, y, rw, rh, c)
        self.rects[#self.rects + 1] = { x = x, y = y, w = rw, h = rh, c = c }
    end
    function bb:colorblitFrom() end
    bb.addblitFrom = function() end
    local ok, err = pcall(box.paintTo, box, bb, 0, 0)
    assert(ok, err)
    return bb.rects
end

t.test("a box painted again works its outline out from what it kept", function()
    local box, shape = stickerBox()
    paint(box, shape)
    local real, roots = math.sqrt, 0
    math.sqrt = function(v) roots = roots + 1; return real(v) end
    local ok, err = pcall(paint, box, shape)
    math.sqrt = real
    assert(ok, err)
    eq(roots, 0, "the sticker's rounded corners were worked out again")
end)

t.test("the outline is the per-row spans, as the paint used them", function()
    local span = Box._stickerSpan
    for _i, s in ipairs({ { 120, 90, 10, 1, 30, 20 }, { 60, 80, 5, 1, 0, 0 }, { 33, 47, 4, 1, 12, 9 } }) do
        local SW, SH, R, E, nw, nh = s[1], s[2], s[3], s[4], s[5], s[6]
        local o = Box._stickerOutline(SW, SH, R, E, nw, nh)
        eq(rawequal(Box._stickerOutline(SW, SH, R, E, nw, nh), o), true, "not kept")
        local ir = math.max(1, R - E)
        for row = 0, SH - 1 do
            local l, r_ = span(SW, SH, R, nw, nh, row)
            local n = row * 4
            eq(o[n + 1], l); eq(o[n + 2], r_)
            local irow = row - E
            if irow < 0 or irow >= SH - 2 * E then
                eq(o[n + 3], false)
            else
                local il, ir_ = span(SW - 2 * E, SH - 2 * E, ir, nw, nh, irow)
                eq(o[n + 3], il + E); eq(o[n + 4], ir_ + E)
            end
        end
    end
end)

t.done()
