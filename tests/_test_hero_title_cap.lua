-- tests/_test_hero_title_cap.lua
-- A very long title (Chronicles of an Aristocrat Reborn in Another World:
-- The Apostle of the Gods Who Know No Self-Restraint, Volume 1: four lines)
-- pushed the description and every pill out of the top panel. The title is
-- capped at a few lines, cut with an ellipsis, so the rest keeps its place.
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t = H.runner()
local src = io.open("lib/bookshelf_hero_card.lua"):read("*a")

local body = src:match("\n(local function titleCapH%(.-\nend)\n")
assert(body, "titleCapH moved")
local titleCapH = assert(load(body .. "\nreturn titleCapH"))()

t.test("two lines in a short panel, three in a tall one", function()
    local lh = 40
    H.eq(titleCapH(lh, 240, 0, 0), 2 * lh)
    H.eq(titleCapH(lh, 600, 0, 0), 3 * lh)
end)

t.test("never more than the room left, never less than one line", function()
    local lh = 40
    H.eq(titleCapH(lh, 600, 300, 250), 50)
    H.eq(titleCapH(lh, 200, 180, 100), lh)
end)

t.test("the title is built with the cap", function()
    assert(src:find("titleCapH(title_lh, cover_h, top_used, reserve)", 1, true),
        "the title's height is not capped by titleCapH")
end)

t.done()
