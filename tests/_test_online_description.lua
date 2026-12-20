-- tests/_test_online_description.lua
-- Issue 623: find a description online. The book-detail popup's Description
-- tab gets Search online (Apple Books, Google Books, Open Library; on request only); the
-- results show as one "Online" source stepped with arrows, and only Use this
-- keeps one, as KOReader's own custom description.
--
-- Usage (from plugin root): lua tests/_test_online_description.lua

package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

-- ── the search ────────────────────────────────────────────────────────────
local replies, asked = {}, {}
package.loaded["lib/bookshelf_cover_fetch"] = {
    getJson = function(url)
        asked[#asked + 1] = url
        for pat, data in pairs(replies) do
            if url:find(pat, 1, true) then return data end
        end
    end,
}
package.loaded["lib/bookshelf_cover_sources"] = {
    queryOf = function(b) return (b.title or "") .. " " .. (b.author or "") end,
    isbnOf = function(b) return b.isbn end,
    enc = function(s) return (s:gsub(" ", "+")) end,
}
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ui/trapper"] = { info = function() return true end, clear = function() end }
local DS = dofile("lib/bookshelf_description_sources.lua")

local LONG = "A long and winding account of three friends on the Thames, with a dog."

t.test("Apple's then Google's, ISBN matches first, each blurb once", function()
    asked = {}
    replies = {
        ["itunes.apple.com/search?media=ebook&term=978"] = { results = {
            { description = "<p>" .. LONG .. "</p>", trackName = "Three Men", artistName = "Jerome" } } },
        ["itunes.apple.com/search?media=ebook&term=Three"] = { results = {
            { description = "Too short." },
            { description = "Another edition's blurb, which is long enough to keep here.", trackName = "Three Men (Illustrated)" } } },
        ["googleapis.com/books/v1/volumes?q=isbn:978"] = { items = {
            { volumeInfo = { description = LONG, title = "Three Men in a Boat", authors = { "Jerome K. Jerome" } } } } },
        ["googleapis.com/books/v1/volumes?q=Three"] = { items = {
            { volumeInfo = { description = "Google's own take on it, long enough to count as one." } } } },
    }
    local out = DS.searchOnline({ title = "Three Men", author = "Jerome", isbn = "978" })
    eq(#out, 3)
    eq(out[1].source_label, "Apple Books"); eq(out[1].title, "Three Men"); eq(out[1].author, "Jerome")
    eq(out[2].title, "Three Men (Illustrated)")
    -- Google's ISBN match is Apple's first blurb without the markup: dropped
    eq(out[3].source_label, "Google Books")
    assert(asked[1]:find("term=978", 1, true), "Apple's ISBN search goes first")
end)

-- Open Library (maintainer): Google's keyless quota is spent most days, so
-- a third source. Its search finds works; each work's record has the text.
t.test("Open Library third: its works' descriptions, ISBN match first, each once", function()
    asked = {}
    replies = {
        ["openlibrary.org/search.json?isbn=978"] = { docs = {
            { key = "/works/OL1W", title = "Three Men in a Boat", author_name = { "Jerome K. Jerome" } } } },
        ["openlibrary.org/search.json?q=Three"] = { docs = {
            { key = "/works/OL1W", title = "Three Men in a Boat" },
            { key = "/works/OL2W", title = "Three Men on the Bummel" },
            { key = "/authors/OL9A", title = "not a work" } } },
        ["openlibrary.org/works/OL1W.json"] = { description = "Three feckless young men take a rowing holiday on the Thames." },
        ["openlibrary.org/works/OL2W.json"] = { description = { type = "/type/text",
            value = "The same three [friends][1] cycle through the Black Forest, years later.\n\n  [1]: https://example.org/x" } },
    }
    local out = DS.searchOnline({ title = "Three Men", author = "Jerome", isbn = "978" })
    eq(#out, 2)
    eq(out[1].source_label, "Open Library"); eq(out[1].title, "Three Men in a Boat"); eq(out[1].author, "Jerome K. Jerome")
    eq(out[2].text, "The same three friends cycle through the Black Forest, years later.")
    local works = 0
    for _i, u in ipairs(asked) do if u:find("/works/", 1, true) then works = works + 1 end end
    eq(works, 2, "a work asked for twice, or an author taken for one")
end)

t.test("Open Library's Markdown: links to their words, references and rules gone", function()
    local P = DS._plainOpenLibrary
    eq(P("See [Heinlein][1] and [Willis](https://x.org/w).\n\n----------\n  [1]: https://openlibrary.org/a"),
        "See Heinlein and Willis.")
    eq(P("One.\r\n\r\n\r\nTwo."), "One.\n\nTwo.")
    eq(P({ value = "Plain." }), "Plain.")
    eq(P(nil), nil)
end)

t.test("a source switched off under Online tools is not asked", function()
    asked = {}
    replies = {}
    local real = package.loaded["lib/bookshelf_search_sources"]
    package.loaded["lib/bookshelf_search_sources"] = {
        isOn = function(kind, id) return not (kind == "description" and id == "google") end }
    DS.searchOnline({ title = "Three Men", author = "Jerome", isbn = "978" })
    package.loaded["lib/bookshelf_search_sources"] = real
    local apple, google, ol = false, false, false
    for _i, u in ipairs(asked) do
        if u:find("itunes.apple.com", 1, true) then apple = true end
        if u:find("googleapis.com", 1, true) then google = true end
        if u:find("openlibrary.org", 1, true) then ol = true end
    end
    eq(apple, true, "Apple still asked")
    eq(google, false, "Google is off")
    eq(ol, true, "Open Library still asked")
end)

t.test("nothing found: an empty list", function()
    replies = {}
    eq(#DS.searchOnline({ title = "Nobody" }), 0)
end)

-- ── the tab ───────────────────────────────────────────────────────────────
local src = io.open("lib/bookshelf_widget_book_popup.lua"):read("a")
local body = src:match("(function BookshelfWidget:_descriptionTab%(book, getModal%).-\nend\n)")
assert(body, "_descriptionTab is missing")

local saved, toasts, refreshed, hc_off, custom = {}, {}, 0, nil, nil
local env = setmetatable({
    _ = function(s) return s end,
    T = function(s, ...) local a = { ... }; return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end)) end,
    logger = { warn = function() end },
    UIManager = { show = function(_s, w) w.ok_callback() end },
    PopupKit = {
        headerButton = function(o) return { text = o.text, on_tap = o.on_tap, enabled = o.enabled } end,
        iconButton = function(o) return { icon = o.icon, on_tap = o.on_tap, enabled = o.enabled } end,
    },
    Repo = {
        setDescription = function(fp, text) saved[#saved + 1] = { fp, text } end,
        customDescription = function() return custom end,
    },
    require = function(name)
        if name == "lib/bookshelf_cover_fetch" then return { runWhenOnline = function(fn) fn() end } end
        if name == "ui/trapper" then return {} end
        if name == "lib/bookshelf_description_sources" then
            return { searchOnline = function() return {
                { text = "First blurb.", source_label = "Apple Books", title = "The Boat", author = "J" },
                { text = "Second blurb.", source_label = "Google Books" } } end }
        end
        if name == "lib/bookshelf_hardcover" then return { setUseDescription = function(_fp, v) hc_off = v end } end
        if name == "ui/widget/confirmbox" then return { new = function(_s, o) return o end } end
        return require(name)
    end,
}, { __index = _G })
local BookshelfWidget = { _descriptionHtml = function(raw) return raw and ("<p>" .. raw .. "</p>") end }
local same = src:match("(function BookshelfWidget%._sameTitle%(found, own%).-\nend\n)")
assert(same, "_sameTitle is missing")
assert(load("local BookshelfWidget = ...\n" .. same, "=same_title", "t", env))(BookshelfWidget)
assert(load("local BookshelfWidget = ...\n" .. body, "=desc_tab", "t", env))(BookshelfWidget)

local function newBw(book)
    return setmetatable({
        _descriptionArgs = function(_self, b)
            local own = b.file_description or (not b.hardcover_description and b.description)
            local hc = b.hardcover_description_text
            if own and hc then
                return { tabs = { { label = "Embedded", html = own }, { label = "Hardcover", html = hc } },
                         active_tab = b.hardcover_description and 2 or 1, on_tab_close = function() end }
            elseif own or hc then
                return { html_body = own or hc, subtitle = (hc and not own) and "(from Hardcover)" or nil }
            end
        end,
        _hardcoverToast = function(_s, txt) toasts[#toasts + 1] = txt end,
        _refreshHardcoverEnrichmentView = function() end,
    }, { __index = BookshelfWidget })
end
local function texts(btns)
    local out = {}
    for _i, b in ipairs(btns) do out[#out + 1] = b.text or b.icon end
    return table.concat(out, "|")
end
local modal = { font_size = 18, refreshSources = function() refreshed = refreshed + 1 end }

t.test("a book with no description: the tab is there, saying so, with Search online", function()
    local tab, empty = newBw():_descriptionTab({ filepath = "/b.epub" }, function() return modal end)
    eq(empty, true)
    eq(#tab.sources, 1)
    assert(tab.sources[1].html:find("no description", 1, true))
    eq(texts(tab.header_buttons(modal, tab)), "Search online\xE2\x80\xA6")
end)

t.test("a search adds one Online source, stepped by arrows, the count in its label", function()
    refreshed = 0
    local book = { filepath = "/b.epub", description = "Own." }
    local tab = newBw():_descriptionTab(book, function() return modal end)
    eq(#tab.sources, 1)
    tab.header_buttons(modal, tab)[1].on_tap()
    eq(refreshed, 1)
    eq(#tab.sources, 2)
    eq(tab._active_source, 2)
    eq(tab.sources[2].label, "Online 1/2")
    assert(tab.sources[2].html:find("Apple Books: The Boat, J", 1, true), "where it came from")
    assert(tab.sources[2].html:find("First blurb.", 1, true))
    local btns = tab.header_buttons(modal, tab)
    eq(#btns, 3)
    eq(btns[1].enabled, false); eq(btns[2].enabled, true); eq(btns[3].text, "Use this")
    btns[2].on_tap()
    eq(tab.sources[2].label, "Online 2/2")
    assert(tab.sources[2].html:find("Second blurb.", 1, true))
    -- closing on it keeps nothing
    tab.on_source_close(2)
    eq(#saved, 0)
end)

-- The result's title and author over it only when it names another book
-- (maintainer: redundant for the book itself, the sign of a wrong match).
t.test("an online result naming this book shows no title line; one naming another does", function()
    local book = { filepath = "/b.epub", title = "The Boat", description = "Own." }
    local tab = newBw():_descriptionTab(book, function() return modal end)
    tab.header_buttons(modal, tab)[1].on_tap()
    eq(tab.sources[2].html, "<p>First blurb.</p>", "a title line over this book's own result")
    book = { filepath = "/c.epub", title = "The Traveler", description = "Own." }
    tab = newBw():_descriptionTab(book, function() return modal end)
    tab.header_buttons(modal, tab)[1].on_tap()
    assert(tab.sources[2].html:find("Apple Books: The Boat, J", 1, true), "another book's result not named")
end)

t.test("_sameTitle: case, punctuation and a subtitle aside", function()
    eq(BookshelfWidget._sameTitle("The Traveler: A Novel", "The Traveler"), true)
    eq(BookshelfWidget._sameTitle("the traveler", "The Traveler!"), true)
    eq(BookshelfWidget._sameTitle("Beatitudes - Front Lord's Prayer", "The Traveler"), false)
    eq(BookshelfWidget._sameTitle(nil, "The Traveler"), false)
    eq(BookshelfWidget._sameTitle("Dune", nil), false)
end)

t.test("Use this writes it as the book's description; Hardcover's stands down", function()
    saved, toasts, hc_off = {}, {}, nil
    local book = { filepath = "/b.epub", description = "Hardcover's.", hardcover_description = true,
                   hardcover_description_text = "Hardcover's." }
    local tab = newBw():_descriptionTab(book, function() return modal end)
    tab.header_buttons(modal, tab)[1].on_tap()
    local btns = tab.header_buttons(modal, tab)
    btns[#btns].on_tap()
    eq(saved[1][1], "/b.epub"); eq(saved[1][2], "First blurb.")
    eq(hc_off, false)
    eq(book.description, "First blurb.")
    eq(#tab.sources, 2)                     -- own (the new one) and Hardcover's
    eq(tab.sources[tab._active_source].kind, "file")
    eq(toasts[1], "Description saved")
end)

t.test("a description set in Book information is replaced only on confirming", function()
    saved = {}
    custom = "Mine."
    local shown
    env.UIManager = { show = function(_s, w) shown = w end }
    local tab = newBw():_descriptionTab({ filepath = "/b.epub", description = "Mine." }, function() return modal end)
    tab.header_buttons(modal, tab)[1].on_tap()
    local btns = tab.header_buttons(modal, tab)
    btns[#btns].on_tap()
    eq(#saved, 0)
    assert(shown and shown.ok_callback, "no confirmation asked")
    shown.ok_callback()
    eq(#saved, 1)
    custom = nil
end)

t.test("a long list of authors shows its first few names", function()
    eq(DS._authorLine({ "Bram Stoker" }), "Bram Stoker")
    eq(DS._authorLine({ "A", "B", "C" }), "A, B, C")
    eq(DS._authorLine({ "A", "B", "C", "D", "E" }), "A, B, C\xE2\x80\xA6")
    eq(DS._authorLine({}), nil)
    eq(DS._authorLine(nil), nil)
end)

-- ── the wiring ────────────────────────────────────────────────────────────
t.test("the description goes to KOReader's custom metadata; the modal takes tab buttons", function()
    local repo = io.open("lib/bookshelf_book_repository.lua"):read("a")
    assert(repo:find('Repo._setCustomProp(filepath, "description", text, "online-description")', 1, true))
    assert(repo:find('Repo._setCustomProp(filepath, "keywords", keywords, "embedded-genres")', 1, true),
        "genres no longer go through the shared write")
    local rm = io.open("lib/bookshelf_reviews_modal.lua"):read("a")
    assert(rm:find("tab.sources and (#tab.sources > 1 or tab.header_buttons)", 1, true))
    assert(rm:find("function ReviewsModal:refreshSources()", 1, true))
    assert(src:find("dtab, desc_empty = self:_descriptionTab(book, function() return modal end)", 1, true))
    assert(src:find("elseif desc_idx and not desc_empty then", 1, true),
        "a book with no description must not open on its empty tab")
end)

t.done()
