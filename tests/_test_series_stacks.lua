-- tests/_test_series_stacks.lua
-- Series boxes > Lay flat: a series stands as its books laid flat, piled in
-- loose stacks side by side (as many as the row's height needs), under the
-- run's name badge. Each book stays its own entry inside the stacks.
-- Run from the plugin root: lua tests/_test_series_stacks.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
local SS = require("lib/bookshelf_spine_shelf")
local Boxes = require("lib/bookshelf_series_boxes")
local Shelf = F.configure(SS)

local function book(name, series, n, pages)
    return { filepath = "/" .. name, title = name, pages = pages or 300,
             series_name = series, series_index = n, series_num = n and tostring(n) or nil }
end
local function series(name, n)
    local out = {}
    for i = 1, n do out[i] = book(name .. i, name, i) end
    return Boxes.box(out, name, out[1])
end
local function plan(items, extra)
    SS.dropPlanCache()
    local o = { content_w = 4000, row_h = 300, n_rows = 4, series_box_style = "flat",
                face_out = { flat = {} } }
    for k, v in pairs(extra or {}) do o[k] = v end
    return Shelf.plan(items, o)
end
local function stacks(entries)
    local out = {}
    for _, e in ipairs(entries) do if e.stack then out[#out + 1] = e end end
    return out
end

t.test("flatten: a laid-flat box is a run of its books, one item", function()
    local box = series("Saga", 3)
    local flat = SS._flattenItems({ book("lone"), box }, function(it) return it == box end)
    eq(#flat, 4)
    for i = 2, 4 do
        eq(flat[i].item, box); eq(flat[i].item_idx, 2); eq(flat[i].series_stack, true)
        eq(flat[i].run_idx, flat[2].run_idx)
        eq(flat[i].book.filepath, "/Saga" .. (i - 1))
    end
    eq(flat[1].series_stack, nil)
end)

t.test("flatten: without the predicate a box stays one entry", function()
    local box = series("Saga", 3)
    local flat = SS._flattenItems({ box })
    eq(#flat, 1); eq(flat[1].book, box)
end)

t.test("plan: a Lay flat series piles its books, every one its own entry", function()
    local p = plan({ book("a"), series("Saga", 3), book("b") })
    local st = stacks(p.entries)
    eq(#st, 1, "one stack for a short series")
    eq(#st[1].stack.books, 3)
    for _, e in ipairs(st[1].stack.books) do
        eq(e.flat, true); eq(e.face_out, false)
        eq(e.series_box, nil, "a member is a book, not a box")
    end
    eq(st[1].item._series_box, true, "the stack's item is the series")
end)

t.test("plan: a long series stands as several stacks side by side", function()
    local p = plan({ series("Discworld", 30) })
    local st = stacks(p.entries)
    assert(#st > 1, "expected several stacks, got " .. #st)
    local n = 0
    for _, s in ipairs(st) do n = n + #s.stack.books end
    eq(n, 30, "every book on the shelf")
    for _, s in ipairs(st) do eq(s.run_idx, st[1].run_idx, "one run") end
end)

t.test("plan: two series never share a stack", function()
    local p = plan({ series("A", 2), series("B", 2) })
    local st = stacks(p.entries)
    eq(#st, 2)
    eq(st[1].stack.books[1].book.series_name, "A")
    eq(st[2].stack.books[1].book.series_name, "B")
end)

t.test("plan: a Cover style shelf keeps its boxes", function()
    local p = plan({ series("Saga", 3) }, { series_box_style = "cover" })
    eq(#p.entries, 1)
    assert(p.entries[1].series_box, "a box entry")
end)

t.test("plan: a Lay flat box inside an author's run is drawn as a cover box", function()
    local group = { kind = "author", label = "Pratchett", books = { book("x") } }
    group._series_display_books = { book("x"), series("Saga", 3) }
    local p = plan({ group })
    local box
    for _, e in ipairs(p.entries) do if e.series_box then box = e end end
    assert(box, "the box stays a box inside a group")
    eq(box.series_box.style, "slipcase")
    eq(#stacks(p.entries), 0)
end)

t.test("face-out 'first in series' never stands a stacked book up", function()
    local p = plan({ series("Saga", 3) }, { face_out = { first = true, flat = {} } })
    eq(#stacks(p.entries), 1)
    eq(#stacks(p.entries)[1].stack.books, 3)
end)

-- ── The run's name badge ──────────────────────────────────────────────────
local function rowBadges(p)
    for _, n in ipairs({ "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
                         "ui/widget/overlapgroup", "ui/widget/verticalgroup",
                         "ui/widget/verticalspan" }) do
        package.loaded[n] = package.loaded[n] or F.Widget
    end
    local Repo = require("lib/bookshelf_book_repository")
    Repo.buildBookMeta = Repo.buildBookMeta or function() return {} end
    local row = SS.rowWidget{ plan = p, row = p.rows[1], width = 4000, height = 300,
                              gap = 4, callbacks = {} }
    return row._shelf_badges and row._shelf_badges.spans or {}
end

t.test("badge: a laid-flat series is named with its count", function()
    local p = plan({ book("a"), series("Saga", 3) })
    local spans = rowBadges(p)
    eq(#spans, 1)
    eq(spans[1].label, "Saga \xC2\xB7 3")
    eq(spans[1].item._series_box, true)
end)

t.test("badge: a tap on a series badge opens the series; a sub-shelf's still opens the shelf", function()
    local box = series("Saga", 3)
    local sub = { shelf_subshelf = "s9" }
    local list = { { spans = {
        { item = box, _rect = { x = 0, y = 0, w = 50, h = 20 } },
        { item = sub, _rect = { x = 100, y = 0, w = 50, h = 20 } } } } }
    local got = {}
    local o = SS.badgeOverlay(function() return list end, 400, 300,
        function(id) got.shelf = id end, function(id) got.shelf_hold = id end,
        function(it) got.series = it end, function(it) got.series_hold = it end)
    eq(o:onTap(nil, { pos = { x = 10, y = 5 } }), true)
    eq(got.series, box)
    eq(o:onTap(nil, { pos = { x = 110, y = 5 } }), true)
    eq(got.shelf, "s9")
    eq(o:onHold(nil, { pos = { x = 10, y = 5 } }), true)
    eq(got.series_hold, box)
    eq(o:onTap(nil, { pos = { x = 300, y = 5 } }), false, "off every badge")
end)

t.test("badge: a shortened series name keeps its count", function()
    local TW = require("lib/bookshelf_colour_text")
    local real_new = TW.new
    -- 10 px a byte, so the arithmetic below is plain.
    TW.new = function(_cls, o)
        return { getSize = function() return { w = #o.text * 10, h = 20 } end,
                 free = function() end }
    end
    local ok, err = pcall(function()
        eq(SS.fitNameAndSuffix("Saga", " \xC2\xB7 3", {}, 400), "Saga \xC2\xB7 3", "fits whole")
        local got = SS.fitNameAndSuffix("Allan Quatermain", " \xC2\xB7 4", {}, 140)
        assert(got:sub(-#" \xC2\xB7 4") == " \xC2\xB7 4", "count lost: " .. got)
        assert(got:find("\xE2\x80\xA6", 1, true), "no ellipsis: " .. got)
        assert(#got * 10 <= 140, "too wide: " .. got)
    end)
    TW.new = real_new
    assert(ok, err)
end)

t.done()
