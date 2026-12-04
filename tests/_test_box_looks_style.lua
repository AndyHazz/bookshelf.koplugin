-- tests/_test_box_looks_style.lua
-- A series' own box style (lib/bookshelf_box_looks) over the shelf's Series
-- boxes style, on Spines shelves: series_boxes.styleFor resolves it, geometry
-- draws it, and every reader downstream goes by the entry's own style.
-- Run from the plugin root: lua tests/_test_box_looks_style.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
local SS = require("lib/bookshelf_spine_shelf")
local Shelf = F.configure(SS)
local Boxes = require("lib/bookshelf_series_boxes")
-- Lay flat boxes are off in the release (FLAT_BOXES); these test them
-- as they will be when they come back.
Boxes.FLAT_BOXES = true
local FlatStack = require("lib/bookshelf_flat_stack")

local function looks(t_)
    F.settings.series_box_looks = t_
end

local function saga(name, n)
    local ms = {}
    for i = 1, n or 4 do
        ms[i] = { filepath = "/" .. name .. i, title = name .. " " .. i,
                  series_name = name, series_index = i, page_count = 100 + 60 * i }
    end
    return Boxes.box(ms, name)
end
local function book(name) return { filepath = "/" .. name, title = name, pages = 300 } end

local function plan(items, extra)
    SS.dropPlanCache()
    local o = { content_w = 4000, row_h = 300, n_rows = 4,
                face_out = { chosen = true, spine = {}, flat = {} } }
    for k, v in pairs(extra or {}) do o[k] = v end
    return Shelf.plan(items, o)
end

local function boxEntries(p)
    local out = {}
    for _, e in ipairs(p.entries) do
        if e.series_box then out[e.book.series_name] = e end
    end
    return out
end

