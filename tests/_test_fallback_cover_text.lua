-- tests/_test_fallback_cover_text.lua
-- What a coverless book's made cover prints. Title large and author below,
-- unless the record asks for its own text (cover_text: a MangaDex chapter's
-- "Ch. 153" over its name) and, with tint, the spine's colour round it.
-- Extracted by name from lib/bookshelf_spine_widget.lua; the rest of the
-- renderer needs KOReader's widgets.
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq
local src = io.open("lib/bookshelf_spine_widget.lua"):read("*a")
local function compile(code, env, name)
    if _G.setfenv then local f = assert(_G.loadstring(code, name)); _G.setfenv(f, env); return f end
    return assert(load(code, name, "t", env))
end
local body = src:match("\nfunction SpineWidget%.fallbackText%(book%)\n(.-)\nend\n")
assert(body, "SpineWidget.fallbackText is missing")
local fallbackText = compile("return function(book)\n" .. body .. "\nend", { type = type }, "fallbackText")()

t.test("a book prints its title and author", function()
    local title, sub, tint = fallbackText({ title = "Dune", author = "Frank Herbert" })
    eq(title, "Dune"); eq(sub, "Frank Herbert"); eq(tint, false)
    title, sub = fallbackText({})
    eq(title, "?"); eq(sub, "")
    title, sub = fallbackText(nil)
    eq(title, "?"); eq(sub, "")
end)

t.test("a record's own cover text wins, tinted when it asks", function()
    local title, sub, tint = fallbackText({ title = "Chapter 153: Fight", author = "Chugong",
        cover_text = { title = "Ch. 153", subtitle = "Fight", tint = true } })
    eq(title, "Ch. 153"); eq(sub, "Fight"); eq(tint, true)
    title, sub, tint = fallbackText({ title = "x", author = "y", cover_text = { title = "Omake" } })
    eq(title, "Omake"); eq(sub, ""); eq(tint, false)
end)

t.done()
