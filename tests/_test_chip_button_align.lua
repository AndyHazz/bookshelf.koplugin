-- tests/_test_chip_button_align.lua
-- A kit button with an icon and a label has them at its left, so buttons of
-- one width stacked in a column (the layout editor's Settings, Style and
-- Remove) line up (maintainer); a label or an icon alone stays centred.
--
-- Usage (from plugin root): lua tests/_test_chip_button_align.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
unpack = unpack or table.unpack   -- KOReader's LuaJIT has it

local function widget(kind)
    local C = { kind = kind }
    function C:new(o)
        o = o or {}
        o.kind = kind
        o.getSize = o.getSize or self.getSize or function(self)
            if self.dimen and self.dimen.w then return { w = self.dimen.w, h = self.dimen.h or 10 } end
            local w = 0
            for _i, c in ipairs(self) do w = w + c:getSize().w end
            return { w = math.max(w, self.width or 10), h = 10 }
        end
        return o
    end
    function C:extend(o) o = o or {}; for k, v in pairs(self) do if o[k] == nil then o[k] = v end end; return o end
    return C
end
for _i, name in ipairs({ "ui/widget/container/centercontainer", "ui/widget/container/leftcontainer",
        "ui/widget/container/framecontainer", "ui/widget/container/inputcontainer",
        "ui/widget/horizontalgroup", "ui/widget/horizontalspan", "ui/widget/iconwidget",
        "ui/widget/container/widgetcontainer", "lib/bookshelf_colour_text" }) do
    package.loaded[name] = widget(name)
end
package.loaded["ffi/blitbuffer"] = { COLOR_BLACK = 0, COLOR_WHITE = 1, COLOR_DARK_GRAY = 2,
    COLOR_GRAY = 3, COLOR_LIGHT_GRAY = 4 }
package.loaded["ui/geometry"] = { new = function(_s, o) return o end }
package.loaded["ui/gesturerange"] = { new = function(_s, o) return o end }
package.loaded["ui/size"] = { border = { default = 1 }, radius = { default = 4 } }
package.loaded["device"] = { screen = { scaleBySize = function(_s, v) return v end } }
package.loaded["lib/bookshelf_space"] = { px = function(v) return v end, radius = { default = 4 } }
package.loaded["lib/bookshelf_cap_centre"] = { centre = function(w) return w end }

local Chip = require("lib/bookshelf_chip_button")
local function content(o)
    local btn = Chip.build(o)
    return btn[1][1].kind
end

t.test("an icon and a label start at the left", function()
    eq(content{ text = "Settings", icon_glyph = "G", height = 40, width = 200 },
        "ui/widget/container/leftcontainer")
end)

t.test("a label or an icon alone is centred", function()
    eq(content{ text = "Done", height = 40, width = 200 }, "ui/widget/container/centercontainer")
    eq(content{ icon_glyph = "G", height = 40, width = 200 }, "ui/widget/container/centercontainer")
end)

-- A row of one-width nudges ("-10" beside "-"): centred, icon and label both.
t.test("centre centres an icon and a label", function()
    eq(content{ text = "10", icon_glyph = "G", height = 40, width = 200, centre = true },
        "ui/widget/container/centercontainer")
end)

-- The symbols font's minus ran wider and heavier than its plus, so "-10"
-- read wider than "+10": the steppers' signs are drawn, one size and one
-- stroke (maintainer), in every stepper.
t.test("a drawn minus and plus match", function()
    local m, p = Chip.sign(-1, 36), Chip.sign(1, 36)
    eq(m:getSize().w, p:getSize().w); eq(m.stroke, p.stroke); eq(m.len, p.len)
    eq((m.len - m.stroke) % 2, 0, "the bars are not centred")
    eq(Chip.build{ sign = -1, height = 40 }[1][1][1][1].sign, -1)
    for _i, f in ipairs({ "lib/bookshelf_editor_page.lua", "lib/bookshelf_slider.lua",
                          "lib/bookshelf_ornament_menu.lua", "lib/bookshelf_module_grid_editor.lua" }) do
        local src = io.open(f):read("*a")
        assert(src:find("sign = ", 1, true), f .. " has no drawn signs")
        assert(src:find("Kit.NUDGE_PAD", 1, true), f .. " has its own nudge padding")
        assert(not src:find("Kit.MINUS", 1, true) and not src:find("Kit.PLUS", 1, true),
            f .. " still uses the font's minus or plus")
    end
end)

-- A stepper's own - and + read small in their buttons: the sign alone is
-- drawn larger, the button (so its hit area) staying the size it was
-- (maintainer, 2026-12-22). Beside a number ("-10") it keeps the number's size.
t.test("a sign alone is drawn larger in a button of the same size", function()
    local function outer(b)
        local f = b[1]
        return f[1].dimen.w + f.padding_left + f.padding_right + 2 * f.bordersize
    end
    for _i, sign in ipairs({ -1, 1 }) do
        for _j, w in ipairs({ 0, 40, 68, 120 }) do
            local small = Chip.sign(sign, 32)
            local b = Chip.build{ sign = sign, sign_px = 32, height = 68, width = w,
                pad_h = 20, border = 3 }
            local drawn = b[1][1][1][1]
            assert(drawn.len >= small.len * 1.4, "the sign is no larger: " .. drawn.len)
            eq((drawn.len - drawn.stroke) % 2, 0, "the bars are not centred")
            eq(outer(b), math.max(small.len + 2 * 20 + 2 * 3, w), "the button changed width")
            eq(b[1][1].dimen.h, 68 - 2 * 3, "the button changed height")
        end
    end
    local big = Chip.build{ sign = -1, sign_px = 32, text = "10", face = { size = 32 }, height = 68 }
    eq(big[1][1][1][1].len, Chip.sign(-1, 32).len, "the sign beside a number grew")
    -- No room for it inside the border: the sign stays as it was.
    local tight = Chip.build{ sign = 1, sign_px = 32, height = 200, pad_h = 6, border = 3 }
    eq(tight[1][1][1][1].len, Chip.sign(1, 32).len, "the sign ran into the border")
end)

