-- The footer's band comes from its anchor, not the row's painted place: the
-- row's dimen.y stays 0, which put the band above the shelf and ran every
-- page turn's animation on over the footer.
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, is = H.runner(), H.eq
local WIDGET = io.open("lib/bookshelf_widget.lua"):read("*a")
local src = WIDGET:match("\n(function BookshelfWidget%._footerBand%(.-\nend)\n")
assert(src, "_footerBand moved")
local BW = {}
local env = setmetatable({ BookshelfWidget = BW, Geom = { new = function(_s, g) return g end } }, { __index = _G })
local chunk = assert((loadstring or load)(src, "fb", "t", env))
if setfenv then setfenv(chunk, env) end
chunk()

t.test("the band sits on the anchor's bottom edge, whatever the row's own y says", function()
    local b = BW._footerBand({ dimen = { w = 1236, h = 1640 } }, { dimen = { x = 0, y = 0, w = 1236, h = 87 } })
    is(b.y, 1640 - 87); is(b.h, 87); is(b.x, 0); is(b.w, 1236)
end)

t.test("a narrower row is centred, as BottomContainer paints it", function()
    local b = BW._footerBand({ dimen = { x = 0, y = 0, w = 1236, h = 1640 } }, { dimen = { w = 1200, h = 80 } })
    is(b.x, 18); is(b.y, 1560)
end)

t.test("an unknown size gives no band", function()
    is(BW._footerBand(nil, { dimen = { w = 1, h = 1 } }), nil)
    is(BW._footerBand({ dimen = { w = 1, h = 1 } }, nil), nil)
    is(BW._footerBand({ dimen = { w = 1 } }, { dimen = { w = 1, h = 1 } }), nil)
end)

t.test("the page turn asks _footerBand", function()
    assert(WIDGET:find("local footer_band  = BookshelfWidget._footerBand(prev_anchor, prev_row)", 1, true))
end)
t.done()
