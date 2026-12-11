-- tests/_test_spine_lean_plan.lua
-- Untidy shelf > Leaning books, in the planner: SpineShelf.plan leans a
-- standing spine now and then (lib/bookshelf_lean decides which, and how far)
-- and gives it the room its top needs, so the row fill packs the shelf with
-- the lean in it. A lean whose support lands on another row is dropped after
-- the fill and its room given back; the row only gets shorter.
--
-- Driven through the real SpineShelf.plan over the headless fixture the
-- flat-stack and binding suites use. Wishes are forced where a test needs a
-- particular book to lean (Lean.resolve asks through the module table so a
-- test can); elsewhere the books' own paths decide.
--
-- Usage (from plugin root): lua tests/_test_spine_lean_plan.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
local SS = require("lib/bookshelf_spine_shelf")
local Lean = require("lib/bookshelf_lean")
local Shelf = F.configure(SS)

local function book(name, pages)
    return { filepath = "/" .. name, title = name, pages = pages or 300 }
end
local function books(n, prefix)
    local out = {}
    for i = 1, n do out[i] = book((prefix or "b") .. i) end
    return out
end
local function group(label, names)
    local g = { label = label, books = {} }
    for i, n in ipairs(names) do g.books[i] = book(n) end
    return g
end
local function plan(items, o)
    SS.dropPlanCache()
    local opts = { content_w = 4000, row_h = 300, n_rows = 4, gap = 0, group_gap = 12, face_out = "none" }
    for k, v in pairs(o or {}) do opts[k] = v end
    return Shelf.plan(items, opts)
end
-- withWishes(map, fn): the books named (by path) wish to lean as map says,
-- the rest stand.
-- No book at a run's end gets its own chance either (Lean.pickEnd):
-- withEnds says which do.
local function withWishes(wishes, fn)
    local real, real_end = Lean.pick, Lean.pickEnd
    Lean.pick = function(fp) return wishes[fp] end
    Lean.pickEnd = function() return nil end
    local ok, err = pcall(fn)
    Lean.pick, Lean.pickEnd = real, real_end
    if not ok then error(err, 0) end
end
local function leanAt(p, path)
    for i, e in ipairs(p.entries) do
        if e.book and e.book.filepath == path then return e.lean, i, e end
    end
    error("no entry for " .. path)
end
local function used(p, r)
    local row = p.rows[r]
    local w = 0
    for i = row.first, row.last do
        w = w + p.entries[i].w
        if i > row.first then w = w + (p.entries[i].gap_before or 0) end
    end
    return w
end
local function rowOf(p, i)
    for r, row in ipairs(p.rows) do if i >= row.first and i <= row.last then return r end end
end

-- ── The option ─────────────────────────────────────────────────────────────

t.test("a shelf leans only when its Untidy shelf is Spines or Both", function()
    eq(SS.leanFor(nil), false)
    eq(SS.leanFor({}), false)
    eq(SS.leanFor({ spine_untidy = "stacks" }), false, "untidy, but not by leaning")
    eq(SS.leanFor({ spine_untidy = "lean" }), true)
    eq(SS.leanFor({ spine_untidy = "both" }), true)
end)

