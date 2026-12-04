-- tests/_test_no_position.lua
-- Sources.noPosition(record): an online book (an OPDS entry, a source's
-- book not on the device) with no progress to show, so no progress bar or
-- percentage (the top panel's progress line, a list row's bar). One with a
-- known progress above 0 keeps its bar; a book on the device always does,
-- at 0% too.
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq
package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
local Sources = require("lib/bookshelf_sources")
assert(Sources.register("fakesrc", { api = 1, label = function() return "F" end,
    available = function() return true end, fetch = function() return {} end,
    remote_prefix = "fakesrc://" }))

t.test("an OPDS entry shows a bar only with progress to show", function()
    eq(Sources.noPosition({ is_remote = true, filepath = "OPDS://x" }), true)
    eq(Sources.noPosition({ is_remote = true, filepath = "OPDS://x", book_pct = 0 }), true)
    eq(Sources.noPosition({ is_remote = true, filepath = "OPDS://x", book_pct = 0.3 }), false)
end)

t.test("a source's book not on the device: hidden at 0 or unknown", function()
    eq(Sources.noPosition({ filepath = "fakesrc://chapter/1", book_pct = 0, status = "unread" }), true)
    eq(Sources.noPosition({ filepath = "fakesrc://chapter/1" }), true)
    eq(Sources.noPosition({ filepath = "fakesrc://volume/1", book_pct = 0, status = "reading" }), true)
end)

t.test("progress read on the site, or a book on the device: the bar stays", function()
    eq(Sources.noPosition({ filepath = "fakesrc://volume/1", book_pct = 0.4, status = "reading" }), false)
    eq(Sources.noPosition({ filepath = "fakesrc://volume/1", book_pct = 1, status = "finished" }), false)
    eq(Sources.noPosition({ filepath = "/books/Manga/Vol.01.cbz", downloaded = true, book_pct = 0 }), false)
    eq(Sources.noPosition({ filepath = "/books/novel.epub", book_pct = 0 }), false)
    eq(Sources.noPosition({ filepath = "/books/novel.epub" }), false)
    eq(Sources.noPosition(nil), false)
end)

-- Wired into the two places a bar is drawn for any book: the top panel's
-- progress line and a list row.
t.test("the top panel and list rows ask it", function()
    local hero = io.open("lib/bookshelf_hero_card.lua"):read("*a")
    assert(hero:find("noPosition", 1, true), "the top panel does not ask")
    local row = io.open("lib/bookshelf_list_row.lua"):read("*a")
    assert(row:find("noPosition", 1, true), "list rows do not ask")
end)

t.done()
