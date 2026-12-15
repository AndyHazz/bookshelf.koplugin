-- tests/_test_book_size.lua
-- A book's Size, from Arrange: one book larger or smaller than the shelf
-- makes it, per shelf (tab.spine_sizes = { [path] = pct }), 70% to 130% in
-- steps of 5. Height and thickness both scale; never taller than the row;
-- it wins over Book sizes. Driven through the real SpineShelf.plan over the
-- headless fixture the lean and binding suites use.
--
-- Usage (from plugin root): lua tests/_test_book_size.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
local SS = require("lib/bookshelf_spine_shelf")
local Shelf = F.configure(SS)

local function books(n)
    local out = {}
    for i = 1, n do out[i] = { filepath = "/b" .. i, title = "b" .. i, pages = 300 } end
    return out
end
local function plan(items, o)
    SS.dropPlanCache()
    local opts = { content_w = 4000, row_h = 300, n_rows = 2, gap = 0, group_gap = 12, face_out = "none" }
    for k, v in pairs(o or {}) do opts[k] = v end
    return Shelf.plan(items, opts)
end
local function entryOf(p, path)
    for _i, e in ipairs(p.entries) do
        if e.book and e.book.filepath == path then return e end
    end
    error("no entry for " .. path)
end

t.test("sizePct: unset is 100, a stored size is held to 70..130", function()
    eq(SS.sizePct(nil, { filepath = "/a" }), 100)
    eq(SS.sizePct({}, { filepath = "/a" }), 100)
    eq(SS.sizePct({ ["/a"] = 85 }, { filepath = "/a" }), 85)
    eq(SS.sizePct({ ["/a"] = 500 }, { filepath = "/a" }), 130)
    eq(SS.sizePct({ ["/a"] = 10 }, { filepath = "/a" }), 70)
    eq(SS.sizePct({ ["/a"] = "junk" }, { filepath = "/a" }), 100)
    eq(SS.sizePct({ ["k"] = 90 }, { filepath = "/a", pose_key = "k" }), 90, "keyed as poses are")
    eq(SS.bookScale({ ["/a"] = 100 }, { filepath = "/a" }), nil, "100% is the usual size")
end)

t.test("a smaller book is shorter and thinner, its neighbours unchanged", function()
    local base = plan(books(3))
    local p = plan(books(3), { book_sizes = { ["/b2"] = 80 } })
    local e0, e = entryOf(base, "/b2"), entryOf(p, "/b2")
    assert(e.h < e0.h, "not shorter: " .. e.h .. " vs " .. e0.h)
    assert(e.w < e0.w, "not thinner: " .. e.w .. " vs " .. e0.w)
    assert(math.abs(e.h - e0.h * 0.8) <= 2, "not 80% as tall: " .. e.h .. " vs " .. e0.h)
    eq(entryOf(p, "/b1").h, entryOf(base, "/b1").h)
    eq(entryOf(p, "/b3").w, entryOf(base, "/b3").w)
end)

t.test("a larger book is taller and thicker, never taller than the row", function()
    local base = plan(books(2))
    local p = plan(books(2), { book_sizes = { ["/b1"] = 110 } })
    local e0, e = entryOf(base, "/b1"), entryOf(p, "/b1")
    assert(e.h > e0.h and e.w > e0.w, "not larger")
    local big = plan(books(2), { book_sizes = { ["/b1"] = 130 } })
    assert(entryOf(big, "/b1").h <= 300, "taller than the row: " .. entryOf(big, "/b1").h)
end)

t.test("Size wins over Book sizes: a Same shelf's book can still be smaller", function()
    local same = plan(books(2), { same_size = true })
    local p = plan(books(2), { same_size = true, book_sizes = { ["/b1"] = 80 } })
    assert(entryOf(p, "/b1").h < entryOf(same, "/b1").h, "Same overrode the book's Size")
    eq(entryOf(p, "/b2").h, entryOf(same, "/b2").h)
end)

t.test("a face-out cover scales too, held to the row", function()
    local base = plan(books(2), { face_out = "all" })
    local p = plan(books(2), { face_out = "all", book_sizes = { ["/b1"] = 80 } })
    local e0, e = entryOf(base, "/b1"), entryOf(p, "/b1")
    assert(e.face_out and e0.face_out, "not face out")
    assert(e.face_h < e0.face_h and e.w < e0.w, "the cover did not shrink")
    local big = plan(books(2), { face_out = "all", book_sizes = { ["/b1"] = 130 } })
    assert(entryOf(big, "/b1").face_h <= 300, "cover taller than the row")
end)

t.test("a changed Size is planned again, not handed back from the cache", function()
    local p1 = Shelf.plan(books(2), { content_w = 4000, row_h = 300, n_rows = 2, gap = 0,
        group_gap = 12, face_out = "none", book_sizes = { ["/b1"] = 80 } })
    local h1 = entryOf(p1, "/b1").h
    local p2 = Shelf.plan(books(2), { content_w = 4000, row_h = 300, n_rows = 2, gap = 0,
        group_gap = 12, face_out = "none", book_sizes = { ["/b1"] = 120 } })
    assert(entryOf(p2, "/b1").h > h1, "the plan cache kept the old size")
end)

t.test("the shelf passes its sizes to the plan, and Arrange offers Size", function()
    local wd = io.open("lib/bookshelf_widget.lua"):read("*a")
    assert(wd:find("book_sizes%s*=%s*self:_spineBookSizes%(%)"), "_spinePlanBase does not carry book_sizes")
    local cu = io.open("lib/bookshelf_widget_curated.lua"):read("*a")
    assert(cu:find('type = "stepper",%s*seg = '), "no Size stepper (beside the pose control) in Arrange")
    assert(cu:find('on_dec = size%(%-1%), on_inc = size%(1%)'), "the stepper does not step the Size")
end)

t.done()
