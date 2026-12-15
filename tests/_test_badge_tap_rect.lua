-- A shelf label (section badge) answers a tap wherever it was drawn: the
-- page is mostly composed in an offscreen buffer the size of the screen and
-- copied across, and a badge drawn only there used to leave no tap area, so
-- a tap on a laid-flat series' or a sub-shelf's label did nothing.
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
local SS = F.configure(require("lib/bookshelf_spine_shelf"))

local function buf(w, h)
    return { getWidth = function() return w end, getHeight = function() return h end }
end

t.test("the screen's own buffer is aligned", function()
    local sb = buf(1236, 1648)
    eq(SS.screenAligned(sb, sb), true)
end)

t.test("an offscreen buffer the size of the screen is aligned", function()
    eq(SS.screenAligned(buf(1236, 1648), buf(1236, 1648)), true)
end)

t.test("a row's own smaller buffer is not", function()
    eq(SS.screenAligned(buf(1236, 300), buf(1236, 1648)), false)
    eq(SS.screenAligned(buf(600, 1648), buf(1236, 1648)), false)
end)

t.test("no buffer, or one without a size, is not", function()
    eq(SS.screenAligned(nil, buf(1, 1)), false)
    eq(SS.screenAligned({}, buf(1, 1)), false)
end)

t.test("a badge keeps its tap area from any screen-aligned paint", function()
    local src = io.open("lib/bookshelf_spine_shelf.lua"):read("*a")
    local body = src:match("\nfunction ShelfBadges:drawAt%(bb, x, y%).-\nend\n")
    assert(body, "drawAt not found")
    local a = body:find("if SpineShelf.screenAligned(bb, Screen.bb) then", 1, true)
    assert(a, "tap area not recorded for screen-aligned buffers")
    local r = body:find("s._rect = {", a, true)
    local e = body:find("end", a, true)
    assert(r and r < e, "the rect is not set under screenAligned")
end)

t.done()
