-- tests/_test_hardcover_identifiers.lua
-- The ISBN and Hardcover ids a book carries in its own OPF, as Auto link and
-- the online cover search read them. An EPUB's usual ISBN is a URN with no
-- scheme attribute (urn:isbn:978...), and that one was dropped, so the book
-- counted as having no id at all.
package.path = "./?.lua;./?/init.lua;" .. package.path

package.loaded["lib/bookshelf_settings_store"] = {
    read = function(_k, default) return default end,
    save = function() end, delete = function() end, flush = function() end,
    isTrue = function() return false end, nilOrTrue = function() return true end,
}
package.loaded["datastorage"] = { getSettingsDir = function() return "/tmp/bookshelf-hardcover-test" end }
package.loaded["logger"] = {
    dbg = function() end, info = function() end, warn = function() end, err = function() end,
}
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }
package.loaded["luasettings"] = { open = function() error("no settings file here") end }
package.loaded["docsettings"] = {}

local asked
package.loaded["lib/bookshelf_hardcover_key"] = {
    available = function() return true end, hasOwn = function() return true end,
    get = function() return "KEY", "own" end,
}
package.loaded["lib/bookshelf_hardcover_client"] = {
    me = function() return { id = 42 } end,
    query = function() end,
    findBookByIdentifiers = function(_s, parsed) asked = parsed; return nil end,
}

local helpers = dofile("tests/_helpers.lua")
helpers.install_hardcover_cache_fake()
local t, eq = helpers.runner(), helpers.eq
local Hardcover = dofile("lib/bookshelf_hardcover.lua")

-- The book's zip, as the two unzip calls answer for it.
local opf
local real_popen = io.popen
io.popen = function(cmd)
    local out = cmd:find("unzip -lqq", 1, true)
        and "      900  2026-12-25 10:00   OEBPS/content.opf\n" or opf
    return { lines = function() return out:gmatch("([^\n]+)") end, close = function() end }
end

local function book(identifiers)
    opf = "<package>\n<metadata>\n" .. identifiers .. "\n</metadata>\n</package>\n"
    return { filepath = "/books/a.epub" }
end

t.test("an ISBN written as a URN is read", function()
    eq(Hardcover.getEmbeddedIsbn(book(
        '<dc:identifier>urn:isbn:9780441569595</dc:identifier>')), "9780441569595")
    eq(Hardcover.getEmbeddedIsbn(book(
        '<dc:identifier id="pub-id">URN:ISBN:978-0-441-56959-5</dc:identifier>')), "9780441569595")
    eq(Hardcover.getEmbeddedIsbn(book(
        '<dc:identifier>urn:isbn:080442957X</dc:identifier>')), "080442957X")
end)

t.test("a URN that also has a scheme gives the same ISBN", function()
    eq(Hardcover.getEmbeddedIsbn(book(
        '<dc:identifier opf:scheme="ISBN">urn:isbn:9780441569595</dc:identifier>')), "9780441569595")
end)

t.test("Auto link asks Hardcover for the URN's ISBN", function()
    asked = nil
    Hardcover.linkFromEmbeddedIdentifiers(book(
        '<dc:identifier>urn:isbn:9780441569595</dc:identifier>'))
    assert(asked, "Hardcover was not asked")
    eq(asked.isbn_13, "9780441569595")
end)

t.test("the forms read before still are", function()
    eq(Hardcover.getEmbeddedIdentifiers(book(
        '<dc:identifier opf:scheme="ISBN">9780441569595</dc:identifier>')), "isbn:9780441569595")
    eq(Hardcover.getEmbeddedIdentifiers(book(
        '<dc:identifier>isbn:9780441569595</dc:identifier>')), "isbn:9780441569595")
    eq(Hardcover.getEmbeddedIdentifiers(book(
        '<dc:identifier opf:scheme="HARDCOVER">neuromancer</dc:identifier>')), "hardcover:neuromancer")
end)

t.test("other URNs and bare values are still not ids", function()
    eq(Hardcover.getEmbeddedIdentifiers(book(
        '<dc:identifier id="uid">urn:uuid:97804415-6959-5000-8000-000000000000</dc:identifier>')), nil)
    eq(Hardcover.getEmbeddedIdentifiers(book(
        '<dc:identifier>urn:isbn:</dc:identifier>')), nil)
end)

io.popen = real_popen
t.done()
