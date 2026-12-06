-- tests/_test_flat_stack.lua
-- Lay flat: a book on a hand-ordered shelf set to Choose for each book can lie
-- on its side. This file covers the stored setting and the questions asked of
-- it (SpineShelf.faceOutSpec, liesFlat, facesOut).
-- Run from the plugin root: lua tests/_test_flat_stack.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
local SS = require("lib/bookshelf_spine_shelf")
-- Lay flat boxes are off in the release (FLAT_BOXES); these test the
-- drawing kept for when they come back.
require("lib/bookshelf_series_boxes").FLAT_BOXES = true
local SpineLayout = require("lib/bookshelf_spine_layout")
local Space = require("lib/bookshelf_space")

t.test("a chosen spec carries the flat set, always a table", function()
    local spec = SS.faceOutSpec({ chosen = true, flat = { ["/a"] = true } })
    eq(spec.chosen, true)
    eq(spec.flat["/a"], true)
    local bare = SS.faceOutSpec({ chosen = true })
    eq(type(bare.flat), "table")
    eq(next(bare.flat), nil, "empty")
    eq(type(bare.spine), "table")
end)

t.test("liesFlat is true only for a chosen spec's flat book", function()
    local spec = SS.faceOutSpec({ chosen = true, flat = { ["/a"] = true } })
    eq(SS.liesFlat(spec, { filepath = "/a" }), true)
    eq(SS.liesFlat(spec, { filepath = "/b" }), false)
    eq(SS.liesFlat(SS.faceOutSpec({ all = true }), { filepath = "/a" }), false)
    eq(SS.liesFlat(SS.faceOutSpec({ favorites = true }), { filepath = "/a" }), false)
end)

t.test("a flat book does not face out", function()
    local spec = SS.faceOutSpec({ chosen = true, flat = { ["/a"] = true } })
    eq(SS.facesOut(spec, {}, { filepath = "/a" }), false)
    eq(SS.facesOut(spec, {}, { filepath = "/b" }), true)
end)

-- ── Folding flat books into stacks (SpineShelf.plan) ────────────────────────
local Shelf = F.configure(SS)
local FlatStack = require("lib/bookshelf_flat_stack")

local function book(name, pages)
    return { filepath = "/" .. name, title = name, pages = pages or 300 }
end
local function flatSet(...)
    local s = {}
    for _, n in ipairs({ ... }) do s["/" .. n] = true end
    return s
end
local function plan(items, flat, extra)
    SS.dropPlanCache()
    local o = { content_w = 4000, row_h = 300, n_rows = 4,
                face_out = { chosen = true, spine = {}, flat = flat } }
    for k, v in pairs(extra or {}) do o[k] = v end
    return Shelf.plan(items, o)
