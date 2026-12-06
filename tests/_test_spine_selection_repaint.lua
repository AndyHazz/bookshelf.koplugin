-- tests/_test_spine_selection_repaint.lua
-- The first tap on a spine shelf must lift the book.
--
-- WHAT NEEDS PINNING. _repaintSpineSelection(old_fp, new_fp) is asked with
-- old_fp = nil on the first tap after a shelf is built. It walked
-- `ipairs({ old_fp, new_fp })`, and ipairs stops at the first nil: with a nil
-- old key the loop never ran for the NEW one, so the slot was found in the
-- registry (the diagnostic printed it) and never flipped. Every later tap
-- has a non-nil old key and works, which is how this hid behind "the first
-- tap after a restart never lifts" through two rounds of fixes, one of which
-- papered over it with a full rebuild.
--
-- Usage (from plugin root): lua tests/_test_spine_selection_repaint.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

-- Pull the method out of the widget by name and run it against a fake self;
-- its upvalues become globals we stub (see reference_widget_body_extraction).
local src = io.open("lib/bookshelf_widget.lua"):read("a")
local body = src:match("\nfunction BookshelfWidget:_repaintSpineSelection%(old_fp, new_fp%)\n.-\nend\n")
assert(body, "could not locate _repaintSpineSelection")
local chunk = body:gsub("^\nfunction BookshelfWidget:_repaintSpineSelection%(", "return function(self, ")
local dirty = {}
local env = setmetatable({
    _gettime = function() return 0 end,
    logger   = { dbg = function() end, info = function() end, warn = function() end },
    Screen   = { scaleBySize = function(_s, n) return n end },
    UIManager = { setDirty = function(_u, _w, how) dirty[#dirty + 1] = how end },
    BookshelfWidget = {},
}, { __index = _G })
local fn = assert(load(chunk, "repaint", "t", env))()

local function geom(x, y, w, h)
    local g = { x = x, y = y, w = w, h = h }
    g.copy = function(s) return geom(s.x, s.y, s.w, s.h) end
    return g
end
local function shelf(slots_per_row)
    -- Two rows, each an OverlapGroup{ plank, recess, HorizontalGroup } with
    -- the slot registry rowWidget attaches.
    local vg = { [1] = "hero", [2] = "chips" }
    local self = { _shelf_dims = { n_shelves = 2, shelf_top_idx = 3 }, _inner_vgroup = vg,
                   _swapShelvesInPlace = function(s) s._swapped = true end }
    for r = 1, 2 do
        local row = { "plank", "recess", {} }
        row._slots_by_fp = {}
        for _, fp in ipairs(slots_per_row[r] or {}) do
            row._slots_by_fp[fp] = { entry = {}, book = { filepath = fp },
                                     dimen = geom(10 * r, 100 * r, 30, 300), is_selected = false }
        end
        vg[3 + 2 * (r - 1)] = row
    end
    return self
end

t.test("first tap: a nil old key still flips the new slot", function()
    local self = shelf{ { "/a.epub", "/b.epub" }, { "/c.epub" } }
    dirty = {}
    fn(self, nil, "/b.epub")
    eq(self._inner_vgroup[3]._slots_by_fp["/b.epub"].is_selected, true,
        "the tapped book was not lifted")
    eq(#dirty, 1, "exactly one repaint")
    assert(type(dirty[1]) == "function", "the repaint should be scoped to the slot, not the widget")
end)

t.test("later tap: the old slot drops and the new one lifts", function()
    local self = shelf{ { "/a.epub", "/b.epub" }, { "/c.epub" } }
    self._inner_vgroup[3]._slots_by_fp["/b.epub"].is_selected = true
    dirty = {}
    fn(self, "/b.epub", "/c.epub")
    eq(self._inner_vgroup[3]._slots_by_fp["/b.epub"].is_selected, false)
    eq(self._inner_vgroup[5]._slots_by_fp["/c.epub"].is_selected, true)
    eq(#dirty, 1)
end)

-- The region the repaint asked for.
local function region()
    local how = dirty[#dirty]
    assert(type(how) == "function", "no scoped repaint")
    local _m, r = how()
    return r
end

t.test("a spine reaches into the strip above its row; a face-out only its own stack", function()
    local self = shelf{ { "/a.epub" }, {} }
    self._spine_lift_headroom = 50
    dirty = {}
    fn(self, nil, "/a.epub")
    local r = region()
    eq(r.y, 100 - 50, "a spine as tall as the shelf rises above its slot")
    -- A face-out: raised in place inside its own stack (_setLifted), and
    -- only the part of the stack the lift moves (_liftRect) is refreshed.
    self = shelf{ {}, {} }
    self._spine_lift_headroom = 170
    local stack = { book = { filepath = "/f.epub" }, dimen = geom(40, 985, 289, 561) }
    function stack._setLifted() return true end
    function stack._liftRect() return geom(40, 1094, 289, 452) end
    self._inner_vgroup[3]._slots_by_fp["/f.epub"] = stack
    dirty = {}
    fn(self, nil, "/f.epub")
    r = region()
    eq(r.y, 1094, "the empty strip above a cover was flashed")
    eq(r.h, 452)
    -- A stand-in with no lift rect of its own (a flat stack's): its dimen.
    stack._liftRect = nil
    dirty = {}
    fn(self, "/f.epub", nil)
    r = region()
    eq(r.y, 985); eq(r.h, 561)
end)

-- The face-out stack's _liftRect, lifted out of rowWidget with the sizes it
-- closes over: the empty head span above the cover (fo_stand less the cover,
-- its top block and the lift) stays out of the refresh.
t.test("a face-out's lift rect starts where the raised cover's head reaches", function()
    local ss = io.open("lib/bookshelf_spine_shelf.lua"):read("a")
    local b = ss:match("\n%s*function stack%._liftRect%(self%)\n(.-)\n%s*end\n%s*%-%- Mark the wrapper")
    assert(b, "the face-out stack's _liftRect moved")
    local function liftRect(sizes, dimen)
        local e = setmetatable({ Geom = { new = function(_g, o) return o end } }, { __index = _G })
        for k, v in pairs(sizes) do e[k] = v end
        local f = assert(load("return function(self)\n" .. b .. "\nend", "liftRect", "t", e))()
        return f({ dimen = dimen })
    end
    -- 561 tall: a 129 px head, an 8 px top block, a 420 px cover, a 4 px push.
    local sizes = { fo_stand = 557, cover_h = 420, depth = 8, raise = 20 }
    local r = liftRect(sizes, geom(40, 985, 289, 561))
    eq(r.y, 985 + 129 - 20, "not from the head of the cover raised")
    eq(r.y + r.h, 985 + 561, "the shadow below the cover is part of it")
    eq(r.x, 40); eq(r.w, 289)
    -- A cover as tall as the stand: no head span, the whole stack.
    sizes.cover_h = 549
    r = liftRect(sizes, geom(40, 985, 289, 561))
    eq(r.y, 985); eq(r.h, 561)
    eq(liftRect(sizes, nil), nil, "a stack not yet painted has no rect")
end)

t.test("a book that is not on the page flips nothing and repaints nothing", function()
    local self = shelf{ { "/a.epub" }, {} }
    dirty = {}
    fn(self, nil, "/zzz.epub")
    eq(#dirty, 0)
end)

t.test("a face-out on the page rebuilds the rows instead", function()
    local self = shelf{ { "/a.epub" }, {} }
    self._inner_vgroup[3]._slots_by_fp["/a.epub"].entry = nil   -- a face-out wrapper
    fn(self, nil, "/a.epub")
    eq(self._swapped, true)
end)

t.done()
