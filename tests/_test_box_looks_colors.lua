-- tests/_test_box_looks_colors.lua
-- A series' own box colours (lib/bookshelf_box_looks): Boxes.lookColors gives
-- the board and the name ink a box paints with, and the box widgets use them.
-- Unset colours paint exactly as before.
-- Run from the plugin root: lua tests/_test_box_looks_colors.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
local SS = F.configure(require("lib/bookshelf_spine_shelf"))
local Boxes = require("lib/bookshelf_series_boxes")
local Box = require("lib/bookshelf_series_box_widget")

local function looks(v) F.settings.series_box_looks = v end
local function rgb(c) return string.format("#%02X%02X%02X", c.r, c.g, c.b) end

local LOOK = { r = 90, g = 115, b = 145 }

-- The lid's count is painted through a mask: give the fixture's surfaces
-- what that needs.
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

-- A box widget for series A, its paints recorded.
local function paintBox(style)
    local Cover = F.Widget:extend{ CARD_BORDER = 1 }
    package.loaded["lib/bookshelf_spine_widget"] = Cover
    package.loaded["lib/bookshelf_image_source"] = { resolveStackImage = function() end }
    local members = {}
    for i = 1, 3 do
        members[i] = { filepath = "a" .. i .. ".cbz", has_cover = true,
                       series_name = "A", series_num = i }
    end
    local book = Boxes.box(members, "A")
    local opts = { row_h = 300, content_w = 800 }
    if style == "spines" then opts.series_box_style = "spines" else opts.series_box_plain = true end
    local shape = Boxes.geometry(book, { w = 160, h = 248, aspect = 1.5 }, opts)
    local box = Box:new{ entry = { book = book, series_box = shape }, width = shape.w, height = 300 }
    local bb = F.surface(shape.w, 300)
    -- The fixture's 1 dp screen gives the spine-out lid a corner taller than
    -- itself; record paints without the bounds check.
    function bb:paintRectRGB32(x, y, rw, rh, c)
        self.rects[#self.rects + 1] = { x = x, y = y, w = rw, h = rh, c = c }
    end
    function bb:colorblitFrom(_, _, _, _, _, _, _, c) self.tint = c end
    bb.addblitFrom = function() end
    local ok, err = pcall(box.paintTo, box, bb, 0, 0)
    assert(ok, err)
    return bb, shape, box
end

local function colorsPainted(bb)
    local seen = {}
    for _, r in ipairs(bb.rects) do seen[rgb(r.c)] = true end
    return seen
end

t.test("no look paints as today", function()
    looks(nil)
    for _, night in ipairs({ false, true }) do
        local board, ink = Boxes.lookColors("A", LOOK, night)
        eq(rgb(board), rgb(SS.boardColor(LOOK, night)))
        eq(rgb(ink), rgb(Box.nameInk(night)))
        board, ink = Boxes.lookColors(nil, LOOK, night)
        eq(rgb(board), rgb(SS.boardColor(LOOK, night)))
        eq(rgb(ink), rgb(Box.nameInk(night)))
    end
    eq(select(3, Boxes.lookColors("A", LOOK, false)), nil)
    -- Pinned: the faces and the lid's count as painted before box colours.
    -- The fixture's first cover look is F.look (90, 115, 145).
    F.night = false
    local seen = colorsPainted(paintBox("plain"))
    assert(seen["#293441"], "board"); assert(seen["#334152"], "lit(1.25)")
    assert(seen["#415368"], "lit(1.6)")
    local bb = paintBox("spines")
    seen = colorsPainted(bb)
    assert(seen["#293441"], "board"); assert(seen["#334152"], "lid lit(1.25)")
    assert(seen["#0E1217"], "opening lit(.35)"); assert(seen["#1C242E"], "strip lit(.7)")
    eq(rgb(bb.tint), "#848D97", "count tint")
    F.night = true
    seen = colorsPainted(paintBox("plain"))
    assert(seen["#D7CBBE"], "night board"); assert(seen["#CCBEAD"], "night lit(1.25)")
    bb = paintBox("spines")
    eq(rgb(bb.tint), "#7B7268", "night count tint")
    F.night = false
end)

t.test("custom pair", function()
    looks({ A = { bg = { hex = "#204060" }, fg = { hex = "#F0F0F0" } } })
    local board, ink = Boxes.lookColors("A", LOOK, false)
    eq(rgb(board), "#204060"); eq(rgb(ink), "#F0F0F0")
    -- Another series keeps the defaults.
    board, ink = Boxes.lookColors("B", LOOK, false)
    eq(rgb(board), rgb(SS.boardColor(LOOK, false)))
    eq(rgb(ink), rgb(Box.nameInk(false)))
    looks(nil)
end)

t.test("fg alone keeps the default board", function()
    looks({ A = { fg = { hex = "#102030" } } })
    local board, ink = Boxes.lookColors("A", LOOK, false)
    eq(rgb(board), rgb(SS.boardColor(LOOK, false)))
    eq(rgb(ink), "#102030")
    looks(nil)
end)

t.test("auto ink", function()
    looks({ A = { bg = { hex = "#FFFFFF" } }, B = { bg = { hex = "#000000" } } })
    local _, ink = Boxes.lookColors("A", LOOK, false)
    eq(rgb(ink), "#000000")
    _, ink = Boxes.lookColors("B", LOOK, false)
    eq(rgb(ink), "#FFFFFF")
    -- Night: the board inverts, and the ink follows the board shown.
    _, ink = Boxes.lookColors("A", LOOK, true)
    eq(rgb(ink), "#FFFFFF")
    looks(nil)
end)

t.test("night inverts custom board", function()
    looks({ A = { bg = { hex = "#204060" }, fg = { hex = "#F0F0F0" } } })
    local board, ink = Boxes.lookColors("A", LOOK, true)
    eq(rgb(board), "#DFBF9F"); eq(rgb(ink), "#0F0F0F")
    looks(nil)
end)

t.test("grey stored", function()
    looks({ A = { bg = { grey = 0x80 } } })
    local board = Boxes.lookColors("A", LOOK, false)
    eq(rgb(board), "#808080")
    eq(select("#", Boxes.lookColors("A", LOOK, false)), 5)
    eq(select(3, Boxes.lookColors("A", LOOK, false)), 0x80)
    looks(nil)
end)

t.test("a slipcase paints its front board in the series' color", function()
    looks({ A = { bg = { hex = "#204060" } } })
    F.night = false
    local bb, shape = paintBox("plain")
    eq(shape.style, "slipcase")
    -- The front board: the widest rect, the full box width.
    local front
    for _, r in ipairs(bb.rects) do
        if r.w == shape.w and (not front or r.h > front.h) then front = r end
    end
    assert(front, "no front board painted")
    eq(rgb(front.c), "#204060")
    -- The lit rim is the board scaled up, as from a cover's look.
    assert(colorsPainted(bb)[rgb({ r = 0x28, g = 0x50, b = 0x78 })], "lit(1.25) from the custom board")
    looks(nil)
    local bb2 = paintBox("plain")
    assert(not colorsPainted(bb2)["#204060"], "default board back without a look")
end)

t.test("a white board keeps its faces distinguishable", function()
    looks({ A = { bg = { hex = "#FFFFFF" } } })
    F.night = false
    local bb = paintBox("plain")
    local seen = colorsPainted(bb)
    assert(seen["#FFFFFF"], "the front board stays the custom color")
    -- Lit faces clamped at 255 would all be the board's own white.
    assert(seen["#CCCCCC"], "lid lit(1.25) distinct from the front")
    assert(seen["#9F9F9F"], "rim lit(1.6) distinct from the front")
    looks(nil)
end)

t.test("a spine-out box paints its frame in the series' color, night inverted", function()
    looks({ A = { bg = { hex = "#204060" } } })
    F.night = true
    local bb, shape = paintBox("spines")
    eq(shape.style, "spines")
    local seen = colorsPainted(bb)
    assert(seen["#DFBF9F"], "inverted custom board on the front")
    F.night = false
    looks(nil)
end)

t.test("auto ink judges the surface the name sits on", function()
    -- #A0A0A0: luma 160, light, but 0.7 of it (#707070, 112) is dark.
    looks({ A = { bg = { grey = 0xA0 } } })
    local _, ink = Boxes.lookColors("A", LOOK, false)
    eq(rgb(ink), "#000000")
    _, ink = Boxes.lookColors("A", LOOK, false, .7)
    eq(rgb(ink), "#FFFFFF")
    -- The spine-out box's name, on its lit(.7) strip, takes the strip's ink.
    F.night = false
    local _, _, box = paintBox("spines")
    eq(rgb(box.name.fgcolor), "#FFFFFF")
    -- The slipcase's name is on the board.
    _, _, box = paintBox("plain")
    for _, ln in ipairs(box.name_lines or { box.name }) do eq(rgb(ln.fgcolor), "#000000") end
    looks(nil)
end)

t.test("the flat band paints in the series' color", function()
    local src = F.source("lib/bookshelf_flat_stack_widget.lua")
    assert(src:find("Boxes%.lookColors%(") or src:find("lookColors%("),
        "flat band uses lookColors")
    assert(not src:find("SpineShelf%.boardColor%(self%._band_look"), "band no longer hard-wires boardColor")
end)

t.done()
