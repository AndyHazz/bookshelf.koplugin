-- tests/_test_breadcrumb_search.lua
-- Issue 643: inside a sub-shelf (a shelf of shelves) the chips row, and with
-- it the search button, gives way to the breadcrumb. The button now stands at
-- the breadcrumb's right end: a tap searches, a hold picks how results show,
-- the keys reach it last and land on the crumbs first, and the crumbs keep
-- clear of it however long they get. Drives a real ChipBar with stubbed
-- KOReader UI modules (as _test_breadcrumb_overflow.lua).
-- Run: lua tests/_test_breadcrumb_search.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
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
package.loaded["ui/widget/verticalgroup"]             = klass()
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

local W = 600
local function bar(path, with_search, extra)
    local o = {
        chips = {
            { key = "current", nerd_glyph = "C", action = true },
            { key = "Home", label = "Home" },
            { key = "search", nerd_glyph = "S", action = true, holdable = true },
        },
        active = "Home", width = W, height = 40, chip_pill_label = "Shelves",
        breadcrumb_path = path, crumb_search = with_search,
    }
    for k, v in pairs(extra or {}) do o[k] = v end
    return ChipBar:new(o)
end
local function zoneAt(b, depth)
    for _i, z in ipairs(b._breadcrumb_zones) do
        if z.depth == depth then return z end
    end
end

test("inside a sub-shelf the search button stands at the right end", function()
    local b = bar({ { label = "Comics" } }, true)
    local z = zoneAt(b, ChipBar.CRUMB_SEARCH)
    assert(z, "no search button")
    assert(z.x + z.w == W, "the button ends at " .. (z.x + z.w) .. ", not the strip's end")
    local zs = b._breadcrumb_zones
    assert(zs[#zs] == z, "the button is not the last zone the keys reach")
end)

test("without the flag there is no search button (a drill, search results)", function()
    local b = bar({ { label = "Comics" } }, false)
    assert(not zoneAt(b, ChipBar.CRUMB_SEARCH), "a search button where none was asked for")
end)

test("a tap searches; a hold picks how results show", function()
    local changed, held
    local b = bar({ { label = "Comics" } }, true, {
        on_change = function(k) changed = k end,
        on_hold = function(k) held = k end,
        on_breadcrumb = function() error("tap went to the crumbs") end,
    })
    b.dimen = { x = 0, y = 0, w = W, h = 40 }
    local z = zoneAt(b, ChipBar.CRUMB_SEARCH)
    local pos = { x = z.x + 5, y = 5 }
    assert(b:onTapStrip(nil, { pos = pos }) == true)
    assert(changed == "search", "the tap sent " .. tostring(changed))
    assert(b:onHoldStrip(nil, { pos = pos }) == true)
    assert(held == "search", "the hold sent " .. tostring(held))
end)

test("long crumbs keep clear of the button", function()
    local b = bar({ { label = string.rep("p", 200) }, { label = string.rep("x", 200) } }, true)
    local z = zoneAt(b, ChipBar.CRUMB_SEARCH)
    for _i, c in ipairs(b._breadcrumb_zones) do
        if c ~= z then
            assert(c.x + c.w <= z.x, "a crumb runs to " .. (c.x + c.w) .. ", under the button at " .. z.x)
        end
    end
end)

test("on two rows the button stays on the crumbs' row", function()
    local b = bar({ { label = "Comics" } }, true, { rows = 2 })
    local z = zoneAt(b, ChipBar.CRUMB_SEARCH)
    assert(z and (z.y or 0) == 0, "the button left the crumbs' row")
end)

-- The widget side: the keys land on where you are, not the button.
test("the keys land on the last crumb, not the search button", function()
    local src = io.open("lib/bookshelf_widget.lua"):read("*a")
    local fn = src:match("\n(function BookshelfWidget%._lastCrumbDepth%(.-\nend)\n")
    assert(fn, "_lastCrumbDepth moved")
    local env = setmetatable({ ChipBar = ChipBar, BookshelfWidget = {} }, { __index = _G })
    local chunk = assert((loadstring or load)(fn:gsub("^function BookshelfWidget%._lastCrumbDepth", "return function"), "x", "t", env))
    if setfenv then setfenv(chunk, env) end
    local last = chunk()
    assert(last({ { depth = 0 }, { depth = 1 }, { depth = ChipBar.CRUMB_SEARCH } }) == 1)
    assert(last({ { depth = 0 } }) == 0)
    assert(not src:find("self._crumb_cursor_depth = zones[#zones].depth", 1, true),
        "a key entry still lands on the last zone")
    assert(src:find("crumb_search = shelf_crumbs > 0", 1, true), "the widget no longer asks for the button in a sub-shelf")
end)

print(string.format("%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