local function shapeOf(p)
    local out = {}
    for _, e in ipairs(p.entries) do
        out[#out + 1] = table.concat({ tostring(e.w), tostring(e.h),
            tostring(e.series_box and e.series_box.style),
            tostring(e.series_box and e.series_box.plain) }, ":")
    end
    for _, r in ipairs(p.rows) do out[#out + 1] = r.first .. "-" .. r.last end
    return table.concat(out, " ")
end

local function shelfItems()
    return { book("s1"), saga("A"), saga("B"), book("s2"), saga("C") }
end

t.test("while Lay flat is off, a flat box (the shelf's or its own) has a cover", function()
    Boxes.FLAT_BOXES = false
    local a = saga("A")
    looks(nil)
    eq(Boxes.styleFor(a, { series_box_style = "flat" }), "cover")
    looks({ A = { style = "flat" } })
    eq(Boxes.styleFor(a, { series_box_style = "spines" }), "cover")
    looks(nil)
    Boxes.FLAT_BOXES = true
end)

t.test("styleFor resolves the series' own style, else the shelf's", function()
    looks(nil)
    local a = saga("A")
    eq(Boxes.styleFor(a, {}), "cover")
    eq(Boxes.styleFor(a, { series_box_plain = true }), "plain")
    eq(Boxes.styleFor(a, { series_box_style = "spines" }), "spines")
    eq(Boxes.styleFor(a, { series_box_style = "flat" }), "flat")
    looks({ A = { style = "flat" } })
    eq(Boxes.styleFor(a, { series_box_style = "spines" }), "flat")
    looks({ A = { style = "cover" } })
    eq(Boxes.styleFor(a, { series_box_plain = true }), "cover")
    looks({ A = { bg = { grey = 3 } } })
    eq(Boxes.styleFor(a, { series_box_style = "spines" }), "spines", "colours alone keep the shelf's style")
    looks(nil)
end)

t.test("no override plans exactly as today", function()
    for _, extra in ipairs({ {}, { series_box_plain = true },
                             { series_box_style = "spines" }, { series_box_style = "flat" } }) do
        looks(nil)
        local base = shapeOf(plan(shelfItems(), extra))
        looks({})
        eq(shapeOf(plan(shelfItems(), extra)), base, "an empty store")
        looks({ Other = { style = "flat" } })
        eq(shapeOf(plan(shelfItems(), extra)), base, "another series' look")
        -- And each entry is the shelf's style, as geometry gave it before.
        looks(nil)
        local want = extra.series_box_style or "slipcase"
        for _, e in pairs(boxEntries(plan(shelfItems(), extra))) do
            eq(e.series_box.style, want)
            eq(e.series_box.plain, (want == "slipcase" and extra.series_box_plain) or nil)
        end
    end
    looks(nil)
end)

t.test("override wins over shelf", function()
    looks({ A = { style = "flat" } })
    local b = boxEntries(plan(shelfItems()))
    eq(b.A.series_box.style, "flat")
    eq(b.A.w, b.A.series_box.w); eq(b.A.h, b.A.series_box.h)
    eq(b.B.series_box.style, "slipcase")
    eq(b.B.series_box.plain, nil)
    looks(nil)
end)

t.test("plain override", function()
    looks({ A = { style = "plain" } })
    local b = boxEntries(plan(shelfItems(), { series_box_style = "spines" }))
    eq(b.A.series_box.style, "slipcase")
    eq(b.A.series_box.plain, true)
    eq(b.B.series_box.style, "spines")
    -- A cover box on a plain shelf keeps its picture.
    looks({ A = { style = "cover" } })
    b = boxEntries(plan(shelfItems(), { series_box_plain = true }))
    eq(b.A.series_box.style, "slipcase"); eq(b.A.series_box.plain, nil)
    eq(b.B.series_box.plain, true)
    looks(nil)
end)

t.test("mixed styles on one row", function()
    looks({ A = { style = "flat" }, B = { style = "spines" } })
    local items = { saga("A"), saga("B"), saga("C") }
    local p = plan(items)
    eq(#p.rows, 1)
    eq(p.rows[1].first, 1); eq(p.rows[1].last, 3)
    local b = boxEntries(p)
    eq(b.A.series_box.style, "flat")
    eq(b.B.series_box.style, "spines")
    eq(b.C.series_box.style, "slipcase")
    -- Each casts the shadow of its own shape.
    local fc = Boxes.shadowColumns(b.A.series_box, 0, 0)
    local want = FlatStack.shadowColumns(b.A.series_box.stack, 0, b.A.series_box.band_h)
    eq(#fc, #want)
    eq(#Boxes.shadowColumns(b.B.series_box, 0, 0), 1)
    eq(#Boxes.shadowColumns(b.C.series_box, 0, 0), 3)
    -- The row draws each with its own widget and builds every shadow.
    for _, n in ipairs({ "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
                         "ui/widget/overlapgroup", "ui/widget/verticalgroup",
                         "ui/widget/verticalspan" }) do
        package.loaded[n] = package.loaded[n] or F.Widget
    end
    local Repo = require("lib/bookshelf_book_repository")
    Repo.buildBookMeta = Repo.buildBookMeta or function() return {} end
    local had_sw = package.loaded["lib/bookshelf_spine_widget"]
    package.loaded["lib/bookshelf_spine_widget"] = F.Widget
    local Flat = require("lib/bookshelf_flat_stack_widget")
    local BoxW = require("lib/bookshelf_series_box_widget")
    local flat_new, box_new = Flat.new, BoxW.new
    local by = {}
    Flat.new = function(cls, o)
        if o and o.entry and o.entry.series_box then by[o.entry.book.series_name] = "flat" end
        return flat_new(cls, o)
    end
    BoxW.new = function(cls, o)
        if o and o.entry then by[o.entry.book.series_name] = o.entry.series_box.style end
        return box_new(cls, o)
    end
    local real_cols = Boxes.shadowColumns
    local shadowed = {}
    Boxes.shadowColumns = function(shape, x, inset)
        shadowed[#shadowed + 1] = shape.style
        return real_cols(shape, x, inset)
    end
    local ok, err = pcall(function()
        local row = SS.rowWidget{ plan = p, row = p.rows[1], width = 4000, height = 300,
                                  gap = 4, callbacks = {} }
        -- The recess is built on paint.
        for _, w in ipairs(row) do
            if type(w) == "table" and w.paintTo then pcall(w.paintTo, w, {}, 0, 0) end
        end
    end)
    Flat.new, BoxW.new, Boxes.shadowColumns = flat_new, box_new, real_cols
    package.loaded["lib/bookshelf_spine_widget"] = had_sw
    assert(ok, err)
    eq(by.A, "flat"); eq(by.B, "spines"); eq(by.C, "slipcase")
    table.sort(shadowed)
    eq(table.concat(shadowed, ","), "flat,slipcase,spines")
    looks(nil)
end)

t.test("own stack", function()
    looks({ A = { style = "flat" } })
    local items = { book("l1"), book("l2"), saga("A"), book("l3") }
    local p = plan(items, { face_out = { chosen = true, spine = {},
        flat = { ["/l1"] = true, ["/l2"] = true, ["/l3"] = true } } })
    eq(#p.entries, 3)
    eq(#p.entries[1].stack.books, 2)
    eq(p.entries[2].series_box.style, "flat")
    eq(p.entries[2].stack, nil, "the box never joins the loose pile")
    eq(#p.entries[2].series_box.stack.books, 4)
    eq(#p.entries[3].stack.books, 1)
    looks(nil)
end)

t.test("signature changes with the look", function()
    looks(nil)
    local a = saga("A")
    local plain = Boxes.signature(a)
    local parts = { a._series_box_key or "group" }
    for _, m in ipairs(a.books) do parts[#parts + 1] = m.filepath end
    eq(plain, table.concat(parts, "\0"), "nothing stored: the signature as before")
    looks({ A = { style = "flat" } })
    local flat = Boxes.signature(a)
    assert(flat ~= plain, "a style did not change the signature")
    looks({ A = { style = "spines" } })
    assert(Boxes.signature(a) ~= flat, "another style kept the signature")
    looks({ B = { style = "spines" } })
    eq(Boxes.signature(a), plain, "another series' look changed it")
    -- A group holding the box notices too.
    local group = Boxes.prepare({ { kind = "author", label = "X", books = a.books } })[1]
    looks(nil)
    local g0 = Boxes.signature(group)
    looks({ A = { style = "flat" } })
    assert(Boxes.signature(group) ~= g0, "the group's signature missed its box's look")
    looks(nil)
end)

t.done()
