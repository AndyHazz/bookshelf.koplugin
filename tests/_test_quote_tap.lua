-- tests/_test_quote_tap.lua
-- Issue 599: with %quote in the top panel's description area, a tap on the
-- quote opens the whole highlight, where it is, and a way to it. Any other
-- tap there opens the book's details, as before. Whether the area shows the
-- quote is read from what it shows, not from the template: a template with
-- [if:quote]%quote[/if][if:not quote]%description[/if] shows one or the
-- other, book by book.
-- Usage (from plugin root): lua tests/_test_quote_tap.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local hero = io.open("lib/bookshelf_hero_card.lua"):read("*a")
local popup = io.open("lib/bookshelf_widget_book_popup.lua"):read("*a")
local widget = io.open("lib/bookshelf_widget.lua"):read("*a")
local quotes = io.open("lib/bookshelf_quotes.lua"):read("*a")

-- quoteShown, loaded on its own (the hero card needs KOReader to load whole),
-- with the per-book quote stubbed.
local QUOTE = "Listen to them, the children of the night."
package.loaded["lib/bookshelf_quotes"] = {
    forBook = function(fp)
        if fp == "/b/dracula.epub" then return { text = QUOTE } end
        return nil
    end,
}
local HeroCard = {}
local body = assert(hero:match("\n(function HeroCard%.quoteShown%(template, text, book, blurb%)\n.-\nend)\n"),
    "quoteShown moved")
assert(load("local HeroCard = ...\n" .. body))(HeroCard)
local DRACULA = { filepath = "/b/dracula.epub" }
local NONE = { filepath = "/b/none.epub" }
local SHOWN = "12 | 3\n\xE2\x80\x9C" .. QUOTE .. "\xE2\x80\x9D\n- I, page 4"

t.test("the area shows the quote when the text holds this book's highlight", function()
    eq(HeroCard.quoteShown("%quote", "\xE2\x80\x9C" .. QUOTE .. "\xE2\x80\x9D", DRACULA), true)
    eq(HeroCard.quoteShown("[i]%quote[/i] (p. %quote_page)", SHOWN, DRACULA), true)
end)

t.test("the reporter's template: the quote when there is one, else the blurb", function()
    local tpl = "%highlights | %bookmarks\n[if:quote]%quote\n- %quote_chapter, page %quote_page[/if]\n"
        .. "[if:not quote]%description[/if]"
    -- A book with highlights shows its quote: the [if:not quote] blurb is not on screen.
    eq(HeroCard.quoteShown(tpl, SHOWN, DRACULA, "A Transylvanian count travels to England."), true)
    -- A book with none shows its blurb.
    eq(HeroCard.quoteShown(tpl, "0 | 0\nA plain blurb.", NONE, "A plain blurb."), false)
end)

t.test("the blurb on screen keeps the tap on the book's details", function()
    local blurb = "A Transylvanian count travels to England."
    eq(HeroCard.quoteShown("%description\n\n%quote", blurb .. "\n\n\xE2\x80\x9C" .. QUOTE .. "\xE2\x80\x9D",
        DRACULA, blurb), false)
end)

t.test("no %quote token, or no highlight shown: not about the quote", function()
    eq(HeroCard.quoteShown("%quote_source", QUOTE, DRACULA), false, "the source alone is not the quote")
    eq(HeroCard.quoteShown("%description", "A blurb", DRACULA), false)
    eq(HeroCard.quoteShown("%quote", "", NONE), false)
    eq(HeroCard.quoteShown(nil, SHOWN, DRACULA), false)
end)

t.test("the tap is wired to what the area showed", function()
    assert(hero:find("local info = { quote = desc_quote, cut = cut }", 1, true))
    assert(hero:find("hero.on_description_tap(hero.book, info)", 1, true))
    assert(widget:find("if info and info.quote and self:_showFullQuote(b) then return end", 1, true))
end)

t.test("the quote keeps its whole text when the token shortens it", function()
    local _n, count = quotes:gsub("full = %(#pick%.text > MAX_CHARS%) and pick%.text or nil", "")
    eq(count, 2, "both the per-book and the daily quote")
end)

t.test("a quote that fits opens too: which highlight is picked must not decide the tap", function()
    assert(not popup:find("if not (cut or q.full) then return false end", 1, true))
    assert(popup:find("local text = q.full or q.text", 1, true), "the whole highlight, not the shortened one")
    assert(popup:find('require("lib/bookshelf_book_highlights").openAt(bw, book.filepath, q)', 1, true),
        "View in book goes to the highlight")
    assert(popup:find('type(q.page_display) == "number"', 1, true), "a printable page, never an xPointer")
end)

t.done()
