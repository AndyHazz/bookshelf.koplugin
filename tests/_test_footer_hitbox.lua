-- The pager's hit boxes are the footer band exactly (measured on the rig,
-- PW5 size, 87px band): the chevrons had grown to 95, 4px into the shelf
-- above, and the counter was 80, stopping short of the screen's bottom edge.
-- Each icon or label stays centred in the band above its tap room.
--
-- Usage (from plugin root): lua tests/_test_footer_hitbox.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, is = H.runner(), H.eq
local WIDGET = io.open("lib/bookshelf_widget.lua"):read("*a")
local src = WIDGET:match("\n(function BookshelfWidget%._fitFooterButton%(.-\nend)\n")
assert(src, "_fitFooterButton moved")
local BW = {}
local env = setmetatable({ BookshelfWidget = BW }, { __index = _G })
local chunk = assert((loadstring or load)(src, "ffb", "t", env))
if setfenv then setfenv(chunk, env) end
chunk()

local function button(content_h)
    return { frame = { margin = 7, bordersize = 0, padding = 4 },
             dimen = { w = 156, h = content_h + 2 * 7 + 2 * 4 },
             label_widget = { getSize = function() return { w = 50, h = content_h } end } }
end

t.test("an icon and a label both come out the band's height", function()
    for _i, c in ipairs({ 53, 38 }) do
        local b = button(c)
        BW._fitFooterButton(b, 87, 20)
        is(b.dimen.h, 87)
        is(b.frame.margin * 2 + b.frame.padding_top + c + b.frame.padding_bottom, 87)
    end
end)

t.test("icon and label share a centre line, above the tap room", function()
    local icon, label = button(53), button(38)
    BW._fitFooterButton(icon, 87, 20)
    BW._fitFooterButton(label, 87, 20)
    local function centre(b, c) return 7 + b.frame.padding_top + c / 2 end
    assert(math.abs(centre(icon, 53) - centre(label, 38)) <= 1, "icon and label off line")
    assert(math.abs(centre(icon, 53) - (87 - 20) / 2) <= 1, "not centred above the tap room")
end)

t.test("the pager fits all five to the band", function()
    assert(WIDGET:find("BookshelfWidget._fitFooterButton(b, label_h, hit_extension)", 1, true))
end)

t.test("a button not built yet is left alone", function()
    BW._fitFooterButton({}, 87, 20)
    BW._fitFooterButton(nil, 87, 20)
end)
t.done()
