-- tests/_test_spine_series_prefix.lua
-- A downloaded manga volume's title carries the manga's name ("The Eminence
-- in Shadow, Volume 1") so the top panel and KOReader say which manga it is.
-- On a spine standing where the series is already named (its box, its run
-- on a shelf grouped by series, a series drill-down), a title that starts
-- with the book's own series name and ", " shows only the rest. Elsewhere
-- the whole title.
-- Run from the plugin root: lua tests/_test_spine_series_prefix.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")

package.loaded["lib/bookshelf_book_facts_db"] = { get = function() return nil end,
    put = function() end, drop = function() end, flush = function() end,
    migrateFrom = function() return 0 end }
local SS = require("lib/bookshelf_spine_shelf")
local Shelf = F.configure(SS)

t.test("shownTitle drops the book's own series name, nothing else", function()
    eq(SS.shownTitle("The Eminence in Shadow, Volume 1", "The Eminence in Shadow"), "Volume 1")
    eq(SS.shownTitle("The Eminence in Shadow, Chapter 3: Name", "The Eminence in Shadow"), "Chapter 3: Name")
    eq(SS.shownTitle("Hello, World", "Other"), "Hello, World", "a comma alone is not a series name")
    eq(SS.shownTitle("Hello, World", nil), "Hello, World")
    eq(SS.shownTitle("Hello, World", ""), "Hello, World")
    eq(SS.shownTitle("Dune, ", "Dune"), "Dune, ", "nothing left after the name")
    eq(SS.shownTitle("Dune Messiah, Part 1", "Dune"), "Dune Messiah, Part 1", "the series must match whole")
end)

local function labels(items, extra)
    local opts = { content_w = 800, row_h = 300, n_rows = 2, face_out = "none" }
    for k, v in pairs(extra or {}) do opts[k] = v end
    local plan = Shelf.plan(items, opts)
    local by = {}
    for _i, e in ipairs(plan.entries) do by[e.book.filepath] = e.label end
    return by
end

-- Elsewhere (Home, Recently added, an author or genre shelf) nothing names
-- the series, and three manga would all read "Volume 1".
t.test("a mixed shelf keeps every title whole", function()
    local by = labels({
        { title = "The Eminence in Shadow, Volume 1", series_name = "The Eminence in Shadow",
          series_num = "1", filepath = "/m/v1.cbz", has_cover = false },
        { title = "Star Wars, Episode IV", series_name = "Star Wars", filepath = "/b/sw4.epub", has_cover = false },
        { title = "Hello, World", series_name = "Greetings", filepath = "/b/h.epub", has_cover = false },
    })
    eq(by["/m/v1.cbz"], "The Eminence in Shadow, Volume 1")
    eq(by["/b/sw4.epub"], "Star Wars, Episode IV")
    eq(by["/b/h.epub"], "Hello, World")
end)

t.test("an author's run keeps titles whole", function()
    local by = labels({ { kind = "author", label = "Someone", key = "a:someone", books = {
        { title = "Star Wars, Episode IV", series_name = "Star Wars", filepath = "/b/a4.epub", has_cover = false },
        { title = "Star Wars, Episode V", series_name = "Star Wars", filepath = "/b/a5.epub", has_cover = false },
    } } })
    eq(by["/b/a4.epub"], "Star Wars, Episode IV")
end)

t.test("a series drill-down or single-series shelf shows the rest", function()
    local by = labels({
        { title = "The Eminence in Shadow, Volume 1", series_name = "The Eminence in Shadow",
          series_num = "1", filepath = "/m/d1.cbz", has_cover = false },
        { title = "Hello, World", series_name = "Greetings", filepath = "/b/dh.epub", has_cover = false },
    }, { in_series = true })
    eq(by["/m/d1.cbz"], "Volume 1")
    eq(by["/b/dh.epub"], "Hello, World", "another title keeps its comma")
end)

t.test("a series' run on a shelf grouped by series shows the rest", function()
    local by = labels({ { series_name = "Star Wars", label = "Star Wars", key = "s:sw", books = {
        { title = "Star Wars, Episode IV", series_name = "Star Wars", series_num = "4",
          filepath = "/b/g4.epub", has_cover = false },
        { title = "Star Wars, Episode V", series_name = "Star Wars", series_num = "5",
          filepath = "/b/g5.epub", has_cover = false },
    } } })
    eq(by["/b/g4.epub"], "Episode IV")
    eq(by["/b/g5.epub"], "Episode V")
end)

t.test("a box's member spines drop the name too", function()
    local src = io.open("lib/bookshelf_series_box_widget.lua"):read("*a")
    local body = src:match("\nlocal function memberEntry%(.-\nend\n")
    assert(body, "memberEntry moved")
    assert(body:find("SpineShelf.shownTitle(", 1, true), "a box's member spines show the full title")
end)

t.test("the shelf says when the series is named around its spines", function()
    local w = dofile("tests/_widget_source.lua")
    local body = w:match("\nfunction BookshelfWidget:_spineInSeries%(%)\n(.-)\nend\n")
    assert(body, "_spineInSeries moved")
    local tabs = {}
    package.loaded["lib/bookshelf_tab_model"] = { getById = function(id) return tabs[id] end }
    local f = assert((loadstring or load)("local self = ...\n" .. body))
    local function ask(path, chip) return f({ _drilldown_path = path, chip = chip }) end
    tabs.one = { source = { kind = "single_series", id = "Dune" } }
    tabs.home = { source = { kind = "recent" } }
    eq(ask(nil, "home"), false, "Home")
    eq(ask(nil, "one"), true, "a single-series shelf")
    eq(ask({ { kind = "series", payload = {} } }, "home"), true, "a series drill-down")
    eq(ask({ { kind = "author", payload = {} } }, "one"), false, "an author drill on top")
    eq(ask({ { kind = "source_nav", payload = { series_box = true } } }, "home"), true, "a MangaDex title")
    eq(ask({ { kind = "source_nav", payload = {} } }, "home"), false, "a source's other folder")
    local base = w:match("\nfunction BookshelfWidget:_spinePlanBase%(content_w, shelf_h, all_items%)\n(.-)\nend\n")
    assert(base and base:find("in_series       = self:_spineInSeries() or nil,", 1, true),
        "the plan is not told")
end)

t.done()
