-- tests/_test_breadcrumb_overflow.lua
-- A long folder or shelf name in the breadcrumb (a manga's full title, say)
-- ran past the strip: the parent-dropping loop only drops parent pills, and
-- the deepest crumb had no width limit. It is now cut short with an ellipsis
-- to what is left, and a parent pill is held to about half the strip. Drives a
-- real ChipBar with stubbed KOReader UI modules; the stub TextWidget measures
-- 9px a character and honours max_width the way KOReader's does.
-- Run: lua tests/_test_breadcrumb_overflow.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local function klass()
    local c = {}; c.__index = c
    function c:extend(t) t = t or {}; setmetatable(t, self); t.__index = t; return t end
    function c:new(o) o = o or {}; setmetatable(o, self); if o.init then o:init() end; return o end
    return c
end

package.loaded["ui/widget/container/inputcontainer"] = klass()
package.loaded["ui/widget/container/framecontainer"]  = klass()
package.loaded["ui/widget/container/centercontainer"] = klass()
package.loaded["ui/widget/overlapgroup"]              = klass()
package.loaded["ui/widget/horizontalgroup"]           = klass()
package.loaded["ui/widget/horizontalspan"]            = klass()
package.loaded["ui/widget/widget"]                    = klass()
package.loaded["ui/widget/linewidget"]                = klass()
package.loaded["ui/widget/iconwidget"]                = klass()
local TW = klass()
function TW:getSize()
    local w = #(self.text or "") * 9
    if self.max_width and self.max_width < w then w = self.max_width end
    return { w = w, h = 16 }
end
function TW:free() end
package.loaded["ui/widget/textwidget"]    = TW
package.loaded["ui/widget/textboxwidget"] = klass()
package.loaded["ui/geometry"]   = { new = function(_, t) return t or {} end }
package.loaded["ui/gesturerange"] = { new = function(_, t) return t or {} end }
package.loaded["ui/size"] = {
    padding = { default = 4, large = 8, small = 3, fullscreen = 16 },
    border  = { thin = 1, thick = 3 }, line = { medium = 1 },
}
package.loaded["ui/font"] = { getFace = function() return {} end }
package.loaded["ui/uimanager"] = { setDirty = function() end }
package.loaded["ffi/blitbuffer"] = { COLOR_BLACK = 0, COLOR_WHITE = 0xFF, gray = function(v) return v end }
package.loaded["device"] = { screen = { scaleBySize = function(_, n) return n end } }
package.loaded["lib/bookshelf_fonts"] = { getFace = function() return {}, false end }
package.loaded["lib/bookshelf_text_segments"] = {
    upper = function(s) return s end,
    labelSegments = function(s) return { { text = s or "", class = "text" } } end,
}
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(_, default) return default end,
    isTrue = function() return false end,
    nilOrTrue = function() return true end,
    generation = function() return 0 end,
}

local ChipBar = dofile("lib/bookshelf_chip_bar.lua")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end

local function crumbs(path, width)
    return ChipBar:new{
        chips = { { key = "current", nerd_glyph = "C", action = true }, { key = "Home", label = "Home" } },
        active = "Home", width = width, height = 40, chip_pill_label = "Home",
        breadcrumb_path = path,
    }
end
local function zoneAt(b, depth)
    for _i, z in ipairs(b._breadcrumb_zones) do
        if z.depth == depth then return z end
    end
end
local function lastEnd(b)
    local e = 0
    for _i, z in ipairs(b._breadcrumb_zones) do
        if z.x + z.w > e then e = z.x + z.w end
    end
    return e
end

test("a 200-character current folder is cut short to fit the strip", function()
    local b = crumbs({ { label = "Manga" }, { label = string.rep("x", 200) } }, 600)
    local z = zoneAt(b, 2)
    assert(z, "no zone for the deepest crumb")
    assert(z.x + z.w <= 600, "the deepest crumb ends at " .. (z.x + z.w) .. ", past 600")
    assert(z.w > 0, "the deepest crumb was squeezed to nothing")
end)

test("short labels are unchanged", function()
    local b = crumbs({ { label = "Manga" }, { label = "Berserk" } }, 600)
    local z = zoneAt(b, 2)
    assert(z.w == #"Berserk" * 9, "a short name was cut: w = " .. z.w)
    assert(zoneAt(b, 1).w > 0)
end)

test("a long parent pill is held to about half the strip", function()
    local b = crumbs({ { label = string.rep("p", 200) }, { label = "Vol" } }, 600)
    local z = zoneAt(b, 1)
    assert(z, "the long parent was dropped instead of cut short")
    assert(z.w <= 300, "the parent pill is " .. z.w .. "px of a 600px strip")
    -- An ellipsis pill also taps to depth 1; the cut parent is much wider.
    assert(z.w >= 200, "the parent was swapped for an ellipsis pill (" .. z.w .. "px)")
    assert(lastEnd(b) <= 600, "the trail runs to " .. lastEnd(b))
    assert(zoneAt(b, 2).w == 27, "the current folder was cut needlessly")
end)

test("a long parent and a long current folder both fit", function()
    local b = crumbs({ { label = string.rep("p", 200) }, { label = string.rep("x", 200) } }, 600)
    assert(lastEnd(b) <= 600, "the trail runs to " .. lastEnd(b))
end)

print(string.format("%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
