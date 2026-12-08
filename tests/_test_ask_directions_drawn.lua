-- tests/_test_ask_directions_drawn.lua
-- The page's books are asked whether they read right to left (manga) so an
-- opening effect knows which edge to swing from. A spine shelf asks for each
-- book as plan() lays it out; asked again in _askDirections, the spine
-- page's view (the most books it could ever hold) reached every book left in
-- the list: about a hundred asks a turn on the rig with a PW5's settings,
-- for books not drawn. Covers and lists still ask for their page.
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local src = dofile("tests/_widget_source.lua")

local body = src:match("\nfunction BookshelfWidget:_askDirections%(items, view%)\n(.-)\nend\n")
assert(body, "_askDirections moved or was renamed")

local asked = {}
local Manga = {
    enabled = function() return true end,
    rtl = function(b) asked[#asked + 1] = b.filepath; return false end,
}
local env = setmetatable({
    require = function(name)
        assert(name == "lib/bookshelf_manga", name)
        return Manga
    end,
}, { __index = _G })
local ask = assert(load("local self, items, view = ...\n" .. body, "_askDirections", "t", env))

local function books(n)
    local out = {}
    for i = 1, n do out[i] = { filepath = "/b" .. i } end
    return out
end
local function shelf(spines) return { _isSpineMode = function() return spines end } end

t.test("a spine shelf leaves the asking to its layout", function()
    asked = {}
    ask(shelf(true), books(110), 120)
    eq(#asked, 0, "asked for books a spine page may never draw")
end)

t.test("a covers shelf asks for its page, and only its page", function()
    asked = {}
    local items = books(20)
    items[3] = { filepath = "/folder", is_folder = true }
    ask(shelf(false), items, 8)
    eq(#asked, 7)
    eq(asked[1], "/b1"); eq(asked[7], "/b8")
end)

t.test("manga detection off: nothing is asked", function()
    asked = {}
    Manga.enabled = function() return false end
    ask(shelf(false), books(5), 5)
    eq(#asked, 0)
    Manga.enabled = function() return true end
end)

t.done()