-- Under a right-to-left UI the row is drawn mirrored, and SpineShelf.rowWidget
-- turns each lean to the side its support is drawn on
-- (tests/_test_spine_lean_rtl.lua). The plan is in shelf order either way: a
-- mirrored shelf leans when its Untidy shelf says so, the shelf's own
-- question (_spineLean) and the Shelf module's (leanFor) alike, and the same
-- books lean onto the same books with the same room, row for row.
t.test("a shelf leans under a right-to-left UI as it does left to right", function()
    local had = package.loaded["ui/bidi"]
    local mirrored = true
    package.loaded["ui/bidi"] = { mirroredUILayout = function() return mirrored end }
    local ok, err = pcall(function()
        local tab = { id = "s", spine_untidy = "lean" }
        eq(SS.leanFor(tab), true, "a mirrored shelf does not lean")
        local w = assert(io.open("lib/bookshelf_widget.lua")):read("*a")
        local body = assert(w:match("\nfunction BookshelfWidget:_spineLean%(%)\n(.-)\nend\n"), "no _spineLean")
        local f = F.compile("return function(self)\n" .. body .. "\nend", { require = function(name)
            if name == "lib/bookshelf_tab_model" then return { getById = function() return tab end } end
            return require(name)
        end })()
        eq(f({ chip = "s" }), true, "the shelf stands its mirrored row upright")
        eq(SS.leanFor({ id = "u" }), false, "a mirrored shelf leans with Leaning books off")
        local items = books(9)
        items[#items + 1] = group("G", { "g1", "g2" })
        withWishes({ ["/b2"] = 1.5, ["/b4"] = -1.5, ["/b6"] = 1.2, ["/b9"] = -1.8, ["/g1"] = -1.5 }, function()
            local p = plan(items, { lean = SS.leanFor(tab), content_w = 220 })
            mirrored = false
            local q = plan(items, { lean = SS.leanFor(tab), content_w = 220 })
            local n = 0
            eq(#p.entries, #q.entries)
            for i, e in ipairs(p.entries) do
                local a, b = e.lean, q.entries[i].lean
                eq(a == nil, b == nil, "entry " .. i .. " leans one way and not the other")
                if a then
                    n = n + 1
                    eq(a.deg, b.deg, "entry " .. i .. "'s angle"); eq(a.support, b.support, "entry " .. i .. "'s support")
                    eq(a.gap, b.gap, "entry " .. i .. "'s room")
                end
                eq(e.gap_before, q.entries[i].gap_before, "the gap before entry " .. i)
            end
            assert(n >= 2, "too few leaners to compare: " .. n)
            eq(#p.rows, #q.rows, "the rows")
            assert(#p.rows > 1, "one row: the rows are not compared")
            for r, row in ipairs(p.rows) do
                eq(row.first, q.rows[r].first, "row " .. r .. "'s first"); eq(row.last, q.rows[r].last, "row " .. r .. "'s last")
            end
        end)
    end)
    package.loaded["ui/bidi"] = had
    if not ok then error(err, 0) end
end)

-- ── Where the room goes ────────────────────────────────────────────────────

t.test("a right lean: its support stands further along by exactly the room", function()
    withWishes({ ["/b2"] = 1.5 }, function()
        local items = books(5)
        local up = plan(items, { lean = false })
        local p = plan(items, { lean = true })
        local l = p.entries[2].lean
        assert(l and l.deg > 0 and l.support == 3, "b2 leans right onto b3")
        -- What Lean.resolve grants for these books, nothing else.
        local seq = {}
        for i, e in ipairs(up.entries) do
            seq[i] = { fp = e.book.filepath, w = e.w, h = e.h, kind = "spine", gap_before = e.gap_before }
        end
        local want = Lean.resolve(seq)[2]
        eq(l.gap, want.gap); eq(l.deg, want.deg)
        assert(l.gap >= 1, "a lean with no room")
        eq(p.entries[3].gap_before, up.entries[3].gap_before + l.gap, "the room is before the support")
        for i = 1, 5 do
            if i ~= 2 then assert(not p.entries[i].lean, "entry " .. i .. " leans") end
            if i ~= 3 then eq(p.entries[i].gap_before, up.entries[i].gap_before, "gap before " .. i) end
        end
    end)
end)

t.test("a left lean: the room is before the leaning book", function()
    withWishes({ ["/b4"] = -1.5 }, function()
        local items = books(5)
        local up = plan(items, { lean = false })
        local p = plan(items, { lean = true })
        local l = p.entries[4].lean
        assert(l and l.deg < 0 and l.support == 3, "b4 leans left onto b3")
        eq(p.entries[4].gap_before, up.entries[4].gap_before + l.gap)
        eq(p.entries[3].gap_before, up.entries[3].gap_before)
    end)
end)

t.test("off, no book leans and no room is taken", function()
    withWishes({ ["/b2"] = 1.5, ["/b4"] = -1.5 }, function()
        local items = books(6)
        for _i, o in ipairs({ { lean = false }, {} }) do
            local p = plan(items, o)
            for i, e in ipairs(p.entries) do
                assert(not e.lean, "entry " .. i .. " leans with the option off")
                eq(e.gap_before, 0)
            end
        end
    end)
end)

t.test("turned off, the next plan stands every book upright", function()
    withWishes({ ["/b2"] = 1.5 }, function()
        local items = books(5)
        local opts = { content_w = 4000, row_h = 300, n_rows = 4, gap = 0, group_gap = 12, face_out = "none" }
        SS.dropPlanCache()
        opts.lean = true
        assert(Shelf.plan(items, opts).entries[2].lean, "on: b2 leans")
        opts.lean = false
        local p = Shelf.plan(items, opts)
        for i, e in ipairs(p.entries) do
            assert(not e.lean, "entry " .. i .. " still leans")
            eq(e.gap_before, 0, "room left before entry " .. i)
        end
    end)
end)

-- ── Only standing spines lean, onto a spine or a face-out ──────────────────

t.test("covers, stacks, boxes' kin, folders and modules never lean or hold a leaner", function()
    local items = {
        book("s1"), book("f1"), book("s2"), book("l1"), book("s3"),
        { kind = "folder", path = "/dir", label = "dir", first_book = book("dir/x") },
        book("s4"),
        { shelf_module = { module = "clock", w = 1 }, title = "mod", key = "mod" },
        book("s5"),
    }
    local wishes = {
        ["/f1"] = 1.5, ["/l1"] = 1.5, ["/dir/x"] = -1.5,
        -- Spines that would lean onto the stack, the folder and the module.
        ["/s2"] = 1.5, ["/s3"] = -1.5, ["/s4"] = -1.5, ["/s5"] = -1.5,
    }
    withWishes(wishes, function()
        local p = plan(items, { lean = true,
            face_out = { _base = "none", poses = { ["/f1"] = "out", ["/l1"] = "flat" } } })
        for i, e in ipairs(p.entries) do
            assert(not e.lean, "entry " .. i .. " ("
                .. tostring(e.book and (e.book.filepath or e.book.path or e.book.key)) .. ") leans")
        end
        assert(p.entries[2].face_out and p.entries[4].stack and p.entries[8].shelf_module,
            "the shelf is not the one this test means")
    end)
end)

t.test("a spine leans onto a face-out across its gap, at the cover's own height", function()
    -- A face-out stands FACE_GAP from its neighbours, too wide to bridge at
    -- 2 degrees on a 300px row (the controller's ruling: those books stand),
    -- so a taller row, where it can be.
    withWishes({ ["/s1"] = 1.5 }, function()
        local p = plan({ book("s1"), book("f1"), book("s2") }, { lean = true, row_h = 500,
            face_out = { _base = "none", poses = { ["/f1"] = "out" } } })
        local s, f = p.entries[1], p.entries[2]
        local l = s.lean
        assert(f.face_out and l and l.support == 2, "s1 leans onto the face-out")
        eq(l.gap, 0, "a face-out's gap is bridged, no room added")
        eq(f.gap_before, SS.FACE_GAP_DP, "room added on top of the face-out's gap")
        -- The cover and its page block are what stands there, not the
        -- spine height its book was sized from.
        eq(l.deg, Lean.solveDeg(f.gap_before, s.h, f.face_h + f.depth))
    end)
end)

-- ── Group gaps ─────────────────────────────────────────────────────────────

t.test("a book bridging a group gap adds no room", function()
    local items = { group("G1", { "g1", "g2" }), group("G2", { "g3", "g4" }) }
    withWishes({ ["/g2"] = 1.5 }, function()
        local p = plan(items, { lean = true, group_gap = 6 })
        local l = p.entries[2].lean
        assert(l and l.support == 3, "g2 leans across the gap onto g3")
        eq(l.gap, 0)
        eq(p.entries[3].gap_before, 6, "room added on top of the group gap")
        eq(l.deg, Lean.solveDeg(6, p.entries[2].h, p.entries[3].h))
    end)
    withWishes({ ["/g3"] = -1.5 }, function()
        local p = plan(items, { lean = true, group_gap = 6 })
        local l = p.entries[3].lean
        assert(l and l.support == 2 and l.deg < 0, "g3 leans back across the gap onto g2")
        eq(l.gap, 0); eq(p.entries[3].gap_before, 6)
    end)
end)

t.test("a group gap too wide to bridge: the book stands, with no room on top", function()
    local items = { group("G1", { "g1", "g2" }), group("G2", { "g3", "g4" }) }
    withWishes({ ["/g2"] = 1.5, ["/g3"] = -1.5 }, function()
        local p = plan(items, { lean = true, group_gap = 20 })
        assert(not p.entries[2].lean and not p.entries[3].lean, "a lean across a 20px gap at 245px")
        eq(p.entries[3].gap_before, 20)
        eq(p.entries[2].gap_before, 0)
    end)
end)

-- ── Rows ───────────────────────────────────────────────────────────────────

t.test("a lean whose support goes to the next row is gone, and its room with it", function()
    withWishes({ ["/b3"] = 1.5 }, function()
        local items = books(8)
        local up = plan(items, { lean = false })
        local w = up.entries[1].w
        local room = plan(items, { lean = true }).entries[3].lean.gap
        -- b4 fits after b3 standing (4w), not with the room before it.
        -- The greedy fill alone: balancing would even the rows out anyway.
        local cw = 4 * w + room - 1
        local p = plan(items, { lean = true, content_w = cw, balance = false })
        eq(p.rows[1].last, 3, "b4 was not pushed on by the room")
        assert(not p.entries[3].lean, "b3 leans onto a book on the next row")
        eq(p.entries[4].gap_before, 0, "the room is still before b4")
        -- No reflow: the row is shorter for it, and b4 stays where it went.
        eq(used(p, 1), 3 * w)
        eq(rowOf(p, 4), 2)
        -- A row's first book carries no gap in the fill (SpineLayout.fillRows,
        -- balanceRows) nor on screen (rowWidget): the room before b4 never
        -- cost row 2 anything, even before it was given back. Four books
        -- fit there, as they would upright.
        eq(p.rows[2].last, 7, "the room before a row's first book shortened that row")
        eq(plan(items, { lean = false, content_w = cw, balance = false }).rows[1].last, 4, "upright, b4 fits")
    end)
end)

t.test("a left lean at a row's start is gone, and its room with it", function()
    withWishes({ ["/b4"] = -1.5 }, function()
        local items = books(6)
        local w = plan(items, { lean = false }).entries[1].w
        local room = plan(items, { lean = true }).entries[4].lean.gap
        local p = plan(items, { lean = true, content_w = 4 * w + room - 1, balance = false })
        eq(p.rows[2].first, 4)
        assert(not p.entries[4].lean, "b4 leans back onto the row above")
        eq(p.entries[4].gap_before, 0)
    end)
end)

t.test("the shelf's ends never lean outward", function()
    withWishes({ ["/b1"] = -1.5, ["/b4"] = 1.5 }, function()
        local p = plan(books(4), { lean = true })
        for i, e in ipairs(p.entries) do assert(not e.lean, "entry " .. i .. " leans onto nothing") end
    end)
end)

t.test("no row is wider than the plank, leaning or not", function()
    local items = {}
    for i = 1, 80 do items[i] = { filepath = string.format("/shelf/Book %02d.epub", i),
                                   title = "t" .. i, pages = 80 + (i * 37) % 900 } end
    local leaning, trimmed = 0, 0
    for _i, cw in ipairs({ 260, 333, 411, 600 }) do
        for _j, o in ipairs({ { n_rows = math.huge, balance = false, rows_per_page = 1 },
                               { n_rows = 3 } }) do
            o.lean, o.content_w = true, cw
            local p = plan(items, o)
            for r = 1, #p.rows do
                assert(used(p, r) <= cw, string.format("row %d is %d wide on a %d plank", r, used(p, r), cw))
                local row = p.rows[r]
                for i = row.first, row.last do
                    local l = p.entries[i].lean
                    if l then
                        leaning = leaning + 1
                        assert(l.support >= row.first and l.support <= row.last, "a lean off its row")
                    elseif p.entries[i].lean_base then
                        trimmed = trimmed + 1
                    end
                end
            end
        end
    end
    assert(leaning > 0, "nothing leaned: the test shows nothing")
    assert(trimmed > 0, "no lean met a row's end: the test shows less than it says")
end)

-- ── The page and the page map agree ────────────────────────────────────────
-- plan() runs twice for a shelf: the page map plans the whole list, the
-- render plans the list from the page's first book. Both must break the rows
-- in the same places, or a page jump lands where paging on would not.

t.test("a run of left leaners across a page start leans the same in both", function()
    -- b6 starts page 2 and wishes to lean left, b7 too. Planned from the top,
    -- b6 leans onto b5 (dropped: they are on two rows) and so b7 cannot lean
    -- onto b6; planned from b6, nothing stands before b6. b7 must stand in
    -- both, or its room ends the page one book early.
    withWishes({ ["/b6"] = -1.5, ["/b7"] = -1.5 }, function()
        local items = books(14)
        local w = plan(items, { lean = false }).entries[1].w
        local cw = 5 * w
        local map = plan(items, { lean = true, content_w = cw, n_rows = math.huge,
                                  balance = false, rows_per_page = 1 })
        eq(map.rows[2].first, 6)
        local tail = {}
        for i = 6, #items do tail[#tail + 1] = items[i] end
        local page = plan(tail, { lean = true, content_w = cw, n_rows = 1 })
        eq(page.rows[1].last + 5, map.rows[2].last, "the page and the map end page 2 apart")
        assert(not leanAt(page, "/b7") and not leanAt(map, "/b7"), "b7 leans in one of them")
    end)
end)

t.test("every page planned on its own ends where the page map ends it", function()
    local items = {}
    for i = 1, 90 do items[i] = { filepath = string.format("/lib/Author %d/Title %d.epub", i % 7, i),
                                   title = "t" .. i, pages = 60 + (i * 53) % 700 } end
    local SpineLayout = require("lib/bookshelf_spine_layout")
    local function opts(cw, extra)
        local o = { content_w = cw, row_h = 300, gap = 0, group_gap = 12, face_out = "none", lean = true }
        for k, v in pairs(extra) do o[k] = v end
        return o
    end
    for _i, cw in ipairs({ 300, 457 }) do
        local whole = opts(cw, { n_rows = math.huge, balance = false, rows_per_page = 2 })
        SS.dropPlanCache()
        local map = Shelf.plan(items, whole)
        local pages = SpineLayout.paginate(map.rows, 2)
        for pg = 1, #pages - 1 do
            local first = map.entries[pages[pg].first].item_idx
            local tail = {}
            for i = first, #items do tail[#tail + 1] = items[i] end
            -- Fresh, and from the cached whole list (a page turn's derived
            -- entries): both must agree with the map.
            for _k, fresh in ipairs({ true, false }) do
                SS.dropPlanCache()
                if not fresh then Shelf.plan(items, whole) end
                local p = Shelf.plan(tail, opts(cw, { n_rows = 2 }))
                eq(p.next_item + first - 1, map.entries[pages[pg].last + 1].item_idx,
                    string.format("page %d at %d: the next page starts elsewhere (%s)", pg, cw,
                        fresh and "fresh" or "derived"))
            end
        end
    end
end)

t.test("a page planned from the cached list leans as a fresh plan of it does", function()
    -- b4 starts the page and, planned from the top, leans back onto b3.
    withWishes({ ["/b4"] = -1.5, ["/b6"] = 1.5, ["/b2"] = 1.5 }, function()
        local items = books(9)
        local tail = {}
        for i = 4, 9 do tail[#tail + 1] = items[i] end
        local o = { content_w = 4000, row_h = 300, n_rows = 4, gap = 0, group_gap = 12,
                    face_out = "none", lean = true }
        SS.dropPlanCache()
        assert(Shelf.plan(items, o).entries[4].lean, "planned from the top, b4 does not lean")
        local derived = Shelf.plan(tail, o)
        SS.dropPlanCache()
        local fresh = Shelf.plan(tail, o)
        eq(#derived.entries, #fresh.entries)
        for i = 1, #fresh.entries do
            local a, b = derived.entries[i], fresh.entries[i]
            eq(not a.lean, not b.lean, "entry " .. i .. " leans in one plan only")
            if a.lean then eq(a.lean.deg, b.lean.deg); eq(a.lean.support, b.lean.support) end
            eq(a.gap_before, b.gap_before, "the gap before entry " .. i)
        end
        assert(not derived.entries[1].lean, "the page's first book leans onto the page before")
    end)
end)

t.test("a page resuming inside a group gives back the room of the lean it cut off", function()
    local items = { group("G", { "g1", "g2", "g3", "g4", "g5", "g6" }) }
    withWishes({ ["/g3"] = 1.5 }, function()
        local up = plan(items, { lean = false, skip = 3 })
        local p = plan(items, { lean = true, skip = 3 })
        eq(p.entries[1].book.filepath, "/g4")
        eq(p.entries[1].gap_before, up.entries[1].gap_before, "g3's room is still before g4")
    end)
end)

-- ── After the fill ─────────────────────────────────────────────────────────

t.test("a piece dealt into the gap a lean crosses stands the book up", function()
    -- leanRows directly: this fixture deals no ornaments.
    local function entries()
        return {
            { gap_before = 0 },
            { gap_before = 0, lean_base = { deg = 1.4, gap = 0, side = 1 } },
            { gap_before = 6 },
            { gap_before = 0, lean_base = { deg = -1.5, gap = 6, side = -1 } },
        }
    end
    local e = entries()
    e[4].gap_before = 6
    SS.leanRows(e, { { first = 1, last = 4 } }, 0)
    assert(e[2].lean and e[4].lean, "without a piece both lean")
    e = entries()
    e[3].gap_before, e[3].ornament = 6 + 40, { w = 30 }
    e[4].gap_before, e[4].ornament = 6 + 40, { w = 30 }
    SS.leanRows(e, { { first = 1, last = 4 } }, 0)
    eq(e[2].lean, false, "leans into the piece's gap")
    eq(e[3].gap_before, 46, "a bridged lean took no room to give back")
    eq(e[4].lean, false)
    eq(e[4].gap_before, 40, "the room is given back")
end)

t.test("an upright book's lean is false, not nil, so a page's entries hide the cached one", function()
    -- A page turn's entries are proxies over the cached ones: a nil read
    -- through to the lean another plan set on the cached entry.
    local cached = { gap_before = 0, lean = { deg = 1, gap = 3, support = 2 } }
    local e = { setmetatable({}, { __index = cached }), { gap_before = 0 } }
    SS.leanRows(e, { { first = 1, last = 2 } }, 0)
    eq(e[1].lean, false)
end)

-- ── Run ends lean more often ───────────────────────────────────────────────
-- A book at the end of a run (first or last on its row, beside a face-out, a
-- piece or anything else not a standing spine, or at a group's edge) leans
-- more often than one inside a run (Lean.pickEnd), always inward, onto its
-- one neighbour. Decided after the fill, inside a row, only where the row
-- has the room: no page break moves for it.

-- withEnds(ends, fn, wishes): as withWishes, and the books named in ends
-- (by path) wish to lean at a run end by the degrees given (pickEnd).
local function withEnds(ends, fn, wishes)
    withWishes(wishes or {}, function()
        local real = Lean.pickEnd
        Lean.pickEnd = function(fp) return ends[fp] end
        local ok, err = pcall(fn)
        Lean.pickEnd = real
        if not ok then error(err, 0) end
    end)
end
local function leaning(p)
    local out = {}
    for i, e in ipairs(p.entries) do if e.lean then out[#out + 1] = i end end
    return table.concat(out, ",")
end

t.test("the books at a shelf's ends lean inward, onto their one neighbour", function()
    withEnds({ ["/b1"] = 1.5, ["/b6"] = 1.5 }, function()
        local items = books(6)
        local up = plan(items, { lean = false })
        local p = plan(items, { lean = true })
        local a, z = p.entries[1].lean, p.entries[6].lean
        assert(a and a.deg > 0 and a.support == 2, "b1 does not lean right onto b2")
        assert(z and z.deg < 0 and z.support == 5, "b6 does not lean left onto b5")
        assert(a.gap >= 1 and z.gap >= 1, "a lean with no room")
        eq(p.entries[2].gap_before, up.entries[2].gap_before + a.gap, "b1's room is not before b2")
        eq(p.entries[6].gap_before, up.entries[6].gap_before + z.gap, "b6's room is not before it")
        eq(leaning(p), "1,6")
        -- The same geometry resolve gives a lean: real contact, whole px.
        local seq = {}
        for i, e in ipairs(up.entries) do
            seq[i] = { fp = e.book.filepath, w = e.w, h = e.h, kind = "spine", gap_before = e.gap_before }
        end
        local want = Lean.onto(seq, 1, 2, 1.5)
        eq(a.gap, want.gap); eq(a.deg, want.deg)
    end)
end)

t.test("an end book leans inward whichever way it wished, never outward", function()
    withEnds({ ["/b1"] = 1.2, ["/b6"] = 1.8 }, function()
        local p = plan(books(6), { lean = true })
        assert(p.entries[1].lean and p.entries[1].lean.deg > 0, "b1 does not lean inward")
        assert(p.entries[6].lean and p.entries[6].lean.deg < 0, "b6 does not lean inward")
    end, { ["/b1"] = -1.5, ["/b6"] = 1.5 })
end)

t.test("a book inside a run does not get the end's chance", function()
    withEnds({ ["/b3"] = 1.5, ["/b4"] = 1.5 }, function()
        local p = plan(books(6), { lean = true })
        eq(leaning(p), "", "a mid-run book leaned by the end's chance")
    end)
end)

-- endRoom(): the room an end lean of one of these same-sized books takes.
local function endRoom()
    local room
    withEnds({ ["/b1"] = 1.5 }, function() room = plan(books(2), { lean = true }).entries[1].lean.gap end)
    assert(room and room >= 1, "no room to measure")
    return room
end

t.test("a row's ends inside the shelf lean inward too, and the breaks stay", function()
    local room = endRoom()
    withEnds({ ["/b4"] = 1.5, ["/b5"] = 1.5 }, function()
        local items = books(8)
        local w = plan(items, { lean = false }).entries[1].w
        -- Four a row, with room for a lean on each.
        local cw = 4 * w + room
        assert(5 * w > cw, "five books fit a row: the test shows nothing")
        local up = plan(items, { lean = false, content_w = cw, balance = false })
        local p = plan(items, { lean = true, content_w = cw, balance = false })
        eq(up.rows[1].last, 4); eq(p.rows[1].last, 4); eq(p.rows[2].first, 5)
        local a, b = p.entries[4].lean, p.entries[5].lean
        assert(a and a.deg < 0 and a.support == 3, "row 1's last book does not lean back onto b3")
        assert(b and b.deg > 0 and b.support == 6, "row 2's first book does not lean on onto b6")
    end)
end)

t.test("a run end leans only where its row has the room", function()
    local room = endRoom()
    withEnds({ ["/b4"] = 1.5 }, function()
        local items = books(8)
        local w = plan(items, { lean = false }).entries[1].w
        local full = plan(items, { lean = true, content_w = 4 * w + room - 1, balance = false })
        eq(full.rows[1].last, 4)
        assert(not full.entries[4].lean, "leaned with no room on its row")
        for r = 1, #full.rows do assert(used(full, r) <= 4 * w + room - 1, "row " .. r .. " overfull") end
        local fits = plan(items, { lean = true, content_w = 4 * w + room, balance = false })
        eq(fits.rows[1].last, 4)
        assert(fits.entries[4].lean, "the room was there and it did not lean")
        eq(used(fits, 1), 4 * w + room)
    end)
end)

t.test("a book beside a face-out leans away from it, onto the other neighbour", function()
    withEnds({ ["/s2"] = 1.5, ["/s3"] = 1.5 }, function()
        local p = plan({ book("s1"), book("s2"), book("f1"), book("s3"), book("s4") },
            { lean = true, face_out = { _base = "none", poses = { ["/f1"] = "out" } } })
        assert(p.entries[3].face_out, "the shelf is not the one this test means")
        local a, b = p.entries[2].lean, p.entries[4].lean
        assert(a and a.deg < 0 and a.support == 1, "s2 does not lean left onto s1")
        assert(b and b.deg > 0 and b.support == 5, "s3 does not lean right onto s4")
        assert(not p.entries[3].lean, "a face-out leans")
    end)
end)

t.test("a book at a group's edge leans into its group", function()
    local items = { group("G1", { "g1", "g2", "g3" }), group("G2", { "g4", "g5", "g6" }) }
    withEnds({ ["/g3"] = 1.5, ["/g4"] = 1.5, ["/g2"] = 1.5 }, function()
        local p = plan(items, { lean = true, group_gap = 12 })
        local a, b = p.entries[3].lean, p.entries[4].lean
        assert(a and a.deg < 0 and a.support == 2, "g3 does not lean back into its group")
        assert(b and b.deg > 0 and b.support == 5, "g4 does not lean on into its group")
        eq(p.entries[4].gap_before, 12, "room taken from the group gap")
        assert(not p.entries[2].lean, "g2, held by g3, leans too")
    end)
end)

t.test("a book beside a piece leans away from it", function()
    local items = { book("s1"), book("s2"),
        { shelf_module = { module = "clock", w = 1 }, title = "mod", key = "mod" },
        book("s3"), book("s4") }
    withEnds({ ["/s2"] = 1.5, ["/s3"] = 1.5 }, function()
        local p = plan(items, { lean = true })
        assert(p.entries[3].shelf_module, "the shelf is not the one this test means")
        local a, b = p.entries[2].lean, p.entries[4].lean
        assert(a and a.deg < 0 and a.support == 1, "s2 does not lean left onto s1")
        assert(b and b.deg > 0 and b.support == 5, "s3 does not lean right onto s4")
    end)
    -- A piece dealt into a gap (leanRows directly: this fixture deals none).
    local function sp(n, o)
        local e = { book = { filepath = "/" .. n }, w = 30, h = 200, gap_before = 0 }
        for k, v in pairs(o or {}) do e[k] = v end
        return e
    end
    local real = Lean.pickEnd
    Lean.pickEnd = function(fp) return ({ ["/a2"] = 1.5, ["/a3"] = 1.5 })[fp] end
    local ok, err = pcall(function()
        local e = { sp("a1"), sp("a2"), sp("a3", { gap_before = 50, ornament = { w = 30 } }), sp("a4") }
        SS.leanRows(e, { { first = 1, last = 4 } }, 0, function() return 1000 end)
        assert(e[2].lean and e[2].lean.deg < 0 and e[2].lean.support == 1, "a2 does not lean away from the piece")
        assert(e[3].lean and e[3].lean.deg > 0 and e[3].lean.support == 4, "a3 does not lean away from the piece")
        eq(e[3].gap_before, 50, "room added to the piece's gap")
        -- Without the row's width, no run end leans (a caller that does not say).
        e = { sp("a1"), sp("a2"), sp("a3", { gap_before = 50, ornament = { w = 30 } }), sp("a4") }
        SS.leanRows(e, { { first = 1, last = 4 } }, 0)
        assert(not e[2].lean and not e[3].lean, "a run end leaned with no room given")
    end)
    Lean.pickEnd = real
    if not ok then error(err, 0) end
end)

t.test("one at a time at the ends too: no lone book, no leaning support, nothing on a leaner", function()
    -- A lone spine between two covers has nothing inward to rest on.
    withEnds({ ["/s1"] = 1.5 }, function()
        local p = plan({ book("f1"), book("s1"), book("f2") }, { lean = true,
            face_out = { _base = "none", poses = { ["/f1"] = "out", ["/f2"] = "out" } } })
        eq(leaning(p), "", "a lone spine leaned")
    end)
    -- b2 leans back onto b1 (its own wish): b1 holds it, so b1 stands.
    withEnds({ ["/b1"] = 1.5 }, function()
        local p = plan(books(4), { lean = true })
        eq(leaning(p), "2", "a book holding a leaner leans too")
    end, { ["/b2"] = -1.5 })
    -- b2 leans right onto b3: b1 would rest on a leaning book, so it stands.
    withEnds({ ["/b1"] = 1.5 }, function()
        local p = plan(books(4), { lean = true })
        eq(leaning(p), "2", "a book rests on a leaning one")
    end, { ["/b2"] = 1.5 })
    -- A two-book run: both ends would lean onto each other; the first wins.
    withEnds({ ["/b1"] = 1.5, ["/b2"] = 1.5 }, function()
        local p = plan(books(2), { lean = true })
        eq(leaning(p), "1")
    end)
end)

t.test("run ends never move a page break", function()
    local items = {}
    for i = 1, 90 do items[i] = { filepath = string.format("/shelf/Book %02d.epub", i),
                                   title = "t" .. i, pages = 80 + (i * 37) % 900 } end
    local ends_n = 0
    for _i, cw in ipairs({ 260, 333, 411, 600 }) do
        for _j, o in ipairs({ { n_rows = math.huge, balance = false, rows_per_page = 1 },
                               { n_rows = 3 } }) do
            o.lean, o.content_w = true, cw
            local without
            withEnds({}, function() without = plan(items, o) end)
            local all = setmetatable({}, { __index = function() return 1.5 end })
            local with
            withEnds(all, function() with = plan(items, o) end)
            eq(#with.rows, #without.rows, "rows")
            for r = 1, #with.rows do
                eq(with.rows[r].first, without.rows[r].first, "row " .. r .. " first")
                eq(with.rows[r].last, without.rows[r].last, "row " .. r .. " last")
                assert(used(with, r) <= cw, string.format("row %d is %d wide on a %d plank", r, used(with, r), cw))
            end
            eq(with.next_item, without.next_item); eq(with.next_skip, without.next_skip)
            ends_n = ends_n + #leaning(with) - #leaning(without)
        end
    end
    assert(ends_n > 0, "no run end leaned: the test shows nothing")
end)

t.test("a run end's room leaves a row's dealt end piece and lead piece theirs", function()
    -- A stand-in for the pieces (this fixture deals none): two cards, every
    -- shelf an end piece and every other group gap a piece ("always").
    local Deck = require("lib/bookshelf_ornament_deck")
    local saved = {}
    local had = { orn = package.loaded["lib/bookshelf_ornaments"], store = Deck._store,
                  tabs = Deck._tabs, rand = Deck._rand }
    local cards = { { name = "a" }, { name = "b" } }
    package.loaded["lib/bookshelf_ornaments"] = {
        maxWidth = function() return 40 end, ensureTemplate = function() end,
        frequency = function() return 2 end,
        listAll = function() return cards end, listFor = function() return cards end,
        hash = function() return 4242 end,
        place = function(_e, budget, _stand, o) return { w = math.min(40, budget, o.max_room or 40) } end,
    }
    Deck._store = { read = function(k) return saved[k] end, save = function(k, v) saved[k] = v end }
    Deck._tabs = function() return {} end
    Deck._rand = function() return 1 end
    local ok, err = pcall(function()
        local items = {}
        for g = 1, 14 do
            local names = {}
            for k = 1, 2 + (g * 5) % 4 do names[k] = string.format("g%02d_%d", g, k) end
            items[g] = group("G" .. g, names)
        end
        local pad = math.max(0, SS.plankUnit(300))
        local rowends, leads, added = 0, 0, 0
        for _i, cw in ipairs({ 300, 377, 452, 530 }) do
            for _j, o in ipairs({ { n_rows = math.huge, balance = false, rows_per_page = 2 },
                                   { n_rows = 3 } }) do
                o.lean, o.content_w, o.orn_shelf = true, cw, "s"
                local none, all
                withEnds({}, function() none = plan(items, o) end)
                withEnds(setmetatable({}, { __index = function() return 1.5 end }),
                         function() all = plan(items, o) end)
                for r, row in ipairs(all.rows) do
                    if row.last >= row.first then
                        local w = used(all, r)
                        if row.ornament then
                            rowends = rowends + 1
                            w = w + SS.rowEndRoom(pad, row.ornament)
                        end
                        local lp = all.entries[row.first].lead_ornament
                        if lp then
                            leads = leads + 1
                            w = w + lp.w + SS.ornPad(pad, lp)
                        end
                        assert(w <= cw, string.format("row %d holds %d on a %d plank (%s)", r, w, cw,
                            row.ornament and "end piece" or "lead piece"))
                        if row.ornament or lp then
                            for i = row.first, row.last do
                                if all.entries[i].lean and not none.entries[i].lean then added = added + 1 end
                            end
                        end
                    end
                end
            end
        end
        assert(rowends > 0 and leads > 0, string.format("end pieces %d, lead pieces %d: the test shows less than it says", rowends, leads))
        assert(added > 0, "no run end leaned on a row with a piece: the test shows nothing")
    end)
    package.loaded["lib/bookshelf_ornaments"] = had.orn
    Deck._store, Deck._tabs, Deck._rand = had.store, had.tabs, had.rand
    if not ok then error(err, 0) end
end)

-- ── Callers ────────────────────────────────────────────────────────────────

t.test("the main shelf, both passes, and the Shelf module plan with the shelf's choice", function()
    local w = assert(io.open("lib/bookshelf_widget.lua")):read("*a")
    local base = assert(w:match("\nfunction BookshelfWidget:_spinePlanBase%(content_w, shelf_h, all_items%)\n(.-)\nend\n"))
    assert(base:find("lean            = self:_spineLean(),", 1, true), "the shelf's passes plan upright")
    local shelf = assert(io.open("micromodules/shelf.lua")):read("*a")
    local body = assert(shelf:match("\nlocal function spineBody%(ctx, tab, w, h, gap, label%)\n(.-)\nend\n"))
    assert(body:find("lean          = SpineShelf.leanFor(tab),", 1, true), "the Shelf module plans upright")
end)

t.test("the shelf leans as its choice says, but not while a book is arranged", function()
    local w = assert(io.open("lib/bookshelf_widget.lua")):read("*a")
    local body = assert(w:match("\nfunction BookshelfWidget:_spineLean%(%)\n(.-)\nend\n"), "no _spineLean")
    local tab = { id = "s", spine_untidy = "lean" }
    local f = F.compile("return function(self)\n" .. body .. "\nend", { require = function(name)
        if name == "lib/bookshelf_tab_model" then return { getById = function() return tab end } end
        assert(name == "lib/bookshelf_spine_shelf", name)
        return SS
    end })()
    eq(f({ chip = "s" }), true)
    eq(f({ chip = "s", _arranging = true }), false, "books lean while one is moved among them")
    tab.spine_untidy = nil
    eq(f({ chip = "s" }), false)
end)

t.done()
