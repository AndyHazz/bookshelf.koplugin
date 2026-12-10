-- tests/_test_module_settings_close.lua
-- Module settings dialogs have a close X on their title (Kit.withClose), which
-- closes them the way a tap outside does.
--
-- Usage (from plugin root): lua tests/_test_module_settings_close.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local src = io.open("lib/bookshelf_module_kit.lua"):read("*a")
local body = src:match("\nfunction Kit%.withClose%(spec%)\n(.-)\nend\n")
assert(body, "Kit.withClose is gone")
local withClose = assert(load("local spec = ...\n" .. body))

t.test("with a title, the X sits on the title line and closes as a tap outside does", function()
    local built
    local function stub(name, t) package.loaded[name] = t end
    stub("ui/widget/buttondialog", { init = function(self)
        local title = { getSize = function() return { w = 400, h = 40 } end }
        self.title_group = { { title } }
        built = self
    end })
    stub("ui/geometry", { new = function(_s, o) return o end })
    local x_widget
    stub("ui/widget/iconbutton", { new = function(_s, o) x_widget = o; return o end })
    stub("ui/widget/overlapgroup", { new = function(_s, o) return o end })
    stub("ui/widget/container/rightcontainer", { new = function(_s, o) return o end })
    local closed = 0
    local spec = { title = "Reading goals", buttons = { { { text = "Daily" } } } }
    spec.onClose = function() closed = closed + 1 end
    withClose(spec)
    eq(#spec.buttons, 1, "a title gets the X, not a row")
    spec:init()
    eq(built, spec)
    eq(x_widget.icon, "close"); eq(x_widget.height, 40, "the X is the title line's height")
    x_widget.callback()
    eq(closed, 1)
end)

-- Stubs for a title of `lines` lines, `line_h` each, 400 wide; a re-wrap at a
-- narrower width takes `narrow_lines` lines.
local function stubTitle(lines, line_h, narrow_lines, align)
    local function stub(name, v) package.loaded[name] = v end
    local made = {}
    local function tb(o, n)
        o.line_height_px = line_h
        o.getSize = function() return { w = o.width, h = n * line_h } end
        o.free = function() o.freed = true end
        return o
    end
    local title = tb({ text = "A long title", width = 400, face = "f", alignment = align or "center" }, lines)
    stub("ui/widget/buttondialog", { init = function(self) self.title_group = { { title } } end })
    stub("ui/widget/textboxwidget", { new = function(_s, o)
        made[#made + 1] = o
        return tb(o, narrow_lines)
    end })
    stub("ui/geometry", { new = function(_s, o) return o end })
    local x_widget
    stub("ui/widget/iconbutton", { new = function(_s, o) x_widget = o; return o end })
    stub("ui/widget/overlapgroup", { new = function(_s, o) return o end })
    stub("ui/widget/container/rightcontainer", { new = function(_s, o) return o end })
    stub("ui/widget/container/centercontainer", { new = function(_s, o) o.centred = true; return o end })
    stub("ui/widget/container/leftcontainer", { new = function(_s, o) o.left = true; return o end })
    local spec = { title = "A long title" }
    withClose(spec)
    spec:init()
    return spec, title, made, function() return x_widget end
end

t.test("a title on two lines keeps a one-line X, at the top", function()
    local spec, _title, _made, x = stubTitle(2, 40, 2)
    eq(x().height, 40, "the X is one line high, not the title's two")
    eq(x().width, 40)
    local right = spec.title_group[1][1][2]
    eq(right.dimen.h, 40, "the X sits on the first line")
end)

t.test("the title re-wraps clear of the X when that keeps its height", function()
    local spec, title, made = stubTitle(2, 40, 2)
    eq(#made, 1)
    eq(made[1].width, 400 - 2 * 40, "a centred title keeps clear of the X on both sides")
    eq(made[1].alignment, "center")
    assert(title.freed, "the first wrap is freed")
    local shown = spec.title_group[1][1][1]
    assert(shown.centred and shown[1] == made[1], "the narrower title is centred in the line")
end)

t.test("a re-wrap that would add a line keeps the title as it was", function()
    local spec, title, made = stubTitle(1, 40, 2)
    assert(made[1].freed, "the trial wrap is freed")
    assert(not title.freed)
    eq(spec.title_group[1][1][1], title)
end)

t.test("a left-aligned title keeps clear of the X on the right only", function()
    local spec, _title, made = stubTitle(1, 40, 1, "left")
    eq(made[1].width, 400 - 40)
    assert(spec.title_group[1][1][1].left, "and stays at the left")
end)

t.test("with no title, a Close row at the foot", function()
    local closed = 0
    local spec = { buttons = { { { text = "Daily" } } } }
    spec.onClose = function() closed = closed + 1 end
    withClose(spec)
    eq(spec.buttons[2][1].text, "Close")
    spec.buttons[2][1].callback()
    eq(closed, 1)
end)

t.test("every built-in module's settings dialog has it", function()
    for _i, name in ipairs({ "clock", "last_books", "analogue_clock", "action", "countdown",
            "random_unread", "ornament", "quote_of_day", "weather", "reading_streak", "shelf",
            "trivia", "reading_goal", "daily_fun" }) do
        local m = io.open("micromodules/" .. name .. ".lua"):read("*a")
        assert(m:find('ButtonDialog:new(require("lib/bookshelf_module_kit").withClose{', 1, true),
            name .. "'s settings have no close X")
    end
end)

t.done()
