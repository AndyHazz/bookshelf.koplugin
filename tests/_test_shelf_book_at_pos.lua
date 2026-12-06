-- tests/_test_shelf_book_at_pos.lua
-- Arrange takes a tap on the shelf by where it falls (_shelfBookAtPos). A
-- book lying in a pile is found by its stand-in in the row's registry, whose
-- dimen is the pile's REACH: room for a book to swing out to either side,
-- for the selection repaint. Hit-tested by that, a tap on the spine standing
-- beside a flat book picked the flat book (maintainer's tutorial: picking
-- the next book to lay flat closed Arrange instead). A stand-in is hit by
-- the book as drawn (hitRect); one without (a face-out's stack) by dimen.
-- Usage (from plugin root): lua tests/_test_shelf_book_at_pos.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local src = io.open("lib/bookshelf_widget.lua"):read("a")
local body = src:match("\nfunction BookshelfWidget:_shelfBookAtPos%(pos%)\n(.-)\nend\n")
assert(body, "could not locate _shelfBookAtPos")
local fn = assert(load("return function(self, pos)\n" .. body .. "\nend", "atpos", "t",
    setmetatable({}, { __index = _G })))()

local function geom(x, y, w, h)
    local g = { x = x, y = y, w = w, h = h }
    function g.intersectWith(a, b)
        return b.x < a.x + a.w and a.x < b.x + b.w and b.y < a.y + a.h and a.y < b.y + b.h
    end
    return g
end
local function at(x, y) return geom(x, y, 1, 1) end

-- One row: a flat book lying 100..300, its reach out to 380 (a book could
-- swing that far); a spine standing 310..340, inside that reach.
local function shelf(flat_has_hit)
    local flat = { book = { filepath = "/flat" }, dimen = geom(60, 500, 320, 140) }
    if flat_has_hit then flat.hitRect = function() return geom(100, 580, 200, 40) end end
    local spine = { book = { filepath = "/spine" }, dimen = geom(310, 400, 30, 220), entry = {} }
    local row = { spine }
    row._slots_by_fp = { ["/flat"] = flat, ["/spine"] = spine }
    return { _shelf_dims = { n_shelves = 1, shelf_top_idx = 1 }, _inner_vgroup = { row } }
end

t.test("a tap on the spine beside a flat book picks the spine, not the flat book", function()
    local self = shelf(true)
    eq(fn(self, at(320, 500)), "/spine", "the flat book's reach took the spine's tap")
    eq(fn(self, at(200, 600)), "/flat", "the flat book itself")
    eq(fn(self, at(360, 500)), nil, "empty shelf beside the spine is no book")
end)

t.test("a stand-in with no drawn rect yet (or a face-out's stack) goes by its dimen", function()
    local self = shelf(false)
    eq(fn(self, at(200, 600)), "/flat")
    -- hitRect that answers nil (not painted yet): its dimen, as before.
    self = shelf(true)
    self._inner_vgroup[1]._slots_by_fp["/flat"].hitRect = function() return nil end
    eq(fn(self, at(70, 520)), "/flat")
end)

t.done()
