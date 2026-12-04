-- tests/_test_popup_no_cover.lua
-- Issue 601: a book with no cover gets no placeholder card in the book
-- popup's header. The placeholder repeated the title and author printed
-- beside it, and on a narrow screen pushed the reading details onto a second
-- line. A patch's own placeholder (is_fallback false) still shows.
-- Usage (from plugin root): lua tests/_test_popup_no_cover.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t = H.runner()

local src = io.open("lib/bookshelf_widget_book_popup.lua"):read("*a")

t.test("the rich header drops a placeholder card, and does not fall back to a thumbnail", function()
    assert(src:find("if ok_card and card.is_fallback then\n                no_cover = true", 1, true),
        "a placeholder card is not kept")
    assert(src:find("if not thumb_widget and not no_cover then", 1, true),
        "the thumbnail fallback would draw the missing cover anyway")
end)

t.test("the header lays out without a cover: the text takes the full width", function()
    assert(src:find("local text_w = thumb_widget and (header_w - thumb_real_w - gap_w) or header_w", 1, true))
    assert(src:find("else\n        body = text_stack\n    end", 1, true))
end)

t.test("the card marks its placeholder, a patch's own excepted", function()
    local sw = io.open("lib/bookshelf_spine_widget.lua"):read("*a")
    assert(sw:find("self.is_fallback = not self._custom_placeholder", 1, true))
end)

t.done()
