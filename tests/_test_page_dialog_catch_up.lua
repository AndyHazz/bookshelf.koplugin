-- tests/_test_page_dialog_catch_up.lua
-- Taps made while the shelf is drawn reach a menu together, with no repaint
-- between them. The first lays the page out again, and a button knows where
-- it is only once painted: the rest were lost (Arrange's Size on the PW5,
-- two of every five quick taps). PageDialog:catchUp paints the page first.
-- Usage (from plugin root): lua tests/_test_page_dialog_catch_up.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local src = io.open("lib/bookshelf_page_dialog.lua"):read("*a")
local body = src:match("\n(function PageDialog:catchUp%(.-\nend)\n")
assert(body, "no catchUp")
local painted, showing = 0, true
local env = setmetatable({
    PageDialog = {},
    UIManager = { isWidgetShown = function() return showing end,
                  forceRePaint = function() painted = painted + 1 end },
}, { __index = _G })
if _G.setfenv then local f = loadstring(body); setfenv(f, env); f()
else load(body, "catchUp", "t", env)() end

t.test("a page laid out again is painted before the next gesture; one on screen is not", function()
    local d = setmetatable({ _unpainted = true }, { __index = env.PageDialog })
    d:catchUp(); eq(painted, 1)
    d._unpainted = nil
    d:catchUp(); eq(painted, 1, "painted again for every gesture")
    showing, d._unpainted = false, true
    d:catchUp(); eq(painted, 1, "a closed dialog painted")
end)

t.test("a refresh marks the page, its paint clears it, a gesture asks", function()
    local refresh = src:match("\nfunction PageDialog:refresh%(%)\n(.-)\nend\n")
    assert(refresh:find("self:_build()\n    self._unpainted = true", 1, true), "refresh doesn't mark it")
    local paint = src:match("\n    function frame:paintTo%(bb, x, y%)\n(.-)\n    end\n")
    assert(paint:find("._unpainted = nil", 1, true), "painting doesn't clear it")
    local ev = src:match("\nfunction PageDialog:handleEvent%(event%)\n(.-)\nend\n")
    assert(ev:find('^    if event.handler == "onGesture" then self:catchUp%(%) end'), "a gesture is looked at first")
end)

-- The two Arrange menus look at a gesture before the dialog does.
t.test("the Arrange menus catch up before they look for a book or a piece", function()
    for _i, f in ipairs({ "lib/bookshelf_widget_curated.lua", "lib/bookshelf_widget.lua" }) do
        local s = io.open(f):read("*a")
        local at = s:find("if ev and self.catchUp then self:catchUp() end", 1, true)
        assert(at, f .. ": no catchUp")
    end
end)

t.done()