end
local function names(entries)
    local out = {}
    for _, e in ipairs(entries) do
        if e.stack then
            local b = {}
            for _, s in ipairs(e.stack.books) do b[#b + 1] = s.book.title end
            out[#out + 1] = "[" .. table.concat(b, ",") .. "]"
        elseif e.shelf_module then
            out[#out + 1] = "M"
        else
            out[#out + 1] = e.book.title
        end
    end
    return table.concat(out, " ")
end

-- Lay flat on any hand-ordered shelf, not just Choose for each book: the
-- shelf's hand-set looks ride on its face-out choice (SpineShelf.faceOutFor).
t.test("flat books stack on a shelf facing out by reasons", function()
    local items = { book("s1"), book("a", 100), book("b", 400), book("s2") }
    SS.dropPlanCache()
    local p = Shelf.plan(items, { content_w = 4000, row_h = 300, n_rows = 4,
        face_out = { _base = "none", poses = { ["/a"] = "flat", ["/b"] = "flat", ["/s2"] = "out" } } })
    eq(names(p.entries), "s1 [a,b] s2")
    eq(p.entries[1].face_out, false, "no reason faces it out")
    eq(p.entries[3].face_out, true, "faced out by hand")
end)

t.test("a flat book wins over All books", function()
    local items = { book("s1"), book("a"), book("s2") }
    SS.dropPlanCache()
    local p = Shelf.plan(items, { content_w = 4000, row_h = 300, n_rows = 4,
        face_out = { _base = "all", poses = { ["/a"] = "flat" } } })
    eq(names(p.entries), "s1 [a] s2")
    eq(p.entries[1].face_out, true)
end)

t.test("three_flat_one_stack", function()
    local items = { book("s1"), book("a", 100), book("b", 400), book("c", 800), book("s2") }
    local p = plan(items, flatSet("a", "b", "c"), { face_out = { chosen = true,
        spine = { ["/s1"] = true, ["/s2"] = true }, flat = flatSet("a", "b", "c") } })
    eq(names(p.entries), "s1 [a,b,c] s2")
    local st = p.entries[2].stack
    eq(#st.books, 3)
    local maxL, sumT = 0, 0
    for i, e in ipairs(st.books) do
        eq(e.flat, true, "book " .. i .. " marked flat")
        eq(e.face_out, false)
        eq(st.lengths[i], e.h); eq(st.thick[i], e.w)
        if e.h > maxL then maxL = e.h end
        sumT = sumT + e.w
    end
    local top = st.books[3]
    eq(st.top_d, math.floor(top.h / ((top.look and top.look.aspect) or SpineLayout.DEFAULT_ASPECT)))
    eq(st.face_h, math.floor(st.top_d * SpineLayout.VIEW_SIN))
    local s = p.entries[2]
    eq(s.w, maxL); eq(s.h, sumT + st.face_h)
    eq(s.face_out, false); eq(s.label, "")
    eq(s.book, top.book); eq(s.look, top.look)
    eq(s.item_idx, 2); eq(s.item_idx_last, 4)
    eq(s.item, st.books[1].item); eq(s.run_idx, st.books[1].run_idx)
    eq(s.gap_before, Space.px(SS.FACE_GAP_DP))
    eq(p.entries[3].gap_before, Space.px(SS.FACE_GAP_DP))
end)

t.test("stack_splits_at_limit", function()
    local items = { book("s1"), book("a"), book("b"), book("c"), book("d"), book("s2") }
    local fl = flatSet("a", "b", "c", "d")
    -- Same pages, so every book has one thickness. Find a row height whose
    -- limit seats two of them and the top face, not three.
    local row_h
    for rh = 60, 2000, 2 do
        local p = plan(items, fl, { row_h = rh })
        local st = p.entries[2].stack
        local t1 = st and st.thick[1]
        if t1 then
            local lim = FlatStack.limit(rh)
            local fh = st.face_h
            if 2 * t1 + fh <= lim and 3 * t1 + fh > lim then row_h = rh break end
        end
    end
    assert(row_h, "no row height seats exactly two")
    local p = plan(items, fl, { row_h = row_h })
    eq(names(p.entries), "s1 [a,b] [c,d] s2")
    for i = 2, 3 do assert(p.entries[i].h <= FlatStack.limit(row_h), "stack over limit") end
end)

t.test("lone_flat_book", function()
    local items = { book("f1"), book("a"), book("f2") }
    local before = plan(items, {})
    local p = plan(items, flatSet("a"))
    eq(names(p.entries), "f1 [a] f2")
    eq(#p.entries[2].stack.books, 1)
    local fg = Space.px(SS.FACE_GAP_DP)
    eq(p.entries[2].gap_before, fg); eq(p.entries[3].gap_before, fg)
    for _, i in ipairs({ 1, 3 }) do
        local a, b = before.entries[i], p.entries[i]
        eq(b.face_out, true)
        eq(b.w, a.w); eq(b.h, a.h); eq(b.gap_before, a.gap_before); eq(b.item_idx, a.item_idx)
    end
end)

t.test("module_breaks_stack", function()
    local items = { book("s1"), book("a"), { shelf_module = { module = "clock", w = 1 },
        title = "mod", key = "mod" }, book("b"), book("s2") }
    local p = plan(items, flatSet("a", "b"))
    eq(names(p.entries), "s1 [a] M [b] s2")
end)

local function thirty()
    local items = {}
    for i = 1, 30 do items[i] = book(string.format("b%02d", i), 100 + i * 17) end
    return items
end

t.test("stack_paging", function()
    local items = thirty()
    local fl = flatSet("b08", "b09", "b10", "b11", "b12")
    -- A narrow row so the 30 books span several rows and pages.
    local p = plan(items, fl, { content_w = 600, n_rows = math.huge, balance = false,
                                rows_per_page = 1 })
    local idx
    for i, e in ipairs(p.entries) do if e.stack then idx = i end end
    assert(idx, "no stack")
    eq(p.entries[idx].item_idx, 8); eq(p.entries[idx].item_idx_last, 12)
    eq(#p.entries[idx].stack.books, 5)
    eq(p.entries[idx + 1].item_idx, 13)
    assert(#p.rows > 1, "expected several rows")
    for _, r in ipairs(p.rows) do
        local first = p.entries[r.first]
        local last = p.entries[r.last]
        local lo = first.item_idx
        local hi = last.item_idx_last or last.item_idx
        -- A row (a page here) starts and ends on whole items only.
        assert(not (lo > 8 and lo <= 12), "a page starts inside the stack")
        assert(not (hi >= 8 and hi < 12), "a page ends inside the stack")
    end
    -- The cursor after a page that ends on the stack steps past its last book.
    local hit = false
    for cw = 200, 3000, 10 do
        local q = plan(items, fl, { content_w = cw, n_rows = 1 })
        local last = q.entries[q.rows[#q.rows].last]
        if last.stack then
            eq(q.next_item, 13, "next page after the stack")
            eq(q.next_skip, 0)
            eq(q.shown, 12)
            hit = true
            break
        end
    end
    assert(hit, "no width ends a page on the stack")
    -- A window that ends on the stack names the item after its last book.
    local tail = {}
    for i = 1, 12 do tail[i] = items[i] end
    local q = plan(tail, fl, { content_w = 100000, n_rows = 1 })
    eq(q.entries[#q.entries].stack ~= nil, true)
    eq(q.next_item, 13)
end)

t.test("no_flat_no_change", function()
    local items = thirty()
    local function shape(p)
        local out = {}
        for i, e in ipairs(p.entries) do
            out[i] = { e.w, e.h, e.gap_before, e.item_idx, e.face_out, e.stack ~= nil }
        end
        return out
    end
    local o = { content_w = 600, n_rows = math.huge, balance = false }
    local absent = plan(items, nil, o)
    local empty = plan(items, {}, o)
    eq(#absent.entries, 30)
    eq(#empty.entries, #absent.entries)
    for i = 1, #absent.entries do
        local a, b = shape(absent)[i], shape(empty)[i]
        for k = 1, 6 do eq(b[k], a[k], "entry " .. i .. " field " .. k) end
        eq(a[6], false)
    end
end)

t.test("a page that starts inside a cached stack is rebuilt, not dropped", function()
    local items = thirty()
    local fl = flatSet("b08", "b09", "b10", "b11", "b12")
    plan(items, fl, { content_w = 600, n_rows = math.huge, balance = false })
    -- The next plan names items from b10 on: a suffix of the cached list
    -- whose first entry would be the stack's middle.
    local rest = {}
    for i = 10, 30 do rest[#rest + 1] = items[i] end
    local q = Shelf.plan(rest, { content_w = 600, row_h = 300, n_rows = math.huge,
        balance = false, face_out = { chosen = true, spine = {}, flat = fl } })
    eq(q.entries[1].stack and #q.entries[1].stack.books, 3, "b10..b12 stand as a stack")
    eq(q.entries[1].item_idx, 1); eq(q.entries[1].item_idx_last, 3)
    eq(q.entries[2].item_idx, 4)
end)

t.test("pin after a row that ends on a stack goes after its last book", function()
    local items = thirty()
    local p = plan(items, flatSet("b08", "b09", "b10", "b11", "b12"))
    local idx
    for i, e in ipairs(p.entries) do if e.stack then idx = i end end
    eq(p.entries[idx].item_idx, 8)
    eq(SS.pinAfter(p.entries, idx, "after"), 12)
    eq(SS.pinAfter(p.entries, idx, "before"), 7)
end)

-- ── Drawing a stack ─────────────────────────────────────────────────────────
-- KOReader's rotatedCopy(90) turns a picture ANTICLOCKWISE on screen (its top
-- goes to the left) and rotatedCopy(270) clockwise: checked against the real
-- libblitbuffer (a 2x3 buffer's top-left pixel lands bottom-left at 90). A
-- top-down title (titleRotation 270) reads left to right turned anticlockwise,
-- head at the left; a bottom-up one (90) turned clockwise, head at the right.
t.test("turn_follows_text_direction", function()
    eq(FlatStack.turn("top_down"), 90)
    eq(FlatStack.turn(270), 90)
    eq(FlatStack.turn("bottom_up"), 270)
    eq(FlatStack.turn(90), 270)
end)

t.test("top_face_height", function()
    local q = FlatStack.topFace(300, 200, 0, 100)
    eq(#q, 4)
    eq(q[1][1], 0); eq(q[1][2], 100)
    eq(q[2][1] - q[1][1], 300)
    eq(q[3][1], 300); eq(q[4][1], 0)
    eq(q[1][2] - q[4][2], math.floor(200 * 0.208))
    eq(q[2][2] - q[3][2], math.floor(200 * 0.208))
end)

t.test("cover_head_matches_spine", function()
    -- Head left (turned anticlockwise, 90): the cover's top edge (cv = 0)
    -- along u = 0, its spine edge (cu = 0) along the front, v = 0.
    for _, v in ipairs({ 0, 0.3, 1 }) do
        local _cu, cv = FlatStack.coverPixel(0, v, 90)
        eq(cv, 0, "head at u = 0, v " .. v)
    end
    for _, u in ipairs({ 0, 0.5, 1 }) do
        local cu = FlatStack.coverPixel(u, 0, 90)
        eq(cu, 0, "spine edge at the front, u " .. u)
    end
    -- Head right (turned clockwise, 270): the top edge along u = 1. The
    -- cover is turned with the book, not mirrored, so the edge at the front
    -- is the one a clockwise turn brings there (cu = 1): the up face of a
    -- book turned that way is its back cover, whose spine edge that is.
    for _, v in ipairs({ 0, 0.3, 1 }) do
        local _cu, cv = FlatStack.coverPixel(1, v, 270)
        eq(cv, 0, "head at u = 1, v " .. v)
    end
    for _, u in ipairs({ 0, 0.5, 1 }) do
        local cu = FlatStack.coverPixel(u, 0, 270)
        eq(cu, 1, "front edge, u " .. u)
    end
    -- A turn, never a mirror: going right along u then back along v turns the
    -- same way on the cover for both (the map's determinant has one sign).
    local function det(turn)
        local a0, b0 = FlatStack.coverPixel(0.5, 0.5, turn)
        local a1, b1 = FlatStack.coverPixel(0.6, 0.5, turn)
        local a2, b2 = FlatStack.coverPixel(0.5, 0.6, turn)
        return (a1 - a0) * (b2 - b0) - (b1 - b0) * (a2 - a0)
    end
    assert(det(90) * det(270) > 0, "one of the two turns mirrors the cover")
end)

t.test("stack_shadow_skyline", function()
    -- Each step's column stands as high as the visible corner of that
    -- book's own top face: its spine's top plus its face height.
    local stack = { lengths = { 300, 240, 200 }, thick = { 20, 20, 20 },
                    face_hs = { 10, 10, 10 }, face_h = 10 }
    local cols = FlatStack.shadowColumns(stack, 0)
    local want = { { 0, 30, 30 }, { 30, 20, 50 }, { 50, 200, 70 }, { 250, 20, 50 }, { 270, 30, 30 } }
    eq(#cols, #want)
    local sum = 0
    for i, w in ipairs(want) do
        eq(cols[i].x, w[1], "col " .. i .. " x"); eq(cols[i].w, w[2], "col " .. i .. " w")
        eq(cols[i].h, w[3], "col " .. i .. " h"); eq(cols[i].foot, 0)
        sum = sum + cols[i].w
    end
    eq(sum, 300)
    -- Placed at the row's cursor.
    local moved = FlatStack.shadowColumns(stack, 100)
    eq(moved[1].x, 100); eq(moved[5].x + moved[5].w, 400)
    -- One book: one column, its length and its thickness plus the top face.
    local one = FlatStack.shadowColumns({ lengths = { 200 }, thick = { 25 }, face_h = 8 }, 7)
    eq(#one, 1); eq(one[1].x, 7); eq(one[1].w, 200); eq(one[1].h, 33)
end)

-- What renderSpineFace hands back for a stand-in entry: its front face, the
-- standing height less the page block it carves (the real one's size).
local function faceSurface(entry)
    local edge = SS.carvedTopEdge(entry.h, entry.look and entry.look.aspect, entry.no_top_edge)
    return F.surface(entry.w, entry.h - edge)
end

t.test("longer_book_under_shorter_shows_its_face", function()
    local f = FlatStack.faces({ lengths = { 300, 200 }, face_hs = { 40, 30 } }, 300)
    eq(#f, 2)
    eq(f[1].i, 1); eq(f[1].h, 40); eq(f[1].x, 0); eq(f[1].L, 300)
    eq(#f[1].spans, 2)
    eq(f[1].spans[1].x, 0);   eq(f[1].spans[1].w, 50)
    eq(f[1].spans[2].x, 250); eq(f[1].spans[2].w, 50)
    eq(f[2].i, 2); eq(f[2].h, 30); eq(#f[2].spans, 1)
    eq(f[2].spans[1].x, 50); eq(f[2].spans[1].w, 200)
    -- The upper book longer: the lower one's face is hidden, so it gets none.
    local g = FlatStack.faces({ lengths = { 200, 300 }, face_hs = { 30, 40 } }, 300)
    eq(#g, 1); eq(g[1].i, 2)
    -- Equal lengths: only the top book's face.
    local h = FlatStack.faces({ lengths = { 250, 250 }, face_hs = { 30, 30 } }, 250)
    eq(#h, 1); eq(h[1].i, 2)
end)

t.test("fold_records_each_books_face", function()
    local items = { book("s1"), book("a", 200), book("b", 300), book("s2") }
    local p = plan(items, flatSet("a", "b"))
    local st = p.entries[2].stack
    for i, e in ipairs(st.books) do
        local aspect = (e.look and e.look.aspect) or SpineLayout.DEFAULT_ASPECT
        eq(st.depths[i], math.floor(e.h / aspect))
        eq(st.face_hs[i], math.floor(st.depths[i] * SpineLayout.VIEW_SIN))
    end
    eq(st.face_hs[#st.books], st.face_h)
    eq(st.depths[#st.books], st.top_d)
end)

t.test("lower_book_face_painted_beside_a_shorter_one", function()
    local Repo = require("lib/bookshelf_book_repository")
    local had = Repo.getCoverBB
    Repo.getCoverBB = function() return nil end
    local real_face = SS.renderSpineFace
    SS.renderSpineFace = function(entry) return faceSurface(entry), true end
    local function be(name, L) return { book = { filepath = "/" .. name, title = name },
                                        w = 20, h = L, look = F.look, label = name } end
    local b1, b2 = be("long", 300), be("short", 200)
    local e = { stack = { books = { b1, b2 }, lengths = { 300, 200 }, thick = { 20, 20 },
                          face_hs = { 40, 30 }, depths = { 200, 150 }, top_d = 150, face_h = 30 },
                book = b2.book, w = 300, h = 70, look = F.look, label = "" }
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local w = Widget:new{ entry = e, width = 300, height = 120, callbacks = {} }
    local bb = F.surface(300, 120)
    w:paintTo(bb, 0, 0)
    SS.renderSpineFace = real_face
    Repo.getCoverBB = had
    local function rectAt(px, py)
        local hit
        for _, r in ipairs(bb.rects) do
            if px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h then hit = r end
        end
        return hit
    end
    -- The long book's top is at 120 - 20 = 100; its face rises 40 above it,
    -- seen beside the short book (x 0..50 and 250..300).
    local l = rectAt(10, 80)
    assert(l, "no face left of the short book")
    eq(l.x, 0); eq(l.w, 50); eq(l.y, 60); eq(l.h, 40)
    local r = rectAt(290, 80)
    assert(r, "no face right of the short book")
    eq(r.x, 250); eq(r.w, 50)
    -- Nothing of it painted where the short book lies on it.
    for _, rr in ipairs(bb.rects) do
        assert(not (rr.y == 60 and rr.x < 250 and rr.x + rr.w > 50), "long book's face under the short one")
    end
    -- The short book's face, full width, over its own top (120 - 40 = 80).
    local t2 = rectAt(150, 70)
    assert(t2, "no top face")
    eq(t2.x, 50); eq(t2.w, 200); eq(t2.y, 50); eq(t2.h, 30)
    w:free()
end)

t.test("top_face_no_cover", function()
    local Repo = require("lib/bookshelf_book_repository")
    local had = Repo.getCoverBB
    Repo.getCoverBB = function() return nil end
    local real_face = SS.renderSpineFace
    -- The spines are SpineBookSlot's business (and the rig's); this asks
    -- only about the top face.
    SS.renderSpineFace = function(entry) return faceSurface(entry), true end
    local items = { book("s1"), book("a", 200), book("b", 300), book("s2") }
    local p = plan(items, flatSet("a", "b"))
    local e = p.entries[2]
    assert(e.stack, "no stack")
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local H_ = e.h + 40
    local w = Widget:new{ entry = e, width = e.w, height = H_, callbacks = {} }
    local bb = F.surface(e.w, H_)
    w:paintTo(bb, 0, 0)
    SS.renderSpineFace = real_face
    Repo.getCoverBB = had
    -- The middle of the top face: above the books, below the face's far edge.
    local st = e.stack
    local top_y = H_ - (e.h - st.face_h)
    local px, py = math.floor(e.w / 2), top_y - math.floor(st.face_h / 2) - 1
    local hit
    for _, r in ipairs(bb.rects) do
        if px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h then hit = r end
    end
    assert(hit, "nothing painted on the top face")
    local look = SS.shownLook(e.book)
    eq(hit.c.r, look.r); eq(hit.c.g, look.g); eq(hit.c.b, look.b)
    -- Spanning the top book's length, centred.
    local L = st.lengths[#st.lengths]
    eq(hit.w, L); eq(hit.x, math.floor((e.w - L) / 2))
    w:free()
end)

-- ── Taps and selection on a stack ───────────────────────────────────────────
-- The stack measured from its top: book 3's face (8), then t = 30, 20, 10
-- from the top down.
t.test("book_at_heights", function()
    local st = { lengths = { 200, 200, 200 }, thick = { 10, 20, 30 },
                 face_hs = { 8, 8, 8 }, face_h = 8 }
    for y = 0, 7 do eq(FlatStack.bookAt(st, y), 3, "face y " .. y) end
    for y = 8, 37 do eq(FlatStack.bookAt(st, y), 3, "y " .. y) end
    for y = 38, 57 do eq(FlatStack.bookAt(st, y), 2, "y " .. y) end
    for y = 58, 67 do eq(FlatStack.bookAt(st, y), 1, "y " .. y) end
    eq(FlatStack.bookAt(st, 68), nil)
    eq(FlatStack.bookAt(st, -1), nil, "the wall above")
end)

t.test("book_at_lower_face_ends", function()
    -- A long book (300) under a short one (200): its face shows 50 px each
    -- side of the short one, 40 high, over its own top.
    local st = { lengths = { 300, 200 }, thick = { 20, 40 },
                 face_hs = { 40, 30 }, face_h = 30 }
    -- Stack: top face 0..29, short book 30..69, long book 70..89.
    eq(FlatStack.bookAt(st, 10, 150), 2, "the top face")
    eq(FlatStack.bookAt(st, 50, 150), 2, "the short book")
    -- Beside the short book, its height: the long book's face ends (its
    -- face rises 40 above its top, 30..69).
    eq(FlatStack.bookAt(st, 50, 10), 1, "the long book's left face end")
    eq(FlatStack.bookAt(st, 50, 290), 1, "the long book's right face end")
    eq(FlatStack.bookAt(st, 80, 10), 1, "the long book itself")
    -- Above the long book's face, beside the top face: empty, so the y rule.
    eq(FlatStack.bookAt(st, 10, 10), 2, "beside the top face")
end)

-- stackEntry(fh): three books of 200, 30/20/10 thick, faces fh tall
-- (default 8; the swing tests take taller ones, which leave room for the
-- opening's second swing).
local function stackEntry(fh)
    fh = fh or 8
    local function be(name, L, t_)
        return { book = { filepath = "/" .. name, title = name }, w = t_, h = L,
                 look = F.look, label = name }
    end
    local b1, b2, b3 = be("bot", 200, 30), be("mid", 200, 20), be("top", 200, 10)
    return { stack = { books = { b1, b2, b3 }, lengths = { 200, 200, 200 },
                       thick = { 30, 20, 10 }, face_hs = { fh, fh, fh },
                       depths = { 40, 40, 40 }, top_d = 40, face_h = fh },
             book = b3.book, w = 200, h = 60 + fh, look = F.look, label = "" }
end

t.test("tap_reaches_book", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local e = stackEntry()
    local got = {}
    local lifted = false
    local cbs = {
        on_book_tap  = function(b) got.tap = b end,
        on_book_hold = function(b) got.hold = b end,
        on_book_open = function(b) got.open = b end,
        lift_shown   = function() return lifted end,
    }
    local w = Widget:new{ entry = e, width = 200, height = 120, callbacks = cbs }
    w.dimen.x, w.dimen.y = 0, 0
    -- The stack stands on the widget's foot: its top at 120 - 68 = 52; the
    -- middle book from 52 + 8 + 10 = 70 to 90.
    local function at(y) return { pos = { x = 100, y = y } } end
    eq(w:onTap(nil, at(80)), true)
    eq(got.tap, e.stack.books[2].book, "a tap at the middle book's height")
    eq(SS.last_tapped_slot and SS.last_tapped_slot.book, e.stack.books[2].book)
    w:onTap(nil, at(115))
    eq(got.tap, e.stack.books[1].book, "the bottom book")
    w:onTap(nil, at(55))
    eq(got.tap, e.stack.books[3].book, "the top face is the top book")
    eq(w:onHold(nil, at(80)), true)
    eq(got.hold, e.stack.books[2].book)
    eq(w:onDoubleTap(nil, at(115)), true)
    eq(got.open, e.stack.books[1].book)
    -- The wall above is no book's, lifted book or not: the tap, the hold and
    -- the double tap fall through to the shelf (a tap on empty shelf puts a
    -- lifted book back).
    got.tap, got.hold, got.open = nil, nil, nil
    eq(w:onTap(nil, at(10)), false); eq(got.tap, nil)
    eq(w:onHold(nil, at(10)), false); eq(got.hold, nil)
    eq(w:onDoubleTap(nil, at(10)), false); eq(got.open, nil)
    lifted = true
    eq(w:onTap(nil, at(10)), false)
    eq(got.tap, nil)
    -- On a book it still picks it.
    w:onTap(nil, at(80))
    eq(got.tap, e.stack.books[2].book)
end)

t.test("swing_in_place", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local e = stackEntry()
    local w = Widget:new{ entry = e, width = 200, height = 120, callbacks = {},
                          selected_filepath = "/mid" }
    eq(w:swungFilepath(), "/mid", "the selected book starts swung out")
    eq(w:_setSwung("/mid", false), true)
    eq(w:swungFilepath(), nil)
    eq(w:_setSwung("/bot", true), true)
    eq(w:swungFilepath(), "/bot")
    -- Setting another book down leaves the swung one out.
    eq(w:_setSwung("/top", false), true)
    eq(w:swungFilepath(), "/bot")
    eq(FlatStack.TURN_DEG, 10); eq(FlatStack.OPEN_SLIDE_DP, 12)
end)

t.test("lying_rect", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local r = Widget.lyingRect({ x = 10, y = 70, L = 180, t = 20 }, 100, 500)
    eq(r.x, 110); eq(r.y, 570); eq(r.w, 180); eq(r.h, 20)
    -- A painted size wins over the laid-out one.
    r = Widget.lyingRect({ x = 10, y = 70, L = 180, t = 20, w = 178, h = 21 }, 100, 500)
    eq(r.x, 110); eq(r.y, 570); eq(r.w, 178); eq(r.h, 21)
    eq(Widget.lyingRect(nil, 0, 0), nil)
end)

-- turnStubs() -> undo: no covers, each spine and its page block tagged with
-- its book (renderSpineFace; renderSpineTop: a 12 px page block).
local function turnStubs()
    local Repo = require("lib/bookshelf_book_repository")
    local had_cover, had_face, had_top = Repo.getCoverBB, SS.renderSpineFace, SS.renderSpineTop
    Repo.getCoverBB = function() return nil end
    SS.renderSpineFace = function(entry, _night, o)
        local s_ = faceSurface(entry); s_.fp = entry.book.filepath
        s_.bulk = o and o.is_bulk_selected
        return s_, true
    end
    SS.renderSpineTop = function(entry)
        local s_ = F.surface(entry.w, 12); s_.top_fp = entry.book.filepath
        return s_, true
    end
    return function()
        Repo.getCoverBB, SS.renderSpineFace, SS.renderSpineTop = had_cover, had_face, had_top
    end
end

-- partsBlits(bb, parts) -> { front = {...}, top = {...}, ends = {...} }: the
-- blits a paint made from each of a turned book's parts (by source buffer).
local function partsBlits(bb, parts)
    local out = { front = {}, top = {}, ends = {} }
    for _, bl in ipairs(bb.blits) do
        for name, part in pairs(parts) do
            if bl.src == part.buf then table.insert(out[name], bl) end
        end
    end
    return out
end

t.test("turn_pose_is_the_turned_box", function()
    -- The book a box turned about its right front corner, under the shelf
    -- camera: the spine slopes down to the left by L sin VIEW_SIN, the cover
    -- maps back to itself, the page block's edges run up and to the left at
    -- cos VIEW_SIN / sin, the right end stays put, and unturned it is the
    -- stack's own drawing (the cover a depth z up, z VIEW_SIN).
    local v = SpineLayout.VIEW_SIN
    local P = FlatStack.turnPose(400, 40, 267, 10)
    local c, s = math.cos(math.rad(10)), math.sin(math.rad(10))
    local function near(a, b, what) assert(math.abs(a - b) < 1e-6, what .. ": " .. a .. " ~= " .. b) end
    near(P.drop(0), 400 * s * v, "the left end's drop"); near(P.drop(400), 0, "the right end moved")
    near(P.X0, 400 * (1 - c), "the spine's left edge"); near(P.xl, P.X0 - 267 * s, "the page block's back edge")
    for _, q in ipairs({ { 10, 20 }, { 200, 100 }, { 399, 266 } }) do
        local X = P.X0 + q[1] * c - q[2] * s
        local Y = (400 - q[1]) * s * v - q[2] * c * v
        local xc, z = P.coverAt(X, Y)
        near(xc, q[1], "cover x"); near(z, q[2], "cover depth")
    end
    -- The page block: up (rows fall) and to the left with depth.
    local slope = (P.endTop(0) - P.endTop(267)) / (267 * s)
    near(slope, c * v / s, "the page block's slant")
    assert(P.topAt(399.9) > -2, "the right end's corner moved up")
    assert(P.contains(200, P.frontAt(200) + 1) and not P.contains(200, -200))
    assert(P.contains(P.xl + 2, P.endTop((P.X0 - P.xl - 2) / s) + 5), "the page block is not hit")
    local R = FlatStack.turnPose(400, 40, 267, 0)
    near(R.drop(0), 0, "unturned: no drop"); near(R.xl, 0, "unturned: no page block")
    near(R.topAt(100), -267 * v, "unturned: the cover's back edge is the face height up")
end)

t.test("a_turned_book_keeps_to_its_room", function()
    -- fitPose: the turned outline (page block to right end) centered on
    -- where the book lies, as much clear either side as before; within the
    -- room (the page block no further than room_left past the stack's left,
    -- the right end room_right past its right), centered in that room where
    -- centered on itself would pass it; narrower room, it turns less, a half
    -- degree at a time (down to MIN_DEG, then only as far as it must).
    local function span(P, x) return x + P.dx + P.xl, x + P.dx + P.L end
    local function off(P, x) local a, b = span(P, x); return (a + b) / 2 - (x + P.L / 2) end
    local free = FlatStack.fitPose(400, 40, 267, 10, 0, 400, nil, nil)
    eq(free.deg, 10)
    assert(math.abs(off(free, 0)) <= 0.5, "not centered on where it lies: " .. off(free, 0))
    -- Room either side: centered on itself, not turned less.
    local P = FlatStack.fitPose(400, 40, 267, 10, 0, 400, 30, 30)
    eq(P.deg, 10)
    assert(math.abs(off(P, 0)) <= 0.5, "not centered with room for it")
    local lo, hi = span(P, 0)
    assert(lo >= -30 and hi <= 430, "past its room: " .. lo .. ".." .. hi)
    -- Room on the right only: centered in the room, inside it.
    P = FlatStack.fitPose(400, 40, 267, 10, 0, 400, 10, 60)
    eq(P.deg, 10)
    lo, hi = span(P, 0)
    assert(lo >= -10 and hi <= 460, "past its room: " .. lo .. ".." .. hi)
    assert(math.abs((lo + 10) - (460 - hi)) <= 1, "not centered in its room")
    -- Tight both sides: turned less until it fits.
    local T = FlatStack.fitPose(400, 40, 267, 10, 0, 400, 10, 25)
    assert(T.deg < 10 and T.deg >= FlatStack.MIN_DEG, "not turned less: " .. T.deg)
    lo, hi = span(T, 0)
    assert(lo >= -10 and hi <= 425, "past its room")
    -- No room at all: below MIN_DEG, as far as it must.
    local Z = FlatStack.fitPose(400, 40, 267, 10, 0, 400, 0, 0)
    lo, hi = span(Z, 0)
    assert(lo >= -0.0001 and hi <= 400, "past its room with none")
    -- The opening's turn keeps to the same room.
    local O = FlatStack.fitPose(400, 40, 267, 20, 0, 400, 10, 60)
    lo, hi = span(O, 0)
    assert(lo >= -10 and hi <= 460, "the opening's turn past its room")
end)

t.test("open_from_a_stack", function()
    -- A lying book opens slid out toward the viewer, turned as when selected
    -- (OPEN_SLIDE_DP down on screen): with the live shelf, the shelf's own
    -- tree repainted clipped round the stack with the book slid out
    -- (whatever it uncovers comes back from behind it); with none, only the
    -- book. Not the cover grid's flex, whose page block read as a white
    -- block at its end.
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local e = stackEntry(24)
    local saved = package.loaded["lib/bookshelf_widget"]
    local flexed = false
    package.loaded["lib/bookshelf_widget"] = { flexCoverOpen = function() flexed = true end }
    local undo = turnStubs()
    local Screen = require("device").screen
    local had_bb = Screen.bb
    local IC = require("ui/widget/container/inputcontainer")
    local had_paint = IC.paintTo
    local ok, err = pcall(function()
        local cbs = { on_book_tap = function() end, on_book_open = function() end }
        local w = Widget:new{ entry = e, width = 200, height = 120, callbacks = cbs }
        w:paintTo(F.surface(1000, 1000), 50, 400)
        local rec = w._built.books[2]
        local bw, bh = rec.bb:getWidth(), rec.bb:getHeight()
        -- The middle book lies from 400 + 70 to 400 + 90.
        w:onTap(nil, { pos = { x = 150, y = 480 } })
        local slot = SS.last_tapped_slot
        eq(slot.book, e.stack.books[2].book)
        eq(slot.dimen.x, 50 + rec.x); eq(slot.dimen.y, 470); eq(slot.dimen.w, bw); eq(slot.dimen.h, bh)
        -- No live shelf: the book alone, slid out (no plank here: the
        -- whole slide).
        Screen.bb = F.surface(1000, 1000)
        local x, y, ww, h = SS.paintOpeningTilt(slot)
        eq(flexed, false, "the cover flex played on a lying spine")
        local pose = w:_poseOf(2)
        eq(pose.deg, FlatStack.TURN_DEG, "the opening turned it further")
        local slide = require("device").screen:scaleBySize(FlatStack.OPEN_SLIDE_DP)
        local got = partsBlits(Screen.bb, w:_turnedParts(2, pose, false))
        assert(#got.front > 1 and #got.ends > 1 and #got.top > 1, "not all three faces drawn")
        eq(got.front[1].y, 470 + slide + math.floor(pose.drop(0) + 0.5), "its left end is not slid out")
        eq(got.front[#got.front].y, 470 + slide, "its right end is not slid out with it")
        eq(got.front[1].x, 50 + rec.x + pose.dx + math.floor(pose.X0 + 0.5), "the slide moved it sideways")
        -- The region: out to its page block on the left, from above the
        -- stack down past its left end.
        assert(x <= 50 + rec.x + math.floor(pose.xl) and y < 400 and x + ww >= 250
               and y + h > 470 + bh + slide,
               "the region does not cover the turned book")
        -- A live shelf: its tree repainted, clipped to that region, with the
        -- book slid out while it paints.
        local clipped, during
        local shelf = { dimen = { x = 0, y = 0 } }
        package.loaded["lib/bookshelf_widget"] = { live = shelf }
        IC.paintTo = function(self_, bb, px, py)
            if self_ == shelf then
                clipped = bb
                local _, p_ = w:_turned()
                during = p_ and { deg = p_.deg, dy = p_.dy }
            end
        end
        Screen.bb = F.surface(1000, 1000)
        local x2, y2, w2, h2 = SS.paintOpeningTilt(slot)
        IC.paintTo = had_paint
        assert(clipped, "the shelf was not repainted")
        assert(during, "the book was not turned while the shelf painted")
        eq(during.deg, FlatStack.TURN_DEG); eq(during.dy, slide, "the book was not slid out while the shelf painted")
        eq(x2, x); eq(y2, y); eq(w2, ww); eq(h2, h)
        eq(w:_turned(), nil, "the opening's slide stayed after its frame")
        -- On a plank too, every book slides the whole way (the bottom one
        -- over the plank's edge), and the region reaches where it lands.
        local pw = Widget:new{ entry = stackEntry(24), width = 200, height = 120, callbacks = cbs,
                               plank = { inset = 4, face = 6 } }
        pw:paintTo(F.surface(1000, 1000), 0, 0)
        for i = 1, 3 do eq(pw:_slideOf(i, pw:_poseOf(i)), slide, "book " .. i .. " slid less") end
        package.loaded["lib/bookshelf_widget"] = { flexCoverOpen = function() end }
        Screen.bb = F.surface(1000, 1000)
        local P1 = pw:_poseOf(1)
        local bx, by, bw2, bh2 = pw:_paintOpen("/bot")
        assert(bx and by + bh2 >= 90 + 30 + math.floor(P1.drop(0)) + slide,
               "the region stops above where the bottom book lands")
        -- A double tap leaves the same rendezvous.
        SS.last_tapped_slot = nil
        w:onDoubleTap(nil, { pos = { x = 150, y = 515 } })
        eq(SS.last_tapped_slot.book, e.stack.books[1].book)
        eq(SS.last_tapped_slot.dimen.y, 490)
    end)
    IC.paintTo = had_paint
    SS.last_tapped_slot = nil
    Screen.bb = had_bb
    undo()
    package.loaded["lib/bookshelf_widget"] = saved
    if not ok then error(err, 0) end
end)

t.test("open_from_a_stack_on_the_shelf", function()
    -- The shelf's open finds a stack book by its stand-in in the registry.
    local src = io.open("lib/bookshelf_widget.lua"):read("*a")
    local find = src:match("\nfunction BookshelfWidget:_findSpineSlot%(fp%)\n(.-)\nend\n")
    assert(find and find:find("direct.paintOpenFlat", 1, true),
        "a stack book is not found for the opening effect")
end)

t.test("page_counter_counts_stack_books", function()
    local e = stackEntry()
    eq(FlatStack.entryBooks(e), 3, "a stack is its books")
    eq(FlatStack.entryBooks({ book = { filepath = "/x" } }), 1)
    eq(FlatStack.entryBooks({ book = {}, series_box = { stack = { books = { 1, 2 } } } }), 1,
       "a box set counts once, as the total counts it")
    eq(FlatStack.entryBooks(nil), 1)
    local recs = FlatStack.entryRecords(e)
    eq(#recs, 3); eq(recs[1].filepath, "/bot"); eq(recs[3].filepath, "/top")
    eq(FlatStack.entryRecords({ book = { filepath = "/x" } })[1].filepath, "/x")
    eq(#FlatStack.entryRecords({}), 0)
    -- The footer's range and the hero's swipe cycle take them.
    local src = io.open("lib/bookshelf_widget.lua"):read("*a")
    assert(src:find("n_books = n_books + FlatStack.entryBooks(en)", 1, true),
        "the page counter counts a stack as one book")
    assert(src:find("FlatStack.entryRecords(en)", 1, true),
        "the swipe cycle skips a stack's lower books")
end)

t.test("swing_registry_in_the_row", function()
    -- rowWidget registers every book of a stack, each by a proxy the
    -- selection repaint's _setLifted path takes (no .entry, so it is not
    -- mistaken for a spine slot).
    for _, n in ipairs({ "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
                         "ui/widget/overlapgroup", "ui/widget/verticalgroup",
                         "ui/widget/verticalspan" }) do
        package.loaded[n] = package.loaded[n] or F.Widget
    end
    local items = { book("s1"), book("a", 200), book("b", 300), book("s2") }
    local p = plan(items, flatSet("a", "b"))
    local row = SS.rowWidget{ plan = p, row = p.rows[1], width = 4000, height = 300,
                              gap = 4, callbacks = {}, selected_filepath = "/b" }
    local reg = row._slots_by_fp
    assert(reg["/s1"] and reg["/s1"].entry, "a spine is still its slot")
    local pa, pb = reg["/a"], reg["/b"]
    assert(pa and pb, "a stack book missing from the registry")
    for _, px in ipairs({ pa, pb }) do
        eq(px.entry, nil, "a proxy with .entry would be flagged as a spine")
        assert(px.dimen, "proxy without dimen")
        eq(type(px._setLifted), "function")
    end
    -- The repaint's call: set the swung book down, lift the other.
    eq(pb:_setLifted(false), true)
    eq(pa:_setLifted(true), true)
end)

t.test("proxy_hit_rect_is_the_book_as_drawn", function()
    -- A stand-in's dimen is the pile's reach (a book swung out to either
    -- side), for the repaint; a tap is hit by the book itself (hitRect), or
    -- the spine beside a flat book is taken for it (_shelfBookAtPos).
    local undo = turnStubs()
    local ok, err = pcall(function()
        local Widget = require("lib/bookshelf_flat_stack_widget")
        local w = Widget:new{ entry = stackEntry(24), width = 200, height = 120, callbacks = {} }
        local bb = F.surface(400, 200)
        w:paintTo(bb, 0, 0)
        local px = w:_proxy("/mid")
        eq(type(px.hitRect), "function", "no hitRect on the stand-in")
        local r = px.hitRect()
        local want = Widget.lyingRect({ x = w._built.books[2].x, y = w._built.books[2].y,
            w = w._built.books[2].bb:getWidth(), h = w._built.books[2].bb:getHeight() }, w.dimen.x, w.dimen.y)
        eq(r.x, want.x); eq(r.y, want.y); eq(r.w, want.w); eq(r.h, want.h)
        assert(r.w <= px.dimen.w, "the drawn book is wider than the reach")
    end)
    undo()
    assert(ok, err)
end)

t.test("turned_book_shows_three_faces_and_bulk_marked", function()
    -- The selected book turned: its spine scaled by cos and laid in runs of
    -- one drop (most at the left, none at the right end); its page block a
    -- column per screen column left of the spine, each lower toward the
    -- front; its cover on top. The books above and under it are not moved;
    -- a second paint makes nothing new.
    local undo = turnStubs()
    local ok, err = pcall(function()
        local Widget = require("lib/bookshelf_flat_stack_widget")
        local sel = { isActive = function() return true end,
                      contains = function(_, fp) return fp == "/bot" or fp == "/top" end }
        local w = Widget:new{ entry = stackEntry(24), width = 200, height = 120, callbacks = {},
                              selected_filepath = "/mid", selection = sel }
        local bb = F.surface(400, 200)
        w:paintTo(bb, 0, 0)
        local rec = w._built.books[2]
        local pose = w:_poseOf(2)
        local parts = w:_turnedParts(2, pose, false)
        local got = partsBlits(bb, parts)
        -- The spine: runs, left end lowest, right end where it lies.
        local fr = got.front
        assert(#fr > 2, "the spine is not laid in runs")
        eq(fr[1].x, rec.x + pose.dx + math.floor(pose.X0 + 0.5))
        eq(fr[1].y, 70 + math.floor(pose.drop(0) + 0.5))
        eq(fr[#fr].y, 70, "its right end moved down")
        eq(fr[#fr].x + fr[#fr].w, rec.x + pose.dx + rec.bb:getWidth(), "its right end is not where its outline centers it")
        for k = 2, #fr do assert(fr[k].y <= fr[k - 1].y, "the spine does not slope down to the left") end
        -- The page block: left of the spine, rising to the left at the slant.
        local en = got.ends
        assert(#en > 2, "no page block")
        assert(en[#en].x < fr[1].x and en[1].x < rec.x, "the page block is not out at the left")
        local slope = (en[#en].y - en[1].y) / (en[#en].x - en[1].x)
        assert(math.abs(slope - pose.c * pose.v / pose.s) < 0.1, "the page block's slant is off: " .. slope)
        -- The cover: on top, its blits all over the turned cover.
        assert(#got.top > 0, "no cover")
        for _, bl in ipairs(got.top) do
            local X, Y = bl.x - rec.x - pose.dx + 0.5, bl.y - 70 + 0.5
            assert(pose.coverAt(X, Y) or pose.contains(X, Y + 1) or pose.contains(X, Y - 1),
                   "a cover blit off the turned cover at " .. X .. "," .. Y)
        end
        -- The others where they lie, bulk marks on.
        local whole = {}
        for _, bl in ipairs(bb.blits) do
            local fp = bl.src.original and bl.src.original.fp
            if fp then whole[fp] = bl end
        end
        eq(whole["/bot"].y, 90); eq(whole["/top"].y, 60); eq(whole["/mid"], nil)
        eq(whole["/bot"].src.original.bulk, true); eq(whole["/top"].src.original.bulk, true)
        local BBm = package.loaded["ffi/blitbuffer"]
        local had_new, made = BBm.new, 0
        BBm.new = function(...) made = made + 1; return had_new(...) end
        w:paintTo(F.surface(400, 200), 0, 0)
        BBm.new = had_new
        eq(made, 0, "the turned pose was made again")
        w:free()
    end)
    undo()
    if not ok then error(err, 0) end
end)

t.test("a swung lower book counts as a lift on the shelf", function()
    -- _liftShown asks _shelfSlotRect where the selected book is. A stack
    -- widget answers to no .book, so its books are found by their proxies
    -- in the row's registry, or a tap on the wall never drops one.
    local src = F.source("lib/bookshelf_widget.lua")
    local args, code = src:match("\nfunction BookshelfWidget:_shelfSlotRect%((.-)%)\n(.-)\nend\n")
    assert(code, "_shelfSlotRect is gone")
    local fn = assert(load("return function(self, " .. args .. ")\n" .. code .. "\nend"))()
    local function geom(x, y, w, h)
        return { x = x, y = y, w = w, h = h,
                 copy = function(g) return geom(g.x, g.y, g.w, g.h) end }
    end
    local widget = { book = { filepath = "/top" }, dimen = geom(10, 20, 100, 50) }
    local row = { widget, _slots_by_fp = {
        ["/top"] = { dimen = geom(10, 20, 114, 50) },
        ["/low"] = { dimen = geom(10, 20, 114, 50) } } }
    local bw = { _shelf_dims = { n_shelves = 1, shelf_top_idx = 1 }, _inner_vgroup = { row } }
    local r = fn(bw, "/low")
    assert(r, "a lower stack book has no rect")
    eq(r.w, 114)
    eq(fn(bw, "/top").w, 100, "the tree walk still answers first")
    eq(fn(bw, "/nope"), nil)
end)

-- ── Task 4b: faces match their painted spines; a darker edge ────────────────
t.test("faces_and_taps_follow_the_painted_spines", function()
    -- Book 1 painted 296 wide (two short of its 300), book 2 at 200.
    local st = { lengths = { 300, 200 }, thick = { 20, 40 }, face_hs = { 40, 30 }, face_h = 30 }
    local sp = FlatStack.bookSpans(st, 300, { 296, 200 })
    eq(sp[1].x, 2); eq(sp[1].w, 296)
    eq(sp[2].x, 50); eq(sp[2].w, 200)
    local f = FlatStack.faces(st, 300, { 296, 200 })
    eq(f[1].x, 2); eq(f[1].L, 296)
    eq(f[1].spans[1].x, 2); eq(f[1].spans[1].w, 48)
    eq(f[1].spans[2].x, 250); eq(f[1].spans[2].w, 48)
    -- Centred on the width it is given, not the stack's own.
    local g = FlatStack.faces(st, 320)
    eq(g[2].spans[1].x, 60)
    -- Taps read the same geometry: x 1 is off book 1's painted face end.
    eq(FlatStack.bookAt(st, 50, 2, 300, { 296, 200 }), 1)
    eq(FlatStack.bookAt(st, 50, 1, 300, { 296, 200 }), 2, "nothing painted: the y rule")
    eq(FlatStack.bookAt(st, 50, 5, 320), 2, "centred in 320, x 5 is left of book 1's face")
    eq(FlatStack.bookAt(st, 50, 5, 300), 1)
end)

local function narrowWidget(short_by)
    local Repo = require("lib/bookshelf_book_repository")
    local had = Repo.getCoverBB
    Repo.getCoverBB = function() return nil end
    local real_face = SS.renderSpineFace
    -- A spine render that comes out narrower than the book's length, as the
    -- crop and turn can leave it.
    local by_fp = { ["/long"] = 300, ["/short"] = 200 }
    SS.renderSpineFace = function(entry)
        return F.surface(entry.w, by_fp[entry.book.filepath] - short_by), true
    end
    local function be(name, L) return { book = { filepath = "/" .. name, title = name },
                                        w = 20, h = L, look = F.look, label = name } end
    local b1, b2 = be("long", 300), be("short", 200)
    local e = { stack = { books = { b1, b2 }, lengths = { 300, 200 }, thick = { 20, 20 },
                          face_hs = { 40, 30 }, depths = { 200, 150 }, top_d = 150, face_h = 30 },
                book = b2.book, w = 300, h = 70, look = F.look, label = "" }
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local w = Widget:new{ entry = e, width = 300, height = 120, callbacks = {} }
    local bb = F.surface(300, 120)
    bb.shades = {}
    function bb:darkenRect(x, y, rw, rh, by) self.shades[#self.shades + 1] = { x=x, y=y, w=rw, h=rh, by=by, op="d" } end
    function bb:lightenRect(x, y, rw, rh, by) self.shades[#self.shades + 1] = { x=x, y=y, w=rw, h=rh, by=by, op="l" } end
    w:paintTo(bb, 0, 0)
    SS.renderSpineFace = real_face
    Repo.getCoverBB = had
    return w, bb
end

t.test("face_spans_its_painted_spine", function()
    local w, bb = narrowWidget(4)
    -- Spines as blitted: the long one 296 wide at x 2, the short one 196 at 52.
    local blits = {}
    for _, b in ipairs(bb.blits) do blits[#blits + 1] = b end
    eq(#blits, 2)
    eq(blits[1].x, 2); eq(blits[1].w, 296)
    eq(blits[2].x, 52); eq(blits[2].w, 196)
    -- The faces (fills, no cover) over exactly those spans.
    local top, ends = nil, {}
    for _, r in ipairs(bb.rects) do
        if r.h == 30 then top = r elseif r.h == 40 then ends[#ends + 1] = r end
    end
    assert(top, "no top face")
    eq(top.x, 52); eq(top.w, 196)
    eq(#ends, 2)
    eq(ends[1].x, 2); eq(ends[1].w, 50)
    eq(ends[2].x, 248); eq(ends[2].w, 50)
    w:free()
end)

t.test("face_has_a_darker_edge_round_what_shows", function()
    local w, bb = narrowWidget(0)
    local px = 1   -- Screen:scaleBySize(1) at the fixture's dpi
    local function has(x, y, rw, rh)
        for _, s in ipairs(bb.shades) do
            if s.x == x and s.y == y and s.w == rw and s.h == rh then return s end
        end
    end
    -- The top face (x 50..250, y 50..80): all four sides.
    assert(has(50, 50, 200, px), "top face, far edge")
    assert(has(50, 79, 200, px), "top face, front edge")
    assert(has(50, 51, px, 28), "top face, left end")
    assert(has(249, 51, px, 28), "top face, right end")
    -- The long book's left face end (x 0..50, y 60..100): its own outline,
    -- the cut end included; nothing across where the short book lies.
    assert(has(0, 60, 50, px), "left end, far edge")
    assert(has(0, 99, 50, px), "left end, front edge")
    assert(has(0, 61, px, 38), "left end, outer end")
    assert(has(49, 61, px, 38), "left end, cut end")
    for _, s in ipairs(bb.shades) do
        -- Under the short book (its spine, y 80..100) nothing; and no edge
        -- of the long book's face runs past its cut ends into x 50..250.
        assert(not (s.y >= 80 and s.y < 100 and s.x < 250 and s.x + s.w > 50),
               "an edge across the hidden part")
        assert(not (s.y >= 60 and s.y < 100 and s.x < 50 and s.x + s.w > 50), "past the left cut")
        assert(not (s.y >= 60 and s.y < 100 and s.x < 250 and s.x + s.w > 250), "past the right cut")
        eq(s.op, "d", "day mode darkens")
    end
    w:free()
end)

t.test("face_edge_in_night_mode_lightens_the_inverted_face", function()
    F.night = true
    local w, bb = narrowWidget(0)
    F.night = false
    assert(#bb.shades > 0, "no edge")
    for _, s in ipairs(bb.shades) do eq(s.op, "l") end
    w:free()
end)

-- ── Box sets lay flat (Series boxes: Lay flat) ──────────────────────────────
local Boxes = require("lib/bookshelf_series_boxes")
local function saga(n, name)
    local ms = {}
    for i = 1, n do
        ms[i] = { filepath = "/" .. (name or "saga") .. i, title = "Vol " .. i,
                  series_name = name or "Saga", series_index = i, page_count = 100 + 60 * i }
    end
    return Boxes.box(ms, name or "Saga")
end
local FLAT = { series_box_style = "flat", content_w = 2000, row_h = 300 }
-- inSeries(stack) -> a flat box's piled books in series order: the pile is
-- the other way up, the first in the series on top.
local function inSeries(st)
    local out = {}
    for i = #st.books, 1, -1 do out[#out + 1] = st.books[i] end
    return out
end
local function flatBase()
    local h = SpineLayout.spineHeight(300, F.look.aspect)
    return { w = 160, h = h, face_h = h - 10, depth = 8, aspect = F.look.aspect, ref_w_dp = 22 }
end

t.test("flat_box_geometry", function()
    local box = saga(5)
    local base = flatBase()
    local g = Boxes.geometry(box, base, FLAT)
    eq(g.style, "flat")
    local st = g.stack
    eq(#st.books, 5)
    eq(st.books[5].book.filepath, box.books[1].filepath, "first in series on top")
    eq(st.books[1].book.filepath, box.books[5].filepath, "last at the bottom")
    local sum, maxL = 0, 0
    for i, e in ipairs(st.books) do
        eq(e.h, base.h, "member " .. i .. " stands as tall as the box would")
        eq(st.thick[i], e.w); eq(st.lengths[i], e.h)
        eq(e.label, box.books[6 - i].title)
        sum = sum + e.w
        if e.h > maxL then maxL = e.h end
    end
    assert(st.thick[1] > st.thick[5], "a longer book lies thicker, as a loose spine")
    local band = SS.textHeight(SS.titleSize(base.ref_w_dp)) + 4
    eq(g.band_h, band)
    eq(g.face_h, st.face_h)
    eq(g.w, maxL)
    eq(g.h, sum + st.face_h + band)
end)

t.test("flat_box_members_are_as_thick_as_loose_spines", function()
    local box = saga(4)
    local g = Boxes.geometry(box, flatBase(), FLAT)
    -- The same books standing loose on the same shelf.
    local items, spine = {}, {}
    for i, m in ipairs(box.books) do
        items[i] = { filepath = m.filepath, title = m.title, page_count = m.page_count }
        spine[m.filepath] = true
    end
    local p = plan(items, nil, { face_out = { chosen = true, spine = spine, flat = {} } })
    for i = 1, 4 do eq(inSeries(g.stack)[i].w, p.entries[i].w, "member " .. i) end
end)

t.test("flat_box_member_keeps_its_favourite_mark", function()
    local had = package.loaded.readcollection
    package.loaded.readcollection = { coll = { favorites = { ["/saga2"] = {} } } }
    local g = Boxes.geometry(saga(3), flatBase(), FLAT)
    package.loaded.readcollection = had
    eq(inSeries(g.stack)[1].favourite, false)
    eq(inSeries(g.stack)[2].favourite, true)
end)

t.test("flat_box_capped", function()
    local box = saga(40)
    local base = flatBase()
    local g = Boxes.geometry(box, base, FLAT)
    local st = g.stack
    local limit = FlatStack.limit(300)
    assert(#st.books >= 1 and #st.books < 40, "forty books fitted one row: " .. #st.books)
    assert(g.h <= limit, "box over the row's limit")
    eq(g.count, 40)
    -- One more would not have fitted: its thickness and its face on top.
    local nxt = Boxes.geometry(saga(#st.books + 1), base, FLAT)
    eq(#nxt.stack.books, #st.books, "the next book was left out though it fitted")
end)

t.test("other_styles_unchanged", function()
    local function ser(v)
        if type(v) ~= "table" then return tostring(v) end
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local out = {}
        for _, k in ipairs(keys) do out[#out + 1] = tostring(k) .. "=" .. ser(v[k]) end
        return "{" .. table.concat(out, ",") .. "}"
    end
    local ms = {}
    for i = 1, 5 do ms[i] = { filepath = "/s" .. i, title = "S" .. i, series_name = "Saga",
                              series_index = i, pages = 100 * i } end
    local box = Boxes.box(ms, "Saga")
    local base = { w = 160, h = 248, face_h = 240, depth = 8, aspect = 1.5, ref_w_dp = 22 }
    local slip = "{border=2,count=5,depth=8,face_h=240,front_h=182,h=248,label_size=11,lid=0,pad=3,%srise=66,spines={1={member=1,w=18,x=0},2={member=2,w=21,x=18},3={member=3,w=25,x=39},4={member=4,w=29,x=64},5={member=5,w=33,x=93}},strip_h=15,style=slipcase,w=134,wall=4,wall_top=34}"
    eq(ser(Boxes.geometry(box, base, { content_w = 2000, row_h = 300 })), slip:format(""))
    eq(ser(Boxes.geometry(box, base, { content_w = 2000, row_h = 300, series_box_plain = true })),
       slip:format("plain=true,"))
    eq(ser(Boxes.geometry(box, base, { content_w = 2000, row_h = 300, series_box_style = "spines" })),
       "{border=2,count=5,depth=8,face_h=240,h=248,inner_h=221,label_size=11,lid=8,pad=3,spines={1={member=1,w=16},2={member=2,w=19},3={member=3,w=22},4={member=4,w=26},5={member=5,w=29}},strip_h=15,style=spines,w=116}")
end)

t.test("flat_box_shadow_counts_the_band", function()
    local g = Boxes.geometry(saga(5), flatBase(), FLAT)
    local plain = FlatStack.shadowColumns(g.stack, 100)
    local cols = Boxes.shadowColumns(g, 100, 6)
    eq(#cols, #plain)
    for i, c in ipairs(cols) do
        eq(c.x, plain[i].x); eq(c.w, plain[i].w); eq(c.foot, 0)
        eq(c.h, plain[i].h + g.band_h)
    end
end)

local function flatBoxWidget(cbs)
    local box = saga(4)
    local g = Boxes.geometry(box, flatBase(), FLAT)
    local e = { book = box, item = box, series_box = g, w = g.w, h = g.h,
                look = F.look, label = "", face_out = true }
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local w = Widget:new{ entry = e, width = g.w, height = g.h + 40, callbacks = cbs or {} }
    w.dimen.x, w.dimen.y = 0, 0
    return w, box, g
end

t.test("flat_box_tap_drills_in", function()
    local taps, holds = {}, {}
    local cbs = {
        on_series_tap  = function(b) taps[#taps + 1] = b end,
        on_series_hold = function(b) holds[#holds + 1] = b end,
        on_book_tap  = function() error("a flat box opened a member") end,
        on_book_hold = function() error("a flat box held a member") end,
        on_book_open = function() error("a flat box opened a member") end,
    }
    local w, box, g = flatBoxWidget(cbs)
    local H_ = g.h + 40
    -- The band, a member low down, the top member, the top face, the wall.
    for _, y in ipairs({ H_ - 2, H_ - g.band_h - 2, 40 + g.face_h + 2, 41, 10 }) do
        eq(w:onTap(nil, { pos = { x = math.floor(g.w / 2), y = y } }), true, "tap at " .. y)
    end
    eq(#taps, 5)
    for _, b in ipairs(taps) do eq(b, box) end
    eq(w:onHold(nil, { pos = { x = 5, y = H_ - 2 } }), true)
    eq(w:onDoubleTap(nil, { pos = { x = 5, y = H_ - 2 } }), true)
    eq(#holds, 1); eq(holds[1], box)
    eq(#taps, 6, "a double tap drills in too")
end)

t.test("flat_box_paints_band_and_box_cover", function()
    local Repo = require("lib/bookshelf_book_repository")
    local had = Repo.getCoverBB
    local asked = {}
    Repo.getCoverBB = function(fp) asked[#asked + 1] = fp; return nil end
    local real_face = SS.renderSpineFace
    SS.renderSpineFace = function(entry) return faceSurface(entry), true end
    local w, box, g = flatBoxWidget()
    local H_ = g.h + 40
    local bb = F.surface(g.w, H_)
    local paints = F.text_paints
    w:paintTo(bb, 0, 0)
    SS.renderSpineFace = real_face
    Repo.getCoverBB = had
    -- The band: the full width at the foot, band_h tall.
    local band
    for _, r in ipairs(bb.rects) do
        if r.x == 0 and r.w == g.w and r.y == H_ - g.band_h and r.h == g.band_h then band = r end
    end
    assert(band, "no band at the foot")
    assert(F.text_paints > paints, "the series name was not printed")
    -- The books stand on the band.
    local lowest = 0
    for _, b in ipairs(bb.blits) do lowest = math.max(lowest, b.y + b.h) end
    eq(lowest, H_ - g.band_h)
    -- The top face is the box's cover (its first book's), not the top member's.
    local saw_first, saw_top = false, false
    for _, fp in ipairs(asked) do
        if fp == box.books[1].filepath then saw_first = true end
        if fp == box.books[4].filepath then saw_top = true end
    end
    assert(saw_first, "the top face did not ask for the box's cover")
    assert(not saw_top, "the top face asked for the top member's own cover")
    w:free()
end)

t.test("flat_box_in_the_row", function()
    for _, n in ipairs({ "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
                         "ui/widget/overlapgroup", "ui/widget/verticalgroup",
                         "ui/widget/verticalspan" }) do
        package.loaded[n] = package.loaded[n] or F.Widget
    end
    local box = saga(4)
    local p = plan({ book("s1"), box, book("s2") }, nil,
        { series_box_style = "flat", face_out = { chosen = true, flat = {},
          spine = { ["/s1"] = true, ["/s2"] = true } } })
    local e = p.entries[2]
    assert(e.series_box, "no box entry")
    eq(e.series_box.style, "flat")
    eq(e.w, e.series_box.w); eq(e.h, e.series_box.h)
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local real_new, made = Widget.new, nil
    Widget.new = function(cls, o)
        local w = real_new(cls, o)
        if o and o.entry == e then made = w end
        return w
    end
    local row = SS.rowWidget{ plan = p, row = p.rows[1], width = 4000, height = 300,
                              gap = 4, callbacks = {} }
    Widget.new = real_new
    assert(made, "the flat box was not drawn as a stack")
    for _, m in ipairs(box.books) do
        eq(row._slots_by_fp[m.filepath], nil, "a member of a box registered as a book")
    end
end)

-- ── Task 6b: a flat box's name as a tag on the shelf edge ───────────────────
local function rowStubs()
    for _, n in ipairs({ "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
                         "ui/widget/overlapgroup", "ui/widget/verticalgroup",
                         "ui/widget/verticalspan" }) do
        package.loaded[n] = package.loaded[n] or F.Widget
    end
end
local SPINE_S = { chosen = true, flat = {}, spine = { ["/s1"] = true, ["/s2"] = true } }
local function rowOf(p)
    rowStubs()
    return SS.rowWidget{ plan = p, row = p.rows[1], width = 4000, height = 300,
                         gap = 4, callbacks = {} }
end
local function spansOf(row)
    local b = row._shelf_badges
    return (b and b.spans) or {}
end

t.test("own_flat_box_name_is_a_tag_on_the_edge", function()
    local box = saga(4)
    local p = plan({ book("s1"), box, book("s2") }, nil,
        { series_box_style = "flat", face_out = SPINE_S })
    local e = p.entries[2]
    eq(e.item, e.book, "a box of its own")
    local g = e.series_box
    eq(g.style, "flat")
    eq(g.band_h, nil, "an own flat box has no band")
    local sum = 0
    for _, tt in ipairs(g.stack.thick) do sum = sum + tt end
    eq(g.h, sum + g.stack.face_h)
    local spans = spansOf(rowOf(p))
    eq(#spans, 1)
    eq(spans[1].label, "Saga")
    eq(spans[1].w, e.w)
    -- Its widget paints no band and stands its books on the foot.
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local w = Widget:new{ entry = e, width = e.w, height = e.h, callbacks = {} }
    eq(w._band, 0)
end)

t.test("flat_box_in_a_group_keeps_its_band_and_the_groups_tag", function()
    local ms = {}
    for i = 1, 3 do ms[i] = { filepath = "/g" .. i, title = "Vol " .. i, series_name = "Saga",
                              series_index = i, page_count = 200 } end
    local group = Boxes.prepare({ { kind = "author", label = "Moberg", books = ms } })[1]
    local p = plan({ group }, nil, { series_box_style = "flat" })
    local e
    for _, en in ipairs(p.entries) do if en.series_box then e = en end end
    assert(e, "no box entry")
    assert(e.item ~= e.book, "the box should be inside the group")
    eq(e.series_box.band_h, SS.textHeight(SS.titleSize(e.ref_w_dp)) + 4)
    local spans = spansOf(rowOf(p))
    eq(#spans, 1, "one tag, the group's")
    assert(spans[1].label ~= "Saga", "the box tagged itself inside a group")
end)

t.test("own_slipcase_box_still_has_no_tag", function()
    local Repo = require("lib/bookshelf_book_repository")
    Repo.buildBookMeta = Repo.buildBookMeta or function() return {} end
    -- The slipcase's sticker is a cover tile: not this file's business.
    local had_sw = package.loaded["lib/bookshelf_spine_widget"]
    package.loaded["lib/bookshelf_spine_widget"] = F.Widget
    local p = plan({ book("s1"), saga(4), book("s2") }, nil, { face_out = SPINE_S })
    eq(p.entries[2].series_box.style, "slipcase")
    eq(#spansOf(rowOf(p)), 0)
    p = plan({ book("s1"), saga(4), book("s2") }, nil,
        { series_box_style = "spines", face_out = SPINE_S })
    eq(#spansOf(rowOf(p)), 0)
    package.loaded["lib/bookshelf_spine_widget"] = had_sw
end)

t.test("flat_box_members_lose_a_filename_series_prefix", function()
    local ms = {
        { filepath = "/p1", title = "1 - The First One", series_name = "Saga", series_index = 1 },
        { filepath = "/p2", title = "3. Second Book", series_name = "Saga", series_index = 2,
          series_num = 5 },
        { filepath = "/p3", title = "2001: A Space Odyssey", series_name = "Saga", series_index = 3 },
    }
    local g = Boxes.geometry(Boxes.box(ms, "Saga"), flatBase(), FLAT)
    local b = inSeries(g.stack)
    eq(b[1].label, "The First One"); eq(b[1].series_num, "1")
    eq(b[2].label, "Second Book"); eq(b[2].series_num, "5", "metadata's number wins")
    eq(b[3].label, "2001: A Space Odyssey"); eq(b[3].series_num, nil)
end)

t.test("series_prefix_helper_matches_plans_rule", function()
    eq(select(1, SS.seriesPrefix("2 - Player of Games", nil)), "Player of Games")
    eq(select(2, SS.seriesPrefix("2 - Player of Games", nil)), "2")
    eq(select(2, SS.seriesPrefix("2 - Player of Games", "7")), "7")
    eq(select(1, SS.seriesPrefix("150 - Too Big", nil)), "150 - Too Big")
    eq(select(1, SS.seriesPrefix("4. ab", nil)), "4. ab", "a rest under three characters")
end)

t.test("flat_box_proxies_carry_no_open_flex", function()
    local w, box = flatBoxWidget()
    local fp = box.books[1].filepath
    eq(w:_proxy(fp).paintOpenFlat, nil)
    eq(w:_openSlot(fp).paintOpenFlat, nil)
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local loose = Widget:new{ entry = stackEntry(), width = 200, height = 120, callbacks = {} }
    eq(type(loose:_proxy("/mid").paintOpenFlat), "function", "a loose stack still flexes")
end)


-- ── Final review: top faces through the cover pipeline ──────────────────────
-- A buffer that holds pixels, for the face mapping: getPixel/setPixel, the
-- Lua scaler's nearest neighbour, and KOReader's rotatedCopy (90 turns
-- anticlockwise: R(x, y) = S(W - 1 - y, x); 270 clockwise: S(y, H - 1 - x)).
local pix_reads = 0
local function pixbuf(w, h, fill)
    local bb = { w = w, h = h, px = {}, freed = false }
    function bb:getWidth() return self.w end
    function bb:getHeight() return self.h end
    function bb:getType() return 5 end
    function bb:getPixel(x, y)
        pix_reads = pix_reads + 1
        return self.px[y * self.w + x + 1]
    end
    function bb:setPixel(x, y, c) self.px[y * self.w + x + 1] = c end
    function bb:blitFrom(src, dx, dy, sx, sy, w, h)
        for y = 0, h - 1 do for x = 0, w - 1 do
            local v = src.px and src.px[(sy + y) * src.w + sx + x + 1]
            if v and dx + x < self.w and dy + y < self.h then self.px[(dy + y) * self.w + dx + x + 1] = v end
        end end
    end
    function bb:paintRectRGB32() end
    function bb:addblitFrom() self.added = (self.added or 0) + 1 end
    function bb:lightenRect() self.relief = true end
    function bb:darkenRect() self.relief = true end
    function bb:free() self.freed = true end
    function bb:invertRect() self.inverted = true end
    function bb:scale(nw, nh)
        local out = pixbuf(nw, nh)
        for y = 0, nh - 1 do
            local sy = math.floor((y + 0.5) * self.h / nh)
            for x = 0, nw - 1 do
                local sx = math.floor((x + 0.5) * self.w / nw)
                out.px[y * nw + x + 1] = self.px[sy * self.w + sx + 1]
            end
        end
        return out
    end
    function bb:rotatedCopy(deg)
        local W, H = self.w, self.h
        local out = pixbuf(H, W)
        for y = 0, W - 1 do
            for x = 0, H - 1 do
                local sx, sy
                if deg == 270 then sx, sy = y, H - 1 - x else sx, sy = W - 1 - y, x end
                out.px[y * H + x + 1] = self.px[sy * W + sx + 1]
            end
        end
        return out
    end
    if fill then
        for y = 0, h - 1 do for x = 0, w - 1 do bb.px[y * w + x + 1] = fill(x, y) end end
    end
    return bb
end
-- A cover of 4 x 4 blocks, each its own colour: a scaled copy keeps each
-- block's colour away from the block edges.
local function blockCover(w, h)
    return pixbuf(w, h, function(x, y)
        return math.floor(x * 4 / w) + 4 * math.floor(y * 4 / h) + 1
    end)
end

-- Run fn with the cover pipeline stubbed: the shelf's cover cache (cache,
-- fp -> bb), the contrast boost (strength), BIM (bim, fp -> bb) and its
-- settled no-cover answer (absent, fp -> true). Records what was asked.
local function withPipeline(o, fn)
    local Repo = require("lib/bookshelf_book_repository")
    local saved = { scc = package.loaded["lib/bookshelf_scaled_cover_cache"],
                    ic = package.loaded["lib/bookshelf_image_contrast"],
                    scale = package.loaded["lib/bookshelf_scale"],
                    get = Repo.getCoverBB, absent = Repo.coverKnownAbsent,
                    new = package.loaded["ffi/blitbuffer"].new }
    local log = { bim = {}, absent = {}, boosted = {}, cache = {} }
    package.loaded["lib/bookshelf_scaled_cover_cache"] = {
        get = function(_, k) log.cache[#log.cache + 1] = k; return (o.cache or {})[k] end }
    local marked = {}
    package.loaded["lib/bookshelf_image_contrast"] = {
        boost = function() return o.strength or 0 end,
        derive = function(src, copy) if marked[src] then marked[copy] = true end; return copy end,
        boostImage = function(bb)
            if marked[bb] then return false end
            marked[bb] = true; log.boosted[#log.boosted + 1] = bb; return true
        end,
        markBoosted = function(bb) marked[bb] = true end,
    }
    for _, bb in pairs(o.cache or {}) do marked[bb] = true end
    package.loaded["lib/bookshelf_scale"] = { cover = function(src, w, h) return src:scale(w, h) end }
    Repo.getCoverBB = function(fp) log.bim[#log.bim + 1] = fp; return (o.bim or {})[fp] end
    Repo.coverKnownAbsent = function(fp) log.absent[#log.absent + 1] = fp; return (o.absent or {})[fp] == true end
    package.loaded["ffi/blitbuffer"].new = function(w, h) return pixbuf(w, h) end
    local ok, err = pcall(fn, log)
    package.loaded["lib/bookshelf_scaled_cover_cache"] = saved.scc
    package.loaded["lib/bookshelf_image_contrast"] = saved.ic
    package.loaded["lib/bookshelf_scale"] = saved.scale
    Repo.getCoverBB, Repo.coverKnownAbsent = saved.get, saved.absent
    package.loaded["ffi/blitbuffer"].new = saved.new
    if not ok then error(err, 0) end
end

t.test("fast_face_map_matches_coverPixel", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local L, fh = 120, 24
    for _, turn in ipairs({ 90, 270 }) do
        local cover = blockCover(80, 120)
        withPipeline({ bim = { ["/m"] = cover } }, function()
            Widget.dropFaces("/m")
            pix_reads = 0
            local out = Widget._mapFace({ filepath = "/m" }, L, fh, 80, turn, false)
            assert(out, "no face mapped, turn " .. turn)
            eq(out:getWidth(), L); eq(out:getHeight(), fh)
            local reads = pix_reads
            -- Read through the scaler and one turn, not pixel by pixel off
            -- the cover (the walk asked the cover once per face pixel).
            assert(reads < L * fh / 4, "the cover was walked pixel by pixel: " .. reads)
            -- At sample points inside each block, what coverPixel says.
            local checked = 0
            for py = 1, fh - 2, 3 do
                for px = 2, L - 3, 5 do
                    local v = (fh - py - 0.5) / fh
                    local cu, cv = FlatStack.coverPixel((px + 0.5) / L, v, turn)
                    local sx, sy = math.floor(cu * 80), math.floor(cv * 120)
                    -- Away from a block edge (two cover pixels a face pixel
                    -- spans either way), where any sampling agrees.
                    local bx, by = (cu * 4) % 1, (cv * 4) % 1
                    if bx > 0.15 and bx < 0.85 and by > 0.15 and by < 0.85 then
                        eq(out.px[py * L + px + 1], cover.px[sy * 80 + sx + 1],
                           string.format("turn %d face (%d, %d)", turn, px, py))
                        checked = checked + 1
                    end
                end
            end
            assert(checked > 20, "too few sample points: " .. checked)
            eq(cover.freed, true, "the decoded cover was not freed")
        end)
    end
end)

t.test("top_face_comes_through_the_cover_cache", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local cached = blockCover(60, 90)
    withPipeline({ cache = { ["/c"] = cached }, strength = 40 }, function(log)
        Widget.dropFaces("/c")
        local out = Widget._mapFace({ filepath = "/c" }, 90, 18, 60, 90, false)
        assert(out, "no face from the cached cover")
        eq(#log.bim, 0, "asked BIM for a cover the shelf holds")
        eq(cached.freed, false, "freed the cache's own cover")
        eq(#log.boosted, 0, "boosted an already boosted cover again")
    end)
end)

t.test("top_face_from_bim_is_boosted", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local raw = blockCover(60, 90)
    withPipeline({ bim = { ["/b"] = raw }, strength = 40 }, function(log)
        Widget.dropFaces("/b")
        local out = Widget._mapFace({ filepath = "/b" }, 90, 18, 60, 90, false)
        assert(out, "no face")
        eq(#log.bim, 1)
        eq(#log.boosted, 1, "the face skipped the contrast boost the shelf's covers get")
        assert(log.boosted[1] ~= raw or raw.freed, "boosted a buffer it then dropped")
    end)
end)

t.test("face_key_carries_the_boost", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local k0, k1
    withPipeline({ strength = 0 }, function() k0 = Widget._faceKey({ filepath = "/k" }, 90, 18, 90, false) end)
    withPipeline({ strength = 40 }, function() k1 = Widget._faceKey({ filepath = "/k" }, 90, 18, 90, false) end)
    assert(k0 ~= k1, "a boost change serves the old faces")
    eq(k1:sub(1, 3), "/k|", "dropFaces finds keys by the book's path first")
end)

t.test("coverless_face_asks_bim_once", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    -- Known absent: BIM is never asked.
    withPipeline({ absent = { ["/n"] = true } }, function(log)
        Widget.dropFaces("/n")
        eq(Widget._mapFace({ filepath = "/n" }, 90, 18, 60, 90, false), nil)
        eq(#log.bim, 0, "asked BIM for a cover it knows is not there")
    end)
    -- Asked once and found none: the next builds do not ask again, until
    -- the book's faces are dropped (its cover landed).
    withPipeline({}, function(log)
        Widget.dropFaces("/z")
        eq(Widget._mapFace({ filepath = "/z" }, 90, 18, 60, 90, false), nil)
        eq(Widget._mapFace({ filepath = "/z" }, 90, 18, 60, 90, false), nil)
        eq(#log.bim, 1, "a coverless book asked BIM again on the next build")
        Widget.dropFaces("/z")
        Widget._mapFace({ filepath = "/z" }, 90, 18, 60, 90, false)
        eq(#log.bim, 2, "dropFaces did not clear the memo")
    end)
end)


-- ── Final review: a stack's height and where runs break ─────────────────────
local function flatE(name, h, w, aspect, run)
    return { flat = true, book = { filepath = "/" .. name, title = name }, h = h, w = w,
             look = { r = 90, g = 90, b = 90, aspect = aspect or 1.5 }, run_idx = run or 1,
             item_idx = 1, label = name }
end

t.test("stack_height_counts_a_poking_lower_face", function()
    -- A long, square-ish book under a short one: its face rises above its
    -- own top higher than the short book and its face reach.
    local low, top = flatE("low", 300, 10, 1.0), flatE("top", 100, 10, 1.5)
    local st, w, h = FlatStack.shape({ low, top })
    eq(w, 300)
    eq(st.face_hs[1], math.floor(300 * SpineLayout.VIEW_SIN))
    local want = math.max(10 + st.face_hs[1], 20 + st.face_hs[2])
    eq(h, want, "the stack's height is the highest face, not the top one's")
    -- What the shadow's skyline reaches.
    local peak = 0
    for _, c in ipairs(FlatStack.shadowColumns(st, 0)) do peak = math.max(peak, c.h) end
    eq(h, peak)
    -- Books of one shape: the top face, as before.
    local _, _, h2 = FlatStack.shape({ flatE("a", 200, 10), flatE("b", 200, 12) })
    eq(h2, 22 + math.floor(math.floor(200 / 1.5) * SpineLayout.VIEW_SIN))
end)

t.test("fold_keeps_a_poking_face_under_the_limit", function()
    -- The lower book's face alone reaches the limit once a book is on it.
    local low = flatE("low", 300, 10, 1.0)
    local reach = 10 + math.floor(300 * SpineLayout.VIEW_SIN)
    local out = FlatStack.fold({ low, flatE("top", 100, 10, 1.5) }, reach)
    eq(#out, 1, "a book that fits under the lower face stays on the stack")
    out = FlatStack.fold({ low, flatE("top", 100, 10, 1.5) }, reach - 1)
    eq(#out, 2, "a stack taller than its limit")
end)

t.test("fold_breaks_a_stack_at_a_section_boundary", function()
    local function tagged(name, run, tag)
        local e = flatE(name, 200, 10, 1.5, run); e.section_label = tag; return e
    end
    local out = FlatStack.fold({ tagged("a", 1, "Fantasy"), tagged("b", 1, "Fantasy"),
                                 tagged("c", 2, "Horror") }, 10000)
    eq(#out, 2, "one stack across two sections")
    eq(#out[1].stack.books, 2); eq(#out[2].stack.books, 1)
    eq(out[2].run_idx, 2)
    -- Two groups side by side (each item its own run, with a badge).
    local g1, g2 = { books = {} }, { books = {} }
    local a, b = flatE("a", 200, 10, 1.5, 1), flatE("b", 200, 10, 1.5, 2)
    a.item, b.item = g1, g2
    eq(#FlatStack.fold({ a, b }, 10000), 2, "one stack across two groups")
    -- Untagged lone books are each a run of their own and still pile up.
    eq(#FlatStack.fold({ flatE("x", 200, 10, 1.5, 1), flatE("y", 200, 10, 1.5, 2) }, 10000), 1)
end)


t.test("taps_read_a_stack_whose_lower_face_pokes_up", function()
    -- low: 300 long, square (face 62 high), 10 thick; top: 100 long, 10
    -- thick, face 13. On a 120-high widget: low lies 110..120, top 100..110,
    -- top face 87..100, low's face ends 48..110 beside the top book.
    local low, top = flatE("low", 300, 10, 1.0), flatE("top", 100, 10, 1.5)
    local st, w, h = FlatStack.shape({ low, top })
    local e = { stack = st, book = top.book, w = w, h = h, look = top.look, label = "" }
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local got
    local wd = Widget:new{ entry = e, width = 300, height = 120,
                           callbacks = { on_book_tap = function(b) got = b end } }
    wd.dimen.x, wd.dimen.y = 0, 0
    local function tap(x, y) got = nil; wd:onTap(nil, { pos = { x = x, y = y } }); return got end
    eq(tap(150, 115), low.book, "the bottom book's spine")
    eq(tap(150, 105), top.book, "the top book's spine")
    eq(tap(150, 92), top.book, "the top face")
    eq(tap(20, 70), low.book, "the lower book's face end, above the top face")
    eq(tap(280, 60), low.book, "its right end")
    eq(tap(150, 70), nil, "the wall above the top face taken for a book")
    eq(tap(150, 50), nil, "the wall above the lower book's face ends taken for a book")
end)


-- ── Final review: selection, the box cover, the slot rect, the swing ────────
t.test("shadow_columns_can_leave_a_book_out", function()
    -- A turned book casts nothing: the columns of the others where they lie.
    -- None where only it lies; the books on it raised off the foot (by its
    -- thickness) and their heights unchanged; a middle book left out leaves
    -- the lowest on the foot.
    local function be(name, L, t_)
        return { book = { filepath = "/" .. name, title = name }, w = t_, h = L, look = F.look }
    end
    local st = { books = { be("a", 200, 20), be("b", 300, 10), be("c", 200, 10) },
                 lengths = { 200, 300, 200 }, thick = { 20, 10, 10 },
                 face_hs = { 0, 0, 0 }, face_h = 0 }
    local all = FlatStack.shadowColumns(st, 7)
    local no_a = FlatStack.shadowColumns(st, 7, nil, 1)
    eq(#no_a, 3)
    for _, c in ipairs(no_a) do eq(c.foot, 20); eq(c.raised, true) end
    eq(no_a[2].top, 3); eq(no_a[2].h, 40, "the top book's height moved")
    eq(no_a[1].x, 7); eq(no_a[1].h, 30)
    local no_b = FlatStack.shadowColumns(st, 7, nil, 2)
    eq(#no_b, 1, "a column where only the left out book lies")
    eq(no_b[1].x, 7 + 50); eq(no_b[1].w, 200); eq(no_b[1].foot, 0); eq(no_b[1].raised, nil)
    eq(no_b[1].h, 40)
    local one = { books = { be("x", 200, 20) }, lengths = { 200 }, thick = { 20 }, face_hs = { 0 }, face_h = 0 }
    eq(#FlatStack.shadowColumns(one, 0, nil, 1), 0)
    eq(#all, 3); for _, c in ipairs(all) do eq(c.foot, 0); eq(c.raised, nil) end
end)

-- turnedShadowStubs(fn): the stack's paint with every mask recorded.
local function turnedShadowStubs(fn)
    local undo = turnStubs()
    local had_sa = package.loaded["lib/bookshelf_shadow_assets"]
    local had_on = SS.shadowsEnabled
    SS.shadowsEnabled = function() return true end
    local log = {}
    local function rec(op) return function(...) log[#log + 1] = { op = op, ... } end end
    package.loaded["lib/bookshelf_shadow_assets"] = {
        get = function() return { foot = 4, cap = 5, side_w = 16, halo = 6 } end,
        drop = rec("drop"), foot = rec("foot"), top = rec("top"),
        edgeFill = rec("edgeFill"), side = rec("side") }
    local ok, err = pcall(fn, log)
    package.loaded["lib/bookshelf_shadow_assets"] = had_sa
    SS.shadowsEnabled = had_on
    undo()
    if not ok then error(err, 0) end
end

t.test("a_turned_book_casts_no_shadow", function()
    -- Turned (selected or opening), a lying book lays no shadow of its own:
    -- no drop under it, no fill, no wedge, no contact line, no halo over it.
    -- The row's recess paints the books still lying (the stack's columns
    -- replaced by theirs: none for a book alone), so where it lay and where
    -- its page block reaches the shelf is as where no book lies. Set down,
    -- the columns are the stack's own again.
    turnedShadowStubs(function(log)
        local Widget = require("lib/bookshelf_flat_stack_widget")
        local function be(name, L, t_)
            return { book = { filepath = "/" .. name, title = name }, w = t_, h = L, look = F.look }
        end
        local st = { books = { be("one", 200, 30) }, lengths = { 200 }, thick = { 30 },
                     face_hs = { 40 }, face_h = 40 }
        local e = { stack = st, book = { filepath = "/one" }, w = 200, h = 70, look = F.look }
        local cols = FlatStack.shadowColumns(st, 10)
        local w = Widget:new{ entry = e, width = 200, height = 120, callbacks = {}, room_left = 60,
                              plank = { inset = 4, face = 6, surf = 20 } }
        w:attachRecess(cols, 10)
        local bb = F.surface(400, 700)
        function bb:alphablitFrom() end
        w:paintTo(bb, 0, 400)
        local tops = 0
        for _, l in ipairs(log) do if l.op == "top" then tops = tops + 1 end end
        eq(tops, 1, "lying, its halo")
        w:_setSwung("/one", true)
        for k in pairs(log) do log[k] = nil end
        w:paintTo(bb, 0, 400)
        eq(#log, 0, "a turned book laid " .. tostring(log[1] and log[1].op))
        eq(#cols, 1); assert(cols[1].replace, "the row still paints its column")
        eq(#cols[1].replace, 0, "a book alone turned leaves no column")
        local SA = dofile("lib/bookshelf_shadow_assets.lua")
        eq(#SA.flatten(cols), 0)
        w:_setSwung("/one", false)
        eq(cols[1].replace, nil, "set down, the stack's own column")
        w:free()
    end)
    -- The bottom book of a pile: the books on it keep theirs, raised off the
    -- foot; nothing under or beside the turned one.
    turnedShadowStubs(function(log)
        local Widget = require("lib/bookshelf_flat_stack_widget")
        local e = stackEntry(24)
        local cols = FlatStack.shadowColumns(e.stack, 0)
        local w = Widget:new{ entry = e, width = 200, height = 120, callbacks = {},
                              plank = { inset = 4, face = 6, surf = 20 } }
        w:attachRecess(cols, 0)
        w:_setSwung("/bot", true)
        local bb = F.surface(400, 700)
        function bb:alphablitFrom() end
        w:paintTo(bb, 0, 400)
        for _, l in ipairs(log) do
            assert(l.op == "top", "a turned book laid " .. l.op)
        end
        local now = w:_columns()
        eq(#now, 1); eq(now[1].foot, 30, "the books on it not raised by its thickness")
        eq(now[1].raised, true); eq(now[1].top, 3); eq(now[1].h, cols[1].h, "their height moved")
        w:free()
    end)
end)

t.test("empty_space_round_a_turned_book_is_the_shelfs", function()
    -- A book turned out: a tap, hold or double tap anywhere but on a book as
    -- drawn (the wall above the pile, the halo, beside the books) falls
    -- through, so the shelf puts the book back; it never opens it. On the
    -- turned book itself, it is that book.
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local got = {}
    local cbs = { on_book_tap = function(b) got.tap = b end, on_book_hold = function(b) got.hold = b end,
                  on_book_open = function(b) got.open = b end, lift_shown = function() return true end }
    local w = Widget:new{ entry = stackEntry(24), width = 200, height = 120, callbacks = cbs,
                          selected_filepath = "/top" }
    w.dimen.x, w.dimen.y, w.dimen.w, w.dimen.h = 0, 0, 200, 120
    -- Above the turned top book (its cover's far edge is no higher than
    -- 60 - 24 = 36), in the halo just over it, and high on the wall.
    for _, y in ipairs({ 5, 20, 30 }) do
        got = {}
        eq(w:onTap(nil, { pos = { x = 100, y = y } }), false, "tap at " .. y .. " taken")
        eq(w:onHold(nil, { pos = { x = 100, y = y } }), false, "hold at " .. y .. " taken")
        eq(w:onDoubleTap(nil, { pos = { x = 100, y = y } }), false, "double tap at " .. y .. " opened it")
        eq(got.tap, nil); eq(got.hold, nil); eq(got.open, nil)
    end
    -- On its spine it is the turned book; on the book under it, that one.
    local pose = w:_poseOf(3)
    got = {}
    eq(w:onTap(nil, { pos = { x = 150, y = 60 + math.ceil(pose.frontAt(150 - pose.dx) or 0) + 3 } }), true)
    eq(got.tap and got.tap.filepath, "/top")
    w:onTap(nil, { pos = { x = 100, y = 100 } })
    eq(got.tap and got.tap.filepath, "/bot")
    -- Beside a shorter book (a stack of a long and a short one): the wall
    -- there is empty.
    local function be(name, L, t_)
        return { book = { filepath = "/" .. name, title = name }, w = t_, h = L, look = F.look }
    end
    local st = { books = { be("long", 300, 20), be("short", 100, 20) },
                 lengths = { 300, 100 }, thick = { 20, 20 }, face_hs = { 10, 10 }, face_h = 10 }
    local s2 = Widget:new{ entry = { stack = st, book = { filepath = "/short" }, w = 300, h = 50, look = F.look },
                           width = 300, height = 120, callbacks = cbs }
    s2.dimen.x, s2.dimen.y = 0, 0
    got = {}
    eq(s2:onTap(nil, { pos = { x = 20, y = 85 } }), false, "the wall beside the short book taken")
    eq(got.tap, nil)
end)
t.test("box_cover_resolved_once_per_widget", function()
    local saved = package.loaded["lib/bookshelf_image_source"]
    local asked = 0
    package.loaded["lib/bookshelf_image_source"] = {
        resolveStackImage = function() asked = asked + 1; return nil end,
        loadImage = function() return nil end }
    local Repo = require("lib/bookshelf_book_repository")
    local had = Repo.getCoverBB
    Repo.getCoverBB = function() return nil end
    local real_face = SS.renderSpineFace
    SS.renderSpineFace = function(entry) return faceSurface(entry), true end
    local ok, err = pcall(function()
        local w, _box, g = flatBoxWidget()
        local bb = F.surface(g.w, g.h + 40)
        w:paintTo(bb, 0, 0)
        F.night = true
        w:paintTo(bb, 0, 0)   -- night: the spines are made again
        F.night = false
        w:paintTo(bb, 0, 0)
        eq(asked, 1, "the series image was looked up on every build")
        w:free()
    end)
    F.night = false
    SS.renderSpineFace = real_face
    Repo.getCoverBB = had
    package.loaded["lib/bookshelf_image_source"] = saved
    if not ok then error(err, 0) end
end)

t.test("slot_rect_registry_fallback_takes_only_stack_stand_ins", function()
    local src = F.source("lib/bookshelf_widget.lua")
    local args, code = src:match("\nfunction BookshelfWidget:_shelfSlotRect%((.-)%)\n(.-)\nend\n")
    local fn = assert(load("return function(self, " .. args .. ")\n" .. code .. "\nend"))()
    local function geom(x, y, w, h)
        return { x = x, y = y, w = w, h = h,
                 copy = function(g) return geom(g.x, g.y, g.w, g.h) end }
    end
    -- A spine slot the walk did not find (not painted where the tree says)
    -- is not answered from the registry.
    local row = { _slots_by_fp = {
        ["/spine"] = { entry = {}, dimen = geom(10, 20, 30, 50) },
        ["/low"]   = { dimen = geom(40, 20, 114, 50) } } }
    local bw = { _shelf_dims = { n_shelves = 1, shelf_top_idx = 1 }, _inner_vgroup = { row } }
    eq(fn(bw, "/spine"), nil, "a spine slot answered from the registry")
    eq(fn(bw, "/low").w, 114)
end)

-- ── The swing's shadows: shared fixtures ────────────────────────────────────
-- Stubs that record what the stack paints: renderSpineFace (each spine
-- tagged with its book), no covers, Wallpaper.shadeRect, the shadow masks
-- (the real module's paintRow, with get/top/side/foot/drop recorded), and
-- scratch buffers tagged with the paint that made them.
local function withShadowStubs(fn)
    local Repo = require("lib/bookshelf_book_repository")
    local had_cover = Repo.getCoverBB
    Repo.getCoverBB = function() return nil end
    local real_face = SS.renderSpineFace
    SS.renderSpineFace = function(entry)
        local s_ = faceSurface(entry); s_.fp = entry.book.filepath
        return s_, true
    end
    local had_wp = package.loaded["lib/bookshelf_wallpaper"]
    local rec = { shades = {}, tops = {}, paint_no = 0 }
    package.loaded["lib/bookshelf_wallpaper"] = { shadeRect = function(_, x, y, w, h, k)
        rec.shades[#rec.shades + 1] = { x = x, y = y, w = w, h = h, k = k }
        return true
    end }
    local SA = require("lib/bookshelf_shadow_assets")
    local had = { get = SA.get, top = SA.top, side = SA.side, foot = SA.foot, drop = SA.drop }
    SA.get = function() return { halo = 6, cap = 5, foot = 4, side_w = 16 } end
    SA.top = function(_, _a, x, w, book_top) rec.tops[#rec.tops + 1] = { x = x, w = w, top = book_top } end
    SA.side = function() end
    SA.foot = function() end
    SA.drop = function() end
    local BBm = package.loaded["ffi/blitbuffer"]
    local had_new = BBm.new
    BBm.new = function(sw, sh)
        local sb = F.surface(sw, sh)
        sb.paint_no = rec.paint_no
        local blit = sb.blitFrom
        function sb:blitFrom(src, bx, by, sx, sy, rw, rh)
            self.read = { x = sx, y = sy, w = rw, h = rh }
            return blit(self, src, bx, by, sx, sy, rw, rh)
        end
        return sb
    end
    local Screen = require("device").screen
    local had_bb = Screen.bb
    function rec.surface()
        local bb = F.surface(5000, 1000)
        function bb:alphablitFrom() end
        return bb
    end
    local ok, err = pcall(fn, rec)
    Screen.bb = had_bb
    BBm.new = had_new
    for k, v in pairs(had) do SA[k] = v end
    package.loaded["lib/bookshelf_wallpaper"] = had_wp
    SS.renderSpineFace = real_face
    Repo.getCoverBB = had_cover
    if not ok then error(err, 0) end
end

-- The review's stack: a longer bottom book whose ends stand as high as the
-- short top book (20 + 40 = 10 + 30 + 20... both 60 over the foot).
local function evenStack()
    local function be(name, L, t_)
        return { book = { filepath = "/" .. name, title = name }, w = t_, h = L, look = F.look }
    end
    return { stack = { books = { be("low", 300, 20), be("high", 200, 10) },
                       lengths = { 300, 200 }, thick = { 20, 10 }, face_hs = { 40, 30 },
                       depths = { 200, 150 }, top_d = 150, face_h = 30 },
             book = { filepath = "/high" }, w = 300, h = 70, look = F.look }
end

t.test("columns_are_tagged_and_kept_apart_per_top_book", function()
    local cols = FlatStack.shadowColumns(evenStack().stack, 0)
    eq(#cols, 3, "steps under different books merged at one height")
    eq(cols[1].top, 1); eq(cols[2].top, 2); eq(cols[3].top, 1)
    for _, c in ipairs(cols) do eq(c.h, 60) end
    eq(cols[1].w, 50); eq(cols[2].w, 200); eq(cols[3].w, 50)
    -- One book over the lot: one column.
    local one = FlatStack.shadowColumns(stackEntry().stack, 10)
    eq(#one, 1); eq(one[1].top, 3); eq(one[1].x, 10)
end)

t.test("the_row_and_the_stack_paint_each_halo_once", function()
    -- Through rowWidget: the row's recess paints the halo over the spines,
    -- the stack paints the halo over its own columns, once each; turned, the
    -- book has none (the books still lying keep theirs); the proxies' dimen
    -- reaches out as far as it turns.
    rowStubs()
    withShadowStubs(function(rec)
        local Widget = require("lib/bookshelf_flat_stack_widget")
        local items = { book("s1"), book("a", 200), book("b", 300), book("s2") }
        local p = plan(items, flatSet("a", "b"))
        local real_new, tile = Widget.new, nil
        Widget.new = function(cls, o)
            local w = real_new(cls, o)
            if o and o.entry == p.entries[2] then tile = w end
            return w
        end
        local ok, row = pcall(SS.rowWidget, { plan = p, row = p.rows[1], width = 4000,
                                              height = 300, gap = 4, callbacks = {} })
        Widget.new = real_new
        if not ok then error(row, 0) end
        assert(tile, "no stack widget")
        local recess = row[2]
        assert(recess and recess.paintTo, "no recess in the row")
        local x0 = tile._recess_x0
        local function paint()
            rec.tops = {}
            local bb = rec.surface()
            recess:paintTo(bb, 0, 0)
            tile:paintTo(bb, x0, 0)
            return rec.tops
        end
        local cols = FlatStack.shadowColumns(p.entries[2].stack, 0)
        local by, before = {}, {}
        for _, t_ in ipairs(paint()) do
            by[t_.x] = (by[t_.x] or 0) + 1
            before[t_.x .. ":" .. t_.w .. ":" .. t_.top] = true
        end
        for _, c in ipairs(cols) do
            eq(by[x0 + c.x], 1, "a stack column's halo painted " .. tostring(by[x0 + c.x]) .. " times")
        end
        -- Turn the top book: the halo over the one under it only.
        local reg = row._slots_by_fp
        local st = p.entries[2].stack
        local top_fp = st.books[#st.books].book.filepath
        eq(reg[top_fp]:_setLifted(true), true)
        local rest = FlatStack.shadowColumns(st, 0, nil, #st.books)
        by = {}
        for _, t_ in ipairs(paint()) do
            assert(t_.x >= x0 or before[t_.x .. ":" .. t_.w .. ":" .. t_.top],
                   "a halo out past the stack's left")
            by[t_.x] = (by[t_.x] or 0) + 1
        end
        for _, c in ipairs(rest) do
            eq(by[x0 + c.x], 1, "the book under it lost its halo")
            eq(c.h, st.thick[1] + (st.face_hs and st.face_hs[1] or 0), "not at the lower book's top")
        end
        local px = reg[top_fp]
        assert(px.dimen.w > tile.width and px.dimen.x < x0, "the refresh does not reach out to the left")
        reg[top_fp]:_setLifted(false)
    end)
end)

t.test("the_refresh_reaches_a_turned_book", function()
    -- The proxies' dimen: the stack, out to the left as far as any of its
    -- books turns, down past the bottom book's turned left end and shadow.
    rowStubs()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local items = { book("s1"), book("a", 200), book("b", 300), book("s2") }
    local p = plan(items, flatSet("a", "b"))
    local real_new, made = Widget.new, nil
    Widget.new = function(cls, o)
        local w = real_new(cls, o)
        if o and o.entry == p.entries[2] then made = w end
        return w
    end
    local ok, row = pcall(SS.rowWidget, { plan = p, row = p.rows[1], width = 4000, height = 300,
                                          gap = 4, callbacks = {}, selected_filepath = "/a" })
    Widget.new = real_new
    if not ok then error(row, 0) end
    assert(made, "no stack widget")
    eq(made:swungFilepath(), "/a")
    local pose = made:_poseOf(1)
    local px = row._slots_by_fp["/a"]
    assert(px.dimen.h >= made.height + pose.drop(0), "the refresh stops above its turned left end")
    assert(px.dimen.w >= made.width - math.floor(pose.xl), "the refresh stops short of its page block")
end)

t.test("no_stack_halo_when_the_row_paints_banded_shadows", function()
    -- spine_shadow_assets off: the row's banded painter draws every halo
    -- (it does not read no_halo), so the stack draws none of its own.
    withShadowStubs(function(rec)
        local Widget = require("lib/bookshelf_flat_stack_widget")
        local e = stackEntry()
        local w = Widget:new{ entry = e, width = 200, height = 120, callbacks = {} }
        w:attachRecess(FlatStack.shadowColumns(e.stack, 0), 0)
        local had = SS.shadowAssets
        SS.shadowAssets = function() return false end
        rec.tops = {}
        local ok, err = pcall(function() w:paintTo(rec.surface(), 0, 400) end)
        SS.shadowAssets = had
        if not ok then error(err, 0) end
        eq(#rec.tops, 0, "a second halo over the banded one")
        w:free()
    end)
end)

t.test("pockets_fill_the_wall_under_an_overhang", function()
    -- The wall beside a shorter book under a longer one: the wedge's edge
    -- column across the strip, standing on the overhang's corner, over the
    -- shorter book's rows; following the overhang's corner when it swings.
    withShadowStubs(function(rec)
        local SA = require("lib/bookshelf_shadow_assets")
        local fills = {}
        local had = SA.edgeFill
        SA.edgeFill = function(_, _a, x0, x1, top, floor, y0, y1)
            fills[#fills + 1] = { x0 = x0, x1 = x1, top = top, floor = floor, y0 = y0, y1 = y1 }
        end
        local ok, err = pcall(function()
            local Widget = require("lib/bookshelf_flat_stack_widget")
            local e = evenStack()   -- 300 (20 thick) under 200: no pocket
            local function be(name, L, t_)
                return { book = { filepath = "/" .. name, title = name }, w = t_, h = L, look = F.look }
            end
            -- A short book under a long one under a short one.
            local st = { books = { be("a", 200, 20), be("b", 300, 20), be("c", 200, 10) },
                         lengths = { 200, 300, 200 }, thick = { 20, 20, 10 },
                         face_hs = { 30, 40, 30 }, face_h = 30 }
            e = { stack = st, book = { filepath = "/c" }, w = 300, h = 80, look = F.look }
            local cols = FlatStack.shadowColumns(st, 0)
            local w = Widget:new{ entry = e, width = 300, height = 120, callbacks = {},
                                  plank = { inset = 4, face = 5, surf = 20 } }
            w:attachRecess(cols, 0)
            w:paintTo(rec.surface(), 0, 400)
            eq(#fills, 2, "a fill each side of the short bottom book")
            -- The long book's corner: 20 + 20 + its face 40 = 80 over the foot.
            for _, f in ipairs(fills) do
                eq(f.top, 520 - 80, "not standing on the overhang's corner")
                eq(f.y0, 500); eq(f.y1, 520, "not over the short book's rows")
            end
            eq(fills[1].x0, 0); eq(fills[1].x1, 50); eq(fills[2].x0, 250); eq(fills[2].x1, 300)
            -- The long book turned: it casts nothing, so no pocket under it.
            fills = {}
            w:_setSwung("/b", true)
            w:paintTo(rec.surface(), 0, 400)
            eq(#fills, 0, "a turned book's overhang still shades the wall")
            w:_setSwung("/b", false)
            w:paintTo(rec.surface(), 0, 400)
            eq(#fills, 2, "set down, the pockets are back")
            w:free()
        end)
        SA.edgeFill = had
        if not ok then error(err, 0) end
    end)
end)

t.test("the_row_hands_a_stack_its_room", function()
    -- rowWidget tells each stack the empty row beside it (stackRoom): the
    -- gaps to its neighbours, less an ornament standing in one; the widget's
    -- turned books keep inside it.
    rowStubs()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local items = { book("s1"), book("a", 200), book("b", 300), book("s2") }
    local p = plan(items, flatSet("a", "b"))
    local real_new, made = Widget.new, nil
    Widget.new = function(cls, o)
        local w = real_new(cls, o)
        if o and o.entry == p.entries[2] then made = w end
        return w
    end
    local ok, err = pcall(SS.rowWidget, { plan = p, row = p.rows[1], width = 4000, height = 300,
                                          gap = 4, callbacks = {} })
    Widget.new = real_new
    if not ok then error(err, 0) end
    eq(made.room_left, p.entries[2].gap_before, "the gap before the stack")
    eq(made.room_right, p.entries[3].gap_before, "the gap after it")
    for i = 1, #p.entries[2].stack.books do
        for _, deg in ipairs({ FlatStack.TURN_DEG }) do
            local P = made:_poseOf(i, deg)
            local x = made:_layout().books[i].x
            assert(x + P.dx + P.xl >= -made.room_left - 0.001, "book " .. i .. " past the left neighbour")
            assert(x + P.dx + P.L <= made.width + made.room_right, "book " .. i .. " past the right neighbour")
        end
    end
    -- An ornament in the gap: only the room either side of it.
    local e = { gap_before = 40, ornament = { w = 20 } }
    eq(SS.stackRoom({ plan = { entries = { {}, e } }, row = { first = 1, last = 2 }, gap = 4, height = 300 },
                    2, "left", 0, 0, nil, 0, 10), 10)
end)

t.test("taps_find_the_turned_book", function()
    -- bookAt reads a turned book where its faces are drawn: its spine lower
    -- at the left, over the top of the one below; its cover between it and
    -- the book above; its page block out past the stack's left. The book
    -- below keeps its right end; the book above stays over it.
    local st = { lengths = { 200, 200, 200 }, thick = { 30, 20, 10 },
                 face_hs = { 8, 8, 8 }, face_h = 8 }
    -- From the top face's far edge: top 0..8 face, 8..18 top, 18..38 mid,
    -- 38..68 bottom. The middle book turned.
    local P = FlatStack.turnPose(200, 20, 8 / SpineLayout.VIEW_SIN, 20)
    local turned = { [2] = P }
    local dl = P.drop(P.X0 / P.c + 1)
    eq(FlatStack.bookAt(st, 18 + dl + 21, 12, 200, nil, turned), 1, "the bottom book under its spine, left")
    eq(FlatStack.bookAt(st, 18 + dl + 19, 12, 200, nil, turned), 2, "its spine at the left, lower")
    eq(FlatStack.bookAt(st, 40, 195, 200, nil, turned), 1, "the bottom book's right end")
    eq(FlatStack.bookAt(st, 20, 195, 200, nil, turned), 2, "its right end where it lies")
    eq(FlatStack.bookAt(st, 12, 100, 200, nil, turned), 3, "the book above stays over it")
    local z = (P.X0 - (-1)) / P.s
    eq(FlatStack.bookAt(st, 18 + P.endTop(z) + 5, -1, 200, nil, turned), 2, "its page block past the left")
    -- The widget passes its turn; past the stack's box only the turned book
    -- answers, anything else falls through.
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local got
    local w = Widget:new{ entry = stackEntry(), width = 200, height = 120,
                          callbacks = { on_book_tap = function(b) got = b end },
                          selected_filepath = "/mid" }
    w.dimen.x, w.dimen.y, w.dimen.w, w.dimen.h = 100, 0, 200, 120
    eq(w.ges_events.Tap[1].range(), w._reach, "the turned stack does not answer past its box")
    got = nil
    eq(w:onTap(nil, { pos = { x = 100 - 60, y = 10 } }), false, "the wall past the stack taken")
    eq(got, nil)
    w:_setSwung("/mid", false)
    eq(w.ges_events.Tap[1].range(), w.dimen)
end)

t.test("pockets: the wall under an overhang, cut out of the skyline and left bare", function()
    local FlatStack = require("lib/bookshelf_flat_stack")
    -- Bottom 192 under a 200 book (4 px a side), the top 196 within it.
    local st = { lengths = { 192, 200, 196 }, thick = { 10, 10, 10 } }
    local got = FlatStack.pockets(st, 200)
    eq(#got, 2, "only the bottom book falls short of what is over it")
    eq(got[1].i, 1); eq(got[1].x, 0); eq(got[1].w, 4)
    eq(got[2].i, 1); eq(got[2].x, 196); eq(got[2].w, 4)
    -- Every pocket lies in the cut-out columns' extent, none under a book.
    local cols = FlatStack.shadowColumns(st, 0)
    local spans = FlatStack.bookSpans(st, 200)
    for _, p in ipairs(got) do
        eq(p.x >= cols[1].x and p.x + p.w <= cols[#cols].x + cols[#cols].w, true)
        eq(p.x + p.w <= spans[p.i].x or p.x >= spans[p.i].x + spans[p.i].w, true)
    end
    -- A spine painted short of its length leaves its own ends open, even on top.
    local short = FlatStack.pockets(st, 200, { [3] = 194 })
    local top = {}
    for _, p in ipairs(short) do if p.i == 3 then top[#top + 1] = p end end
    eq(#top, 2); eq(top[1].x, 2); eq(top[1].w, 1); eq(top[2].x, 197); eq(top[2].w, 1)
    -- Wider than the pile (a widget wider than its longest book): the books
    -- and the pockets are centred together, the pocket still flush to the book.
    local wide = FlatStack.pockets(st, 210)
    local wspans = FlatStack.bookSpans(st, 210)
    eq(#wide, 2)
    eq(wide[1].x, 5); eq(wide[1].w, 4); eq(wide[1].x + wide[1].w, wspans[1].x)
    eq(wide[2].x, wspans[1].x + wspans[1].w); eq(wide[2].w, 4)
    -- A pile of equal lengths has no pocket.
    eq(#FlatStack.pockets({ lengths = { 200, 200 }, thick = { 10, 10 } }, 200), 0)
    eq(#FlatStack.pockets({ lengths = {}, thick = {} }, 0), 0)
end)

-- ── A flat box of a series with no pictures of its own (a server's) ────────
local function remoteSaga(n, name, cover_of)
    local ms = {}
    for i = 1, n do
        ms[i] = { filepath = "fake://vol/" .. (name or "Saga") .. "/" .. i,
                  title = (name or "Saga") .. ", Volume " .. i, display_title = (name or "Saga") .. ", Volume " .. i,
                  series_name = name or "Saga", series_num = tostring(i), series_index = i,
                  page_count = 180, cover_image_path = cover_of and cover_of(i) or nil }
    end
    return ms
end

t.test("flat_box_members_drop_the_series_name", function()
    local ms = remoteSaga(3)
    ms[3].title, ms[3].display_title = "Sagas, Volume 3", "Sagas, Volume 3"
    ms[4] = { filepath = "/s4", title = "Saga, ", series_name = "Saga", series_index = 4, page_count = 100 }
    local g = Boxes.geometry(Boxes.box(ms, "Saga"), flatBase(), FLAT)
    local b = inSeries(g.stack)
    eq(b[1].label, "Volume 1", "the box names the series already")
    eq(b[2].label, "Volume 2")
    eq(b[3].label, "Sagas, Volume 3", "only its own series name and the comma")
    eq(b[4].label, "Saga, ", "nothing after the name: the whole title")
    eq(Boxes.memberTitle({ title = "Saga, Chapter 9: Pudding", series_name = "Saga" }), "Chapter 9: Pudding")
    eq(Boxes.memberTitle({ title = "Saga, Chapter 9", series = "Saga" }), "Chapter 9")
    eq(Boxes.memberTitle({ title = "Saga, Chapter 9" }), "Saga, Chapter 9")
end)

t.test("flat_box_top_face_is_the_first_members_cover_then_the_boxs", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local saved = package.loaded["lib/bookshelf_image_source"]
    package.loaded["lib/bookshelf_image_source"] = {
        resolveStackImage = function() return nil end, loadImage = function() return nil end }
    local ok, err = pcall(function()
        local function faceOf(box)
            local g = Boxes.geometry(box, flatBase(), FLAT)
            local e = { book = box, item = box, series_box = g, w = g.w, h = g.h, look = F.look, label = "" }
            local w = Widget:new{ entry = e, width = g.w, height = g.h + 40, callbacks = {} }
            local f = w:_boxFace()
            w:free()
            return f
        end
        -- Its first member's (the top book's) picture, not only its path.
        local box = Boxes.box(remoteSaga(3, "Saga", function(i) return "/covers/v" .. i .. ".jpg" end), "Saga")
        box.cover_image_path = "/covers/title.jpg"
        eq(faceOf(box).cover_image_path, "/covers/v1.jpg")
        eq(faceOf(box).filepath, box.books[1].filepath)
        -- Members with no pictures: the box's own cover (a server's title cover).
        local box2 = Boxes.box(remoteSaga(3, "Saga"), "Saga")
        box2.cover_image_path = "/covers/title.jpg"
        eq(faceOf(box2).cover_image_path, "/covers/title.jpg")
        eq(faceOf(Boxes.box(remoteSaga(3, "Saga"), "Saga")).cover_image_path, nil)
    end)
    package.loaded["lib/bookshelf_image_source"] = saved
    if not ok then error(err, 0) end
end)

t.test("remote_face_never_asks_bim", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local Sources = require("lib/bookshelf_sources")
    local had = Sources.isRemotePath
    Sources.isRemotePath = function(fp) return type(fp) == "string" and fp:find("^fake://") ~= nil end
    local ok, err = pcall(function()
        withPipeline({}, function(log)
            Widget.dropFaces("fake://vol/Saga/1")
            eq(Widget._mapFace({ filepath = "fake://vol/Saga/1" }, 90, 18, 60, 90, false), nil)
            eq(#log.bim, 0, "asked BIM about a path that is no file")
            eq(#log.absent, 0)
        end)
    end)
    Sources.isRemotePath = had
    if not ok then error(err, 0) end
end)

local function lumaOf(l) return 0.299 * l.r + 0.587 * l.g + 0.114 * l.b end
local function hueOf(l)
    local mx, mn = math.max(l.r, l.g, l.b), math.min(l.r, l.g, l.b)
    if mx == mn then return nil end
    local d = mx - mn
    local h
    if mx == l.r then h = ((l.g - l.b) / d) % 6
    elseif mx == l.g then h = (l.b - l.r) / d + 2
    else h = (l.r - l.g) / d + 4 end
    return h * 60
end

t.test("series_look_varies_by_volume_within_one_hue", function()
    local a1, a2 = SS.seriesLook("Uma Musume", 1), SS.seriesLook("Uma Musume", 2)
    local b1 = SS.seriesLook("Veil", 1)
    eq(SS.seriesLook("Uma Musume", 1).r, a1.r, "the same each time")
    eq(a1.sampled, false)
    for i = 1, 8 do
        local x, y = SS.seriesLook("Uma Musume", i), SS.seriesLook("Uma Musume", i + 1)
        assert(math.abs(lumaOf(x) - lumaOf(y)) >= 20,
            "neighbours " .. i .. "/" .. (i + 1) .. " too close for an e-ink panel's greys")
        assert(lumaOf(x) <= 112, "light lettering must read on volume " .. i)
        local hx, hy = hueOf(x), hueOf(y)
        local dh = math.abs(hx - hy); if dh > 180 then dh = 360 - dh end
        assert(dh < 12, "volume " .. i .. " left the series' hue")
    end
    local ha, hb = hueOf(a1), hueOf(b1)
    local dh = math.abs(ha - hb); if dh > 180 then dh = 360 - dh end
    assert(dh > 12 or math.abs(lumaOf(a1) - lumaOf(b1)) > 6, "two series came out alike")
    assert(a2.r ~= a1.r or a2.g ~= a1.g, "two volumes alike")
end)

t.test("flat_box_members_sharing_a_cover_take_the_series_looks", function()
    -- A server's shelf hands every member its title's one cover: sampling
    -- it gave every spine the same grey.
    local ms = remoteSaga(4, "Saga", function() return "/covers/title.jpg" end)
    local box = Boxes.box(ms, "Saga")
    box.cover_image_path = "/covers/title.jpg"
    local g = Boxes.geometry(box, flatBase(), FLAT)
    for i, e in ipairs(inSeries(g.stack)) do
        local want = SS.seriesLook("Saga", i)
        eq(e.look.r, want.r, "member " .. i); eq(e.look.g, want.g); eq(e.look.b, want.b)
    end
end)

t.test("flat_box_members_with_their_own_covers_keep_their_sampled_looks", function()
    local real = SS.shownLook
    SS.shownLook = function(b)
        local n = tonumber(b.cover_image_path and b.cover_image_path:match("(%d+)%.jpg$"))
        if n then return { r = 10 * n, g = 20, b = 30, sampled = true, aspect = 1.4 } end
        if b.filepath:find("^/saga") then return { r = 77, g = 66, b = 55, sampled = true } end
        return real(b)
    end
    local ok, err = pcall(function()
        local ms = remoteSaga(3, "Saga", function(i) return "/covers/v" .. i .. ".jpg" end)
        local g = Boxes.geometry(Boxes.box(ms, "Saga"), flatBase(), FLAT)
        for i, e in ipairs(inSeries(g.stack)) do eq(e.look.r, 10 * i, "member " .. i .. " lost its cover's color") end
        -- Local books keep what their covers give, as loose spines do.
        local g2 = Boxes.geometry(saga(2), flatBase(), FLAT)
        eq(g2.stack.books[1].look.r, 77)
        eq(g2.stack.books[2].look.r, 77)
    end)
    SS.shownLook = real
    if not ok then error(err, 0) end
end)

t.test("flat_box_coverless_members_take_the_series_looks", function()
    local ms = remoteSaga(3, "Veil")
    local g = Boxes.geometry(Boxes.box(ms, "Veil"), flatBase(), FLAT)
    eq(inSeries(g.stack)[2].look.r, SS.seriesLook("Veil", 2).r)
end)

-- ── The box's cover across the pile's front ────────────────────────────────
t.test("front_art_fills_the_pile_front_turned_and_kept", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    withPipeline({ cache = { ["/art"] = blockCover(60, 90) } }, function(log)
        Widget.dropFaces("/art")
        local a = Widget._frontArt({ filepath = "/art" }, 200, 40, 90, false)
        assert(a, "no art from a cover on the device")
        eq(a:getWidth(), 200); eq(a:getHeight(), 40)
        local asked = #log.cache
        eq(Widget._frontArt({ filepath = "/art" }, 200, 40, 90, false), a, "scaled again for the same pile")
        eq(#log.cache, asked, "looked the cover up again for the same pile")
        assert(Widget._frontArt({ filepath = "/art" }, 210, 40, 90, false) ~= a, "another pile size, the old art")
        -- No cover on the device: none, and the books keep their looks.
        eq(Widget._frontArt({ filepath = "/none" }, 200, 40, 90, false), nil)
    end)
end)

local function withArtStubs(fn)
    local saved = { slot = SS._SpineBookSlot, look = SS.lookFromRegion, face = SS.renderSpineFace,
                    top = SS.renderSpineTop }
    local renders, faces = {}, 0
    local Slot = {}
    Slot.__index = Slot
    function Slot:new(o) return setmetatable(o, Slot) end
    function Slot:_renderInto() renders[#renders + 1] = { body = self.entry.body, marks = self.entry.marks } end
    SS._SpineBookSlot = Slot
    SS.lookFromRegion = function() return { r = 1, g = 2, b = 3, sampled = true } end
    SS.renderSpineFace = function(entry) faces = faces + 1; return faceSurface(entry), true end
    SS.renderSpineTop = function() return nil end
    local ok, err = pcall(fn, renders, function() return faces end)
    SS._SpineBookSlot, SS.lookFromRegion, SS.renderSpineFace, SS.renderSpineTop =
        saved.slot, saved.look, saved.face, saved.top
    if not ok then error(err, 0) end
end

t.test("flat_box_pile_wears_the_box_cover", function()
    local saved = package.loaded["lib/bookshelf_image_source"]
    package.loaded["lib/bookshelf_image_source"] = {
        resolveStackImage = function() return nil end, loadImage = function() return nil end }
    local ok, err = pcall(function()
        local box = saga(4)
        local g = Boxes.geometry(box, flatBase(), FLAT)
        withPipeline({ cache = { [box.books[1].filepath] = blockCover(60, 90) } }, function()
            require("lib/bookshelf_flat_stack_widget").dropFaces(box.books[1].filepath)
            withArtStubs(function(renders, faces)
                local e = { book = box, item = box, series_box = g, w = g.w, h = g.h, look = F.look, label = "" }
                local w = require("lib/bookshelf_flat_stack_widget"):new{ entry = e, width = g.w,
                    height = g.h + 40, callbacks = {} }
                local built = w:_build(false, false, {}, "")
                eq(built.art, true, "the pile did not take the box's cover")
                eq(faces(), 0, "a book painted its plain face over the art")
                eq(#renders, 2 * #built.books, "each book: its body, then its lettering")
                eq(renders[1].marks, false); eq(renders[2].body, false)
                for i, rec in ipairs(built.books) do
                    assert(rec.bb, "book " .. i .. " has no face")
                    eq(rec.look.r, 1, "book " .. i .. " kept a look that does not match the art")
                    eq(rec.bb.relief, true, "book " .. i .. " lost its shape under the art")
                end
                w:free()
            end)
        end)
        -- Not on the device yet: plain faces, the series' looks.
        withPipeline({ absent = { [box.books[1].filepath] = true } }, function()
            require("lib/bookshelf_flat_stack_widget").dropFaces(box.books[1].filepath)
            withArtStubs(function(renders, faces)
                local e = { book = box, item = box, series_box = g, w = g.w, h = g.h, look = F.look, label = "" }
                local w = require("lib/bookshelf_flat_stack_widget"):new{ entry = e, width = g.w,
                    height = g.h + 40, callbacks = {} }
                local built = w:_build(false, false, {}, "")
                eq(built.art, nil)
                eq(#renders, 0)
                eq(faces(), #built.books)
                w:free()
            end)
        end)
    end)
    package.loaded["lib/bookshelf_image_source"] = saved
    if not ok then error(err, 0) end
end)

t.test("art_face_relief_keeps_books_apart", function()
    local Widget = require("lib/bookshelf_flat_stack_widget")
    local function fake(w, h)
        local log = { lit = {}, shade = {}, rects = {} }
        local bb = { log = log }
        function bb:getWidth() return w end
        function bb:getHeight() return h end
        function bb:lightenRect(x, y, ww, hh, by) log.lit[#log.lit + 1] = { y = y, by = by } end
        function bb:darkenRect(x, y, ww, hh, by) log.shade[#log.shade + 1] = { y = y, by = by } end
        function bb:paintRectRGB32(x, y, ww, hh, c) log.rects[#log.rects + 1] = { x = x, y = y, w = ww, h = hh, c = c } end
        return bb
    end
    local bb = fake(200, 20)
    Widget._relief(bb, false)
    local L = bb.log
    assert(#L.lit > 0 and #L.shade > 0, "no relief")
    for _, r in ipairs(L.lit) do assert(r.y < 10, "light below the middle") end
    for _, r in ipairs(L.shade) do assert(r.y >= 10, "shade above the middle") end
    assert(L.lit[1].by > L.lit[#L.lit].by, "the light does not fade down the spine")
    assert(L.shade[1].by > L.shade[#L.shade].by, "the shade does not fade up from the foot")
    -- The outline: full ink, all four sides.
    local sides = {}
    for _, r in ipairs(L.rects) do
        if r.h == 1 and r.y == 0 then sides.top = r end
        if r.h == 1 and r.y == 19 then sides.bottom = r end
        if r.w == 1 and r.x == 0 then sides.left = r end
        if r.w == 1 and r.x == 199 then sides.right = r end
    end
    assert(sides.top and sides.bottom and sides.left and sides.right, "an edge left open")
    -- Night: the stored picture is inverted, so the passes swap.
    local nb = fake(200, 20)
    Widget._relief(nb, true)
    for _, r in ipairs(nb.log.shade) do assert(r.y < 10, "night light pass not swapped") end
    -- A paperback's spine is flat: the outline, one faint line each side, at
    -- the binding skin's share of the shading (as a standing paperback).
    local pb = fake(200, 20)
    Widget._relief(pb, false, "paperback")
    local skin = require("lib/bookshelf_book_binding").skin("paperback")
    eq(#pb.log.lit, 1); eq(#pb.log.shade, 1)
    assert(math.abs(pb.log.lit[1].by - L.lit[1].by * skin.shade) < 1e-9, "not the skin's share")
    assert(pb.log.shade[1].by < L.shade[1].by)
    eq(#pb.log.rects, #L.rects, "a paperback lost its outline")
    -- Hardcover is the default.
    local hb = fake(200, 20)
    Widget._relief(hb, false, "hardcover")
    eq(#hb.log.lit, #L.lit)
end)

t.test("loose_stack_books_take_their_bindings_relief", function()
    local real_face, real_top = SS.renderSpineFace, SS.renderSpineTop
    local made = {}
    SS.renderSpineFace = function(entry)
        local f = faceSurface(entry)
        f.rotatedCopy = function(self)
            local o = { w = self.h, h = self.w, lit = 0, shade = 0, rects = {} }
            function o:getWidth() return self.w end
            function o:getHeight() return self.h end
            function o:lightenRect() self.lit = self.lit + 1 end
            function o:darkenRect() self.shade = self.shade + 1 end
            function o:paintRectRGB32(x, y, w, h) self.rects[#self.rects + 1] = { x, y, w, h } end
            function o:free() end
            made[#made + 1] = o
            return o
        end
        return f, true
    end
    SS.renderSpineTop = function() return nil end
    local ok, err = pcall(function()
        local function be(name, binding) return { book = { filepath = "/" .. name, title = name }, binding = binding,
                                                  w = 20, h = 300, look = F.look, label = name } end
        local b1, b2 = be("hard", "hardcover"), be("soft", "paperback")
        local e = { stack = { books = { b1, b2 }, lengths = { 300, 300 }, thick = { 20, 20 },
                              face_hs = { 40, 40 }, depths = { 200, 200 }, top_d = 200, face_h = 40 },
                    book = b2.book, w = 300, h = 80, look = F.look, label = "" }
        local w = require("lib/bookshelf_flat_stack_widget"):new{ entry = e, width = 300, height = 120, callbacks = {} }
        w:_build(false, false, {}, "")
        eq(#made, 2)
        assert(made[1].lit > 1 and made[1].shade > 1, "the hardback is not rounded")
        eq(made[2].lit, 1, "the paperback is not flat"); eq(made[2].shade, 1)
        assert(#made[1].rects >= 4 and #made[2].rects >= 4, "a book lost its outline")
        w:free()
    end)
    SS.renderSpineFace, SS.renderSpineTop = real_face, real_top
    if not ok then error(err, 0) end
end)

-- ── A standing spine's relief: lit from the left ───────────────────────────
t.test("standing_spine_relief_is_lit_from_the_left", function()
    local f = SS._rampF
    local w = 41
    local best, at = 0, nil
    for i = 0, w - 1 do if f(i, w) > best then best, at = f(i, w), i end end
    assert(at < w / 2 * 0.6, "the highlight is not toward the left edge: col " .. tostring(at))
    assert(best > 1.05, "no highlight")
    assert(math.abs(f(20, w) - 1) < 0.01, "the centre, under the title, is not the base color")
    assert(f(w - 1, w) < 0.75, "no shade at the right edge")
    for i = math.floor(w / 2), w - 2 do assert(f(i + 1, w) <= f(i, w), "the shade is not rounded") end
    eq(f(5, w, { flat_ramp = true }), 1, "a lying book's render took the standing relief")
    eq(f(0, 1), 1)
    -- The render key tells the two apart, so neither serves the other.
    local Slot = SS._SpineBookSlot
    local function key(look)
        local e = { w = 20, h = 300, look = look, label = "k" }
        return Slot:new{ book = { filepath = "/k" }, entry = e, width = 20, height = 300 }:_renderKey(false)
    end
    assert(key({ r = 50, g = 60, b = 70 }) ~= key({ r = 50, g = 60, b = 70, flat_ramp = true }))
end)

t.test("lying_books_render_without_the_standing_relief", function()
    local real_face, real_top = SS.renderSpineFace, SS.renderSpineTop
    local looks = {}
    SS.renderSpineFace = function(entry) looks[#looks + 1] = entry.look; return faceSurface(entry), true end
    SS.renderSpineTop = function() return nil end
    local ok, err = pcall(function()
        local function be(name) return { book = { filepath = "/" .. name, title = name }, w = 20, h = 300,
                                         look = { r = 80, g = 80, b = 80, aspect = 1.5 }, label = name } end
        local b1 = be("a")
        local e = { stack = { books = { b1 }, lengths = { 300 }, thick = { 20 }, face_hs = { 40 },
                              depths = { 200 }, top_d = 200, face_h = 40 },
                    book = b1.book, w = 300, h = 60, look = F.look, label = "" }
        local w = require("lib/bookshelf_flat_stack_widget"):new{ entry = e, width = 300, height = 120, callbacks = {} }
        w:_build(false, false, {}, "")
        eq(looks[1].flat_ramp, true)
        eq(b1.look.flat_ramp, nil, "the plan's own look was changed")
        w:free()
    end)
    SS.renderSpineFace, SS.renderSpineTop = real_face, real_top
    if not ok then error(err, 0) end
end)

t.done()
