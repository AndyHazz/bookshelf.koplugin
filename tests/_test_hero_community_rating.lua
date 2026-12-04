-- tests/_test_hero_community_rating.lua
-- Which community rating the top panel shows for a book: a remote source
-- book's own (community_rating), or, for a MangaDex download built from its
-- file, the rating its remote record carries, unless the reader rated the
-- book themselves. Extracted by name from lib/bookshelf_hero_card.lua.
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq
local src = io.open("lib/bookshelf_hero_card.lua"):read("*a")
local function compile(code, env, name)
    if _G.setfenv then local f = assert(_G.loadstring(code, name)); _G.setfenv(f, env); return f end
    return assert(load(code, name, "t", env))
end
local body = src:match("\nfunction HeroCard%.communityRating%(book, source_remote%)\n(.-)\nend\n")
assert(body, "HeroCard.communityRating is missing")
local loaded = {}
local fn = compile("return function(book, source_remote)\n" .. body .. "\nend",
    { type = type, tonumber = tonumber, package = { loaded = loaded } }, "communityRating")()

t.test("a remote book shows its own community rating", function()
    eq(fn({ community_rating = 4.2 }, true), 4.2)
    eq(fn({}, true), nil)
end)

t.test("a MangaDex download shows its record's rating unless the reader rated it", function()
    loaded["lib/bookshelf_mangadex_source"] = {
        downloadRating = function(p) return p == "/m/v1.cbz" and 4.3 or nil end }
    eq(fn({ filepath = "/m/v1.cbz" }, false), 4.3)
    eq(fn({ filepath = "/m/v1.cbz", rating = 2 }, false), nil, "the reader's own rating was hidden")
    eq(fn({ filepath = "/books/x.epub" }, false), nil)
    loaded["lib/bookshelf_mangadex_source"] = nil
    eq(fn({ filepath = "/m/v1.cbz" }, false), nil, "MangaDex loaded for a rating")
end)

t.done()
