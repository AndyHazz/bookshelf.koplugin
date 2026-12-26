-- tests/_test_nested_series.lua
-- Issue 638: nested series. With Nested series on, series named the way
-- Calibre names a series inside a series ("Realm of the Elderlings.Farseer")
-- are gathered under the part before the dot when two or more share it: the
-- Series shelf shows the parent, and opening it shows a box per series
-- inside, each named by its own part.
--
-- Usage (from plugin root): lua tests/_test_nested_series.lua

package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local repo_src = io.open("lib/bookshelf_book_repository.lua"):read("a")
local function grab(pat, label)
    local body = repo_src:match(pat)
    assert(body, label .. " is missing")
    return body
end
local Repo = {}
assert(load("local Repo = ...\n"
    .. grab("(function Repo%.nestedSeriesSplit%(name, colons%).-\nend\n)", "nestedSeriesSplit")
    .. grab("(function Repo%._nestSeriesShapes%(shapes, colons%).-\nend\n)", "_nestSeriesShapes"),
    "=nest", "t", setmetatable({}, { __index = _G })))(Repo)

t.test("a dotted name splits at its first dot; prose and numbers do not", function()
    local p, c = Repo.nestedSeriesSplit("Realm of the Elderlings.Farseer")
    eq(p, "Realm of the Elderlings"); eq(c, "Farseer")
    p, c = Repo.nestedSeriesSplit("Cosmere.Stormlight.Archive")
    eq(p, "Cosmere"); eq(c, "Stormlight.Archive")
    eq(Repo.nestedSeriesSplit("Mr. Monk"), nil)
    eq(Repo.nestedSeriesSplit("Book 1.5"), nil)
    eq(Repo.nestedSeriesSplit("Discworld"), nil)
    eq(Repo.nestedSeriesSplit("Ends with a dot."), nil)
    eq(Repo.nestedSeriesSplit("J.R.R. Tolkien"), nil)
end)

t.test("with colons on, a name splits at its first dot or colon", function()
    local function split(name) return Repo.nestedSeriesSplit(name, true) end
    local p, c = split("Discworld: Unseen University")
    eq(p, "Discworld"); eq(c, "Unseen University")
    p, c = split("Discworld : Witches")                    -- French spacing
    eq(p, "Discworld"); eq(c, "Witches")
    p, c = split("Star Wars.Legends: X-Wing")              -- whichever comes first
    eq(p, "Star Wars"); eq(c, "Legends: X-Wing")
    p, c = split("Star Wars: Dr.Aphra")
    eq(p, "Star Wars"); eq(c, "Dr.Aphra")
    p, c = split("Mr. Monk: Early Cases")
    eq(p, "Mr. Monk"); eq(c, "Early Cases")
    p, c = split("Realm of the Elderlings.Farseer")
    eq(p, "Realm of the Elderlings"); eq(c, "Farseer")
    eq(split("Re:Zero"), nil)
    eq(split("Ends with a colon:"), nil)
    eq(split(": Starts with one"), nil)
    eq(split("Discworld"), nil)
    -- Off: a colon is part of the name.
    eq(Repo.nestedSeriesSplit("Discworld: Witches"), nil)
end)

local function shape(name, fps, latest)
    local meta = {}
    for i, fp in ipairs(fps) do meta[i] = { filepath = fp, series_name = name } end
    return { series_name = name, filepaths = fps, books_meta = meta, latest = latest or 0, latest_added = 0 }
end