-- The chevrons beside the signs are drawn too (maintainer, 2026-12-22): the
-- font's looked small and thin next to them. Painted in the glyph's own box,
-- so the button is the size it was.
t.test("a chevron alone is drawn to match the signs, the button no bigger", function()
    local glyphs = { up = "\xEE\xA1\x82", down = "\xEE\xA0\xBF", left = "\xEE\xA1\x80",
        right = "\xEE\xA1\x81" }
    local sign = Chip.build{ sign = 1, sign_px = 32, height = 78, pad_h = 20, border = 3 }[1][1][1][1]
    for dir, g in pairs(glyphs) do
        local b = Chip.build{ icon_glyph = g, icon_face = {}, height = 78, pad_h = 20, border = 3 }
        local c = b[1][1][1][1]
        eq(c.dir, dir); eq(c.count, 1); eq(c.stroke, sign.stroke, "not the signs' stroke")
        assert(c.len < sign.len and c.len >= sign.len * 0.9, "not near the signs' size: " .. c.len .. " to " .. sign.len)
        eq(c:getSize().w, 10); eq(c:getSize().h, 10)     -- the stub glyph's box
        eq(b[1].padding_left, 20)
    end
    eq(Chip.build{ icon_glyph = "\xEE\xA0\xBC", icon_face = {}, height = 78 }[1][1][1][1].count, 2)
    -- Another glyph, or a chevron beside a label, stays the font's.
    eq(Chip.build{ icon_glyph = "G", icon_face = {}, height = 78 }[1][1][1][1].dir, nil)
    eq(Chip.build{ icon_glyph = glyphs.left, icon_face = {}, text = "Page", face = {}, height = 78 }[1][1][1][1].dir, nil)
end)

t.test("the drawn chevron is symmetrical, and the four ways are one shape", function()
    local function map(dir)
        local m, x0, x1, y0, y1 = {}, 1e9, -1e9, 1e9, -1e9
        for _i, p in ipairs(Chip.chevronPixels(dir, 1, 28, 4)) do
            m[p[1] .. "," .. p[2]] = p[3]
            x0, x1 = math.min(x0, p[1]), math.max(x1, p[1])
            y0, y1 = math.min(y0, p[2]), math.max(y1, p[2])
        end
        return m, x1 - x0 + 1, y1 - y0 + 1
    end
    local r, rw, rh = map("right")
    assert(math.abs(rh - 28) <= 2, "not the length asked for: " .. rh)
    assert(rw < rh, "a right chevron is taller than it is wide")
    local l, u, d = map("left"), map("up"), map("down")
    for k, a in pairs(r) do
        local x, y = k:match("(-?%d+),(-?%d+)"); x, y = tonumber(x), tonumber(y)
        eq(r[x .. "," .. (-1 - y)], a, "not symmetrical")
        eq(l[(-1 - x) .. "," .. y], a, "left is not right mirrored")
        eq(d[y .. "," .. x], a, "down is not right turned")
        eq(u[y .. "," .. (-1 - x)], a, "up is not down mirrored")
    end
end)

-- Module arrange's nudges (Width and Height's - and +, the d-pad, the page
-- arrows) were three sizes (maintainer): one width, centred, as every stepper.
t.test("module arrange's nudges are one width", function()
    local src = io.open("lib/bookshelf_module_grid_editor.lua"):read("*a")
    assert(src:find("nudge_w = Kit.nudgeWidth(", 1, true), "no shared nudge width")
    assert(src:find("width = nudge_w, centre = true", 1, true), "nudges not one width")
    assert(not src:find("width = h, pad_h", 1, true), "square signs still")
    assert(not src:find("glyph = glyph, h = h, pad_h", 1, true), "chevrons sized on their own")
end)

-- A greyed label alone was too easy to miss: a button that can't act has a
-- grey border too, everywhere a kit button is used (maintainer).
t.test("a disabled button's border is grey, an enabled one's is not", function()
    eq(Chip.build{ text = "+", height = 40, enabled = false }[1].color, 4)
    eq(Chip.build{ text = "+", height = 40 }[1].color, nil)
end)

-- The layout editor's footer buttons sit flush on the screen's bottom edge.
t.test("square_bottom reaches the frame", function()
    eq(Chip.build{ text = "Add", height = 40, square_bottom = true }[1].square_bottom, true)
    eq(Chip.build{ text = "Add", height = 40 }[1].square_bottom, nil)
end)

-- And open at the bottom: no line along the screen's edge, the sides run
-- down off it, so they read as standing on the edge on purpose, not cut
-- off by it (maintainer, 2026-10-31).
t.test("a square-bottomed button has no bottom border", function()
    local src = io.open("lib/bookshelf_chip_button.lua"):read("*a")
    local block = assert(src:match("if self%.square_bottom and r > 0 and self%.dimen then(.-)\n    end\n    if %(self%.inverted"))
    assert(not block:find("y + h - b, w, b", 1, true), "it still draws a bottom border")
    assert(block:find("Color.paintRect(bb, x, y + h - r, b, r, ink)", 1, true), "its sides stop short")
    local kit = io.open("lib/bookshelf_popup_kit.lua"):read("*a")
    assert(kit:find("h - (square_bottom and t or 2 * t)", 1, true), "the keys' ring closes the bottom")
end)

t.done()
