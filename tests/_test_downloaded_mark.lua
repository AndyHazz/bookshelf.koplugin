-- tests/_test_downloaded_mark.lua
-- Which books wear the downloaded tick and which the cloud (not on the
-- device). A registered source's books (MangaDex) are marked the other way
-- round: a cloud on what is only on the server, no tick on downloads (the
-- tick did not say what it meant, maintainer). OPDS keeps its tick.
-- Run from the plugin root: lua tests/_test_downloaded_mark.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local t  = dofile("tests/_helpers.lua").runner()
local eq = dofile("tests/_helpers.lua").eq
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
local Sources = dofile("lib/bookshelf_sources.lua")
package.loaded["lib/bookshelf_sources"] = Sources
Sources._reset()
assert(Sources.register("mdx", { api = 1, label = function() return "M" end,
    available = function() return true end, fetch = function() return {} end,
    remote_prefix = "mdx://" }))
local Mark = dofile("lib/bookshelf_downloaded_mark.lua")

t.test("a source's book only on the server wears the cloud, not the tick", function()
    local remote = { filepath = "mdx://volume/x/1/book" }
    eq(Mark.cloud(remote), true)
    eq(Mark.wanted(remote), false)
end)

t.test("a source's download wears neither", function()
    local dl = { filepath = "mdx://volume/x/1/book", downloaded = true }
    eq(Mark.cloud(dl), false)
    eq(Mark.wanted(dl), false, "no tick on MangaDex downloads")
    -- A downloaded record carries its local path: its source_kind says whose
    -- it is (PW5: a downloaded volume kept the tick).
    local local_dl = { filepath = "/books/MangaDex/T/T Vol.02.cbz", downloaded = true, source_kind = "mdx" }
    eq(Mark.wanted(local_dl), false)
    eq(Mark.cloud(local_dl), false)
end)

t.test("titles, stand-ins, local books and OPDS records wear no cloud", function()
    eq(Mark.cloud({ filepath = "mdx://title/x", is_folder = true }), false)
    eq(Mark.cloud({ filepath = "mdx://title/x", books = {} }), false)
    eq(Mark.cloud({ filepath = "mdx://skeleton/1", md_skeleton = true }), false)
    eq(Mark.cloud({ filepath = "/books/a.epub" }), false)
    eq(Mark.cloud({ filepath = "OPDS://s/1" }), false)
end)

t.test("OPDS keeps its tick on a download", function()
    eq(Mark.wanted({ filepath = "OPDS://s/1", downloaded = true }), true)
    eq(Mark.wanted({ filepath = "OPDS://s/1", downloaded = true, downloaded_mark_off = true }), false)
end)

t.done()