t.test("two series sharing a parent make the parent, a series at a time", function()
    local shapes = {
        shape("Realm of the Elderlings.Liveship Traders", { "/l1", "/l2" }, 5),
        shape("Realm of the Elderlings.Farseer", { "/f1", "/f2", "/f3" }, 9),
        shape("Discworld", { "/d1" }),
        shape("Mr. Monk", { "/m1" }),
        shape("Lonely.Only", { "/o1" }),
    }
    Repo._nestSeriesShapes(shapes)
    eq(#shapes, 6)
    local parent = shapes[6]
    eq(parent.series_name, "Realm of the Elderlings")
    eq(table.concat(parent.filepaths, ","), "/f1,/f2,/f3,/l1,/l2")   -- Farseer first, by name
    eq(#parent.books_meta, 5)
    eq(parent.books_meta[4].series_name, "Realm of the Elderlings.Liveship Traders")
    eq(table.concat(parent.sub_series, "|"),
        "Realm of the Elderlings.Farseer|Realm of the Elderlings.Liveship Traders")
    eq(parent.latest, 9)
    eq(shapes[1].nested_in, "realm of the elderlings")
    eq(shapes[2].nested_in, "realm of the elderlings")
    eq(shapes[3].nested_in, nil)
    eq(shapes[4].nested_in, nil)
    eq(shapes[5].nested_in, nil)                 -- one series under "Lonely": no parent
end)

t.test("a series of the parent's own name goes in first; a shared book once", function()
    local shapes = {
        shape("Cosmere", { "/c0" }),
        shape("Cosmere.Mistborn", { "/m1", "/x" }),
        shape("cosmere.Stormlight", { "/s1", "/x" }),
    }
    Repo._nestSeriesShapes(shapes)
    local parent = shapes[4]
    eq(parent.series_name, "Cosmere")
    eq(table.concat(parent.filepaths, ","), "/c0,/m1,/x,/s1")
    eq(shapes[1].nested_in, "cosmere")
end)

t.test("colon names nest only when asked, and sit with dotted ones", function()
    local function names()
        return {
            shape("Discworld: Witches", { "/w1" }), shape("Discworld.City Watch", { "/g1" }),
            shape("Discworld: Unseen University", { "/u1" }), shape("Black vs. White: Hieda", { "/b1" }),
        }
    end
    local dots = names()
    Repo._nestSeriesShapes(dots)
    eq(#dots, 4, "colons split with the dot setting")
    local both = names()
    Repo._nestSeriesShapes(both, true)
    eq(#both, 5)
    eq(both[5].series_name, "Discworld")
    eq(table.concat(both[5].filepaths, ","), "/g1,/u1,/w1")
    eq(both[4].nested_in, nil)
end)

t.test("one series spelt both ways is no parent, but both go inside one", function()
    local two = { shape("Discworld: Witches", { "/w1" }), shape("Discworld.Witches", { "/w2" }) }
    Repo._nestSeriesShapes(two, true)
    eq(#two, 2)
    local three = { shape("Discworld: Witches", { "/w1" }), shape("Discworld.Witches", { "/w2" }),
                    shape("Discworld: Death", { "/d1" }) }
    Repo._nestSeriesShapes(three, true)
    eq(#three, 4)
    eq(#three[4].filepaths, 3)
    eq(three[1].nested_in and three[2].nested_in, "discworld", "one spelling was left outside")
end)

-- ── boxes inside a parent ─────────────────────────────────────────────────
package.loaded["lib/bookshelf_sort_engine"] = package.loaded["lib/bookshelf_sort_engine"]
local ok_sb, SeriesBoxes = pcall(require, "lib/bookshelf_series_boxes")
t.test("a box inside a parent shows its own part; its series_name stays whole", function()
    assert(ok_sb, tostring(SeriesBoxes))
    local items = {
        { _series_box = true, series_name = "Realm of the Elderlings.Farseer", label = "x" },
        { _series_box = true, series_name = "Discworld", label = "Discworld" },
        { filepath = "/loose", series_name = "Realm of the Elderlings.Farseer" },
    }
    SeriesBoxes.nestedNames(items, "Realm of the Elderlings")
    eq(items[1].label, "Farseer"); eq(items[1].name, "Farseer")
    eq(items[1].series_name, "Realm of the Elderlings.Farseer")
    eq(SeriesBoxes.shownName(items[1]), "Farseer")
    eq(items[2].label, "Discworld")
    local colons = { { _series_box = true, series_name = "Discworld: Witches" },
                     { _series_box = true, series_name = "Discworld : Death" },
                     { _series_box = true, series_name = "Discworld.City Watch" },
                     { _series_box = true, series_name = "Discworld Companion" } }
    SeriesBoxes.nestedNames(colons, "Discworld")
    eq(SeriesBoxes.shownName(colons[1]), "Witches")
    eq(SeriesBoxes.shownName(colons[2]), "Death")
    eq(SeriesBoxes.shownName(colons[3]), "City Watch")
    eq(SeriesBoxes.shownName(colons[4]), "Discworld Companion")
    eq(SeriesBoxes.shownName(items[2]), "Discworld")
    eq(items[3].label, nil)
end)

-- ── the wiring ────────────────────────────────────────────────────────────
t.test("off by default; the shelf leaves the series inside a parent out", function()
    -- nil off, true a dot (what the 7.0.0 switch stored), "colon" both.
    assert(repo_src:find('local nested = BookshelfSettings.read("nested_series")', 1, true))
    assert(repo_src:find('if nested then Repo._nestSeriesShapes(shapes, nested == "colon") end', 1, true))
    assert(repo_src:find("if not s.nested_in and not (degrade and s.filepaths and #s.filepaths == 1)", 1, true))
    assert(repo_src:find("if s.filepaths and #s.filepaths == 1 and not s.nested_in then", 1, true),
        "a one-book series inside a parent came back as a single")
    assert(repo_src:find("if not light_only and not shape.sub_series", 1, true),
        "a parent's books were re-sorted across its series")
    local _n2, carried = repo_src:gsub("sub_series   = shape.sub_series,", "")
    eq(carried, 2)   -- both hydrations: the Series shelf's and findGroup's
end)

t.test("opening a parent boxes its series in every view mode, with short names", function()
    local w = io.open("lib/bookshelf_widget.lua"):read("a")
    local spine = w:match("function BookshelfWidget:_seriesBoxesEnabled%(%).-\nend\n")
    assert(spine:find("tip.payload.sub_series", 1, true), "spines: no boxes in a parent")
    local cover = w:match("function BookshelfWidget:_coverSeriesBoxes%(%).-\nend\n")
    assert(cover:find("tip.payload.sub_series", 1, true), "covers/list: no boxes in a parent")
    assert(cover:find("tip.payload.sub_series", 1, true) < cover:find("if not (tab and tab.series_boxes)", 1, true),
        "a parent's boxes must not wait on the shelf's Series boxes")
    local _n, uses = w:gsub("SeriesBoxes%.nestedNames%(", "")
    eq(uses, 2)
    assert(w:find("if group.sub_series then return end", 1, true), "the drill re-sorts a parent")
    assert(w:find("out[#out].series_box_name = e.payload.series_name", 1, true))
    assert(w:find("label   = series.shown_name or series.series_name,", 1, true), "the breadcrumb shows the whole name")
    assert(w:find("Repo.findGroup(e.kind, e.series_box_name or e.label, true)", 1, true),
        "a box with a short name is not found again on restore")
    local s = io.open("lib/bookshelf_settings.lua"):read("a")
    local row = s:match('label%s*=%s*_%("Nested series"%).-on_change.-\n        },')
    assert(row, "no Nested series row")
    assert(row:find("value = true", 1, true) and row:find('value = "colon"', 1, true), "its choices")
    assert(row:find("invalidateSeriesCache", 1, true), "the parents are cached with the series")
end)

t.done()
