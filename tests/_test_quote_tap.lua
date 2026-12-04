-- tests/_test_quote_tap.lua
-- Issue 599: with %quote in the top panel's description area, a tap on a
-- quote the panel could not show whole (cut off by the room, or shortened by
-- the token itself) opens the whole highlight, where it is, and a way to it.
-- Any other tap there opens the book's details, as before.
-- Usage (from plugin root): lua tests/_test_quote_tap.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local hero = io.open("lib/bookshelf_hero_card.lua"):read("*a")
local popup = io.open("lib/bookshelf_widget_book_popup.lua"):read("*a")
local widget = io.open("lib/bookshelf_widget.lua"):read("*a")
local quotes = io.open("lib/bookshelf_quotes.lua"):read("*a")

local HeroCard = {}
local body = assert(hero:match("\n(function HeroCard%.quoteOnly%(template%)\n.-\nend)\n"), "quoteOnly moved")
local f = assert((loadstring or load)("local HeroCard = ...\n" .. body))
f(HeroCard)

t.test("a description area is about the quote only when it holds %quote and not the blurb", function()
    eq(HeroCard.quoteOnly("%quote"), true)
    eq(HeroCard.quoteOnly("%quote\n%quote_source"), true)
    eq(HeroCard.quoteOnly("[i]%quote[/i] (p. %quote_page)"), true)
    eq(HeroCard.quoteOnly("%quote_source"), false, "the source alone is not the quote")
    eq(HeroCard.quoteOnly("%description"), false)
    eq(HeroCard.quoteOnly("%description\n\n%quote"), false, "with the blurb, the tap is about the blurb")
    eq(HeroCard.quoteOnly(nil), false)
end)

t.test("the panel says when it showed less than the whole text", function()
    assert(hero:find("if pwid.line_with_ellipsis then cut = true end", 1, true), "a paragraph ending in an ellipsis")
    assert(hero:find("if shown < #paragraphs then cut = true end", 1, true), "a paragraph left out")
    assert(hero:find("hero.on_description_tap(hero.book, info)", 1, true))
end)

t.test("the quote keeps its whole text when the token shortens it", function()
    local _n, count = quotes:gsub("full = %(#pick%.text > MAX_CHARS%) and pick%.text or nil", "")
    eq(count, 2, "both the per-book and the daily quote")
end)

t.test("a tap opens the whole quote only when it was not shown whole", function()
    assert(widget:find("if info and info.quote and self:_showFullQuote(b, info.cut) then return end", 1, true))
    assert(popup:find("if not (cut or q.full) then return false end", 1, true),
        "a quote shown whole goes to the details, as before")
    assert(popup:find("local text = q.full or q.text", 1, true), "the whole highlight, not the shortened one")
    assert(popup:find('require("lib/bookshelf_book_highlights").openAt(bw, book.filepath, q)', 1, true),
        "View in book goes to the highlight")
    assert(popup:find('type(q.page_display) == "number"', 1, true), "a printable page, never an xPointer")
end)

t.done()
