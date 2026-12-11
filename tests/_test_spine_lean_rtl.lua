-- tests/_test_spine_lean_rtl.lua
-- A spine row under a right-to-left UI. KOReader lays the row's books out
-- mirrored (its HorizontalGroup reverses them, the row's OverlapGroup stands
-- the group at the row's right end), so a book laid out at cursor c, w wide,
-- is drawn at width - c - w. What is drawn with a book but not by that group
-- goes where the book is drawn: its recess columns (left to right, a stack's
-- translated, not mirrored), the room either side of a stack, and (Untidy
-- shelf > Leaning books) the side a lean tips to. Left to right the row is
-- drawn exactly as before.
--
-- Driven through the real SpineShelf (plan, rowWidget, its recess) over the
-- headless binding fixture, with groups that mirror as KOReader's do
-- (tests/_mirror_groups.lua: a copy, and KOReader's own files where they are
-- installed). Lean.render is the lean paint suite's stand-in: a sprite that
-- reaches 6 px past the slot on the side it tips.
--
-- Usage (from plugin root): lua tests/_test_spine_lean_rtl.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
local MG = dofile("tests/_mirror_groups.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
local SS = require("lib/bookshelf_spine_shelf")
local Lean = require("lib/bookshelf_lean")
local FlatStack = require("lib/bookshelf_flat_stack")
local StackWidget = require("lib/bookshelf_flat_stack_widget")
local Shelf = F.configure(SS)
local BBm = package.loaded["ffi/blitbuffer"]

-- Books of varied heights (aspect) and widths (pages).
local ASPECT = { ["/b1"] = 1.5, ["/b2"] = 1.3, ["/b3"] = 1.6, ["/b4"] = 1.4, ["/b5"] = 1.5,
                 ["/b6"] = 1.25, ["/b7"] = 1.55, ["/g1"] = 1.35, ["/g2"] = 1.5, ["/l1"] = 1.5,
                 ["/l2"] = 1.2, ["/f1"] = 1.5 }
SS.bookLook = function(bk) return { r = 90, g = 115, b = 145, aspect = ASPECT[bk and bk.filepath] or 1.5 } end
local PAGES = { b1 = 300, b2 = 500, b3 = 200, b4 = 420, b5 = 260, b6 = 600, b7 = 350, g1 = 280,
                g2 = 450, l1 = 300, l2 = 700, f1 = 400 }
local function book(n, pages) return { filepath = "/" .. n, title = n, pages = pages or PAGES[n] or 300 } end

local function surface(w, h)
    local bb = F.surface(w, h)
    function bb:alphablitFrom(src, x, y, sx, sy, rw, rh)
        self.blits[#self.blits + 1] = { src = src, x = x, y = y, sx = sx, sy = sy, w = rw, h = rh, alpha = true }
    end
    function bb:lightenRect() end
    function bb:darkenRect() end
    function bb:dimRect() end
    return bb
end
BBm.new = function(w, h) return surface(w, h) end
Lean.render = function(src, w, h, deg)
    local sp = surface(w + 7, h + 1)
    sp.sprite = deg
    return sp, (deg > 0) and -1 or -6, src:getHeight() - h - 1
end
SS.has_wallpaper = true

-- ── Rows ───────────────────────────────────────────────────────────────────
-- PIN: the row the left-to-right record below was taken from (five leaners,
-- a one-book stack, a group). ROW_A: spines of varied heights, a book held
-- from both sides, a two-book stack whose columns differ, a face-out held
-- from both sides (one lean across a group gap), on a 1400 px row. ROW_B:
-- two-book stacks at the row's logical start, middle and end, leaners, a
-- group gap, on 1800 px.
local function itemsPin()
    local items = {}
    for i = 1, 5 do items[#items + 1] = book("b" .. i) end
    items[#items + 1] = book("l1")
    items[#items + 1] = book("b6")
    items[#items + 1] = book("b7")
    items[#items + 1] = { label = "Grp", books = { book("g1"), book("g2") } }
    return items
end
local PIN = { W = 1000, RH = 300, items = itemsPin,
              wishes = { ["/b1"] = 1.5, ["/b3"] = -1.5, ["/b4"] = 1.5, ["/b7"] = -1.5, ["/g2"] = -1.2 },
              poses = { ["/l1"] = "flat" } }
local function itemsA(no_stack)
    local items = {}
    for i = 1, 5 do items[#items + 1] = book("b" .. i) end
    if not no_stack then items[#items + 1] = book("l1"); items[#items + 1] = book("l2") end
    items[#items + 1] = book("b6")
    items[#items + 1] = book("b7")
    items[#items + 1] = book("f1")
    items[#items + 1] = { label = "Grp", books = { book("g1"), book("g2") } }
    return items
end
local ROW_A = { W = 1400, RH = 500, items = itemsA,
                wishes = { ["/b1"] = 1.5, ["/b3"] = -1.5, ["/b4"] = 1.5, ["/b7"] = 1.5, ["/g1"] = -1.5,
                           ["/g2"] = -1.2 },
                poses = { ["/l1"] = "flat", ["/l2"] = "flat", ["/f1"] = "out" } }
-- ROW_A without its stack: spines, a face-out and a group only.
local ROW_A_SPINES = { W = 1400, RH = 500, items = function() return itemsA(true) end,
                       wishes = ROW_A.wishes, poses = { ["/f1"] = "out" } }
local ROW_B = { W = 1800, RH = 500,
                items = function()
                    return { book("l1"), book("l2", 600), book("s1"), book("s2", 500), book("l3"),
                             book("l4", 700), book("s3"), book("s4", 200),
                             { label = "G", books = { book("g1"), book("l5", 450), book("l6") } } }
                end,
                wishes = { ["/s1"] = -1.5, ["/s3"] = 1.5, ["/g1"] = 1.5 },
                poses = { ["/l1"] = "flat", ["/l2"] = "flat", ["/l3"] = "flat", ["/l4"] = "flat",
                          ["/l5"] = "flat", ["/l6"] = "flat" } }

-- build(kind, mirrored, fx, o, fn): fn(R) with fx's row planned (leaning
-- unless o.lean is false), built and painted at 0,0 under groups of kind,
-- mirrored or not. R: p (the plan), row, cols (the columns the recess handed
-- its painter), x[i] / w[i] (where entry i is drawn), tile[i], stacks[i]
-- (entry i's stack widget), group, bb, W, RH, mirrored.
local function build(kind, mirrored, fx, o, fn)
    o = o or {}
    MG.with(F, kind, mirrored, function()
        local real_pick = Lean.pick
        Lean.pick = function(fp) return (o.wishes or fx.wishes)[fp] end
        SS.dropPlanCache()
        local ok_p, p = pcall(Shelf.plan, fx.items(), {
            content_w = fx.W - 2 * SS.endMargin(fx.RH), row_h = fx.RH, n_rows = 2, gap = 0,
            group_gap = 12, lean = o.lean ~= false,
            face_out = { _base = "none", poses = fx.poses } })
        Lean.pick = real_pick
        if not ok_p then error(p, 0) end
        assert(#p.rows >= 1 and p.rows[1].first == 1 and p.rows[1].last == #p.entries, "not all on one row")
        local stacks = {}
        local real_new = StackWidget.new
        StackWidget.new = function(cls, so)
            local w = real_new(cls, so)
            for i, e in ipairs(p.entries) do if so and so.entry == e then stacks[i] = w end end
            return w
        end
        local ropts = { plan = p, row = p.rows[1], width = fx.W, height = fx.RH, gap = 0, callbacks = {} }
        for k, v in pairs(o.row or {}) do ropts[k] = v end
        local ok_r, row = pcall(SS.rowWidget, ropts)
        StackWidget.new = real_new
        if not ok_r then error(row, 0) end
        row[1].paintTo = function() end
        local cols
        local real_psa = SS.paintShadowAssets
        SS.paintShadowAssets = o.paintShadowAssets or function(_bb, _x, _y, c) cols = c; return true end
        local bb = surface(fx.W, fx.RH + 100)
        local ok_a, at, group = pcall(MG.paintRecording, row, bb)
        SS.paintShadowAssets = real_psa
        if not ok_a then error(at, 0) end
        local R = { p = p, row = row, cols = cols, x = {}, w = {}, tile = {}, stacks = stacks,
                    group = group, bb = bb, W = fx.W, RH = fx.RH, mirrored = mirrored, at = at }
        for i, e in ipairs(p.entries) do
            local tile = stacks[i] or (e.book and row._slots_by_fp[e.book.filepath])
            assert(tile, "no tile for entry " .. i)
            R.tile[i], R.x[i], R.w[i] = tile, at[tile], e.w
            assert(R.x[i], "entry " .. i .. " was not painted")
        end
        fn(R)
    end)
end

-- Each test under every kind of groups there are (the copy; KOReader's own
-- where installed).
local function test(name, fn)
    for _, kind in ipairs(MG.kinds()) do
        t.test(name .. " [" .. kind .. "]", function() fn(kind) end)
    end
end

-- cursors(R) -> c[i]: where the row lays entry i out, left to right: the
-- widths of the group's children before its tile.
local function cursors(R)
    local c, sum = {}, 0
    local of = {}
    for i, tile in pairs(R.tile) do of[tile] = i end
    for _, ch in ipairs(R.group) do
        if of[ch] then c[of[ch]] = sum end
        sum = sum + ch:getSize().w
    end
    return c, sum
end

-- ── Where a mirrored row draws its books ───────────────────────────────────

test("a mirrored row draws each entry at width minus its cursor and width", function(kind)
    for _, fx in ipairs({ PIN, ROW_A, ROW_B }) do
        for _, mirrored in ipairs({ false, true }) do
            build(kind, mirrored, fx, nil, function(R)
                local c, sum = cursors(R)
                for i, e in ipairs(R.p.entries) do
                    eq(R.tile[i]:getSize().w, e.w, "entry " .. i .. "'s tile is not its width")
                    local want = mirrored and (R.W - c[i] - e.w) or c[i]
                    eq(R.x[i], want, (mirrored and "mirrored" or "left to right") .. ": entry " .. i)
                    if R.tile[i].dimen and R.tile[i].dimen.x then eq(R.tile[i].dimen.x, R.x[i]) end
                end
                -- The group is the lead and the books, no more.
                local last = #R.p.entries
                eq(sum, c[last] + R.p.entries[last].w, "the group's children add up past its last book")
            end)
        end
    end
end)

-- colOwner(R, col) -> i: the entry drawn where col stands (wholly inside it).
local function colOwner(R, col)
    for i in ipairs(R.p.entries) do
        if col.x >= R.x[i] and col.x + col.w <= R.x[i] + R.w[i] then return i end
    end
end

test("a mirrored row's recess columns stand under the books as drawn, left to right", function(kind)
    local several = false
    for _, fx in ipairs({ ROW_A, ROW_B }) do
        for _, lean in ipairs({ false, true }) do
            local ltr = {}
            for _, mirrored in ipairs({ false, true }) do
                build(kind, mirrored, fx, { lean = lean }, function(R)
                    local cols = R.cols
                    assert(cols and #cols > 0, "no recess columns")
                    for k = 2, #cols do
                        assert(cols[k].x >= cols[k - 1].x + cols[k - 1].w,
                               ("columns %d and %d out of order or overlapping (%d+%d, %d)"):format(
                                   k - 1, k, cols[k - 1].x, cols[k - 1].w, cols[k].x))
                    end
                    local seen = {}
                    for k, col in ipairs(cols) do
                        local i = colOwner(R, col)
                        assert(i, ("column %d (x %d w %d) stands under no book drawn there"):format(k, col.x, col.w))
                        local e = R.p.entries[i]
                        if col.fp then eq(col.fp, e.book.filepath, "column " .. k .. " under another book") end
                        seen[i] = (seen[i] or 0) + 1
                    end
                    for i in ipairs(R.p.entries) do
                        assert(seen[i], "entry " .. i .. " casts no column")
                        local st = R.stacks[i]
                        if st then
                            -- Drawn as it is, not mirrored: its columns at the
                            -- same offsets from its drawn left as left to right.
                            eq(st._recess_x0, R.x[i], "the stack's columns start elsewhere than it is drawn")
                            local offs = {}
                            for _, col in ipairs(cols) do
                                if colOwner(R, col) == i then
                                    offs[#offs + 1] = (col.x - R.x[i]) .. "+" .. col.w .. "@" .. col.h
                                end
                            end
                            several = several or #offs > 1
                            if mirrored then
                                eq(table.concat(offs, " "), ltr[i], "the stack's columns are mirrored")
                            else
                                ltr[i] = table.concat(offs, " ")
                            end
                        end
                    end
                end)
            end
        end
    end
    -- Else translated and mirrored could not be told apart.
    assert(several, "no stack casts more than one column")
end)

test("a mirrored row of spines casts the left to right row's recess mirrored", function(kind)
    local ltr
    for _, mirrored in ipairs({ false, true }) do
        build(kind, mirrored, ROW_A_SPINES, { lean = false }, function(R)
            local out = {}
            for _, c in ipairs(R.cols) do
                out[#out + 1] = { x = c.x, w = c.w, h = c.h, foot = c.foot, fp = c.fp, raised = c.raised }
            end
            if not mirrored then ltr = out; return end
            eq(#out, #ltr)
            for k, c in ipairs(out) do
                local m = ltr[#ltr - k + 1]
                local where = "column " .. k
                eq(c.x, R.W - m.x - m.w, where .. "'s x"); eq(c.w, m.w, where); eq(c.h, m.h, where)
                eq(c.foot, m.foot, where); eq(c.fp, m.fp, where); eq(c.raised, m.raised, where)
            end
        end)
    end
end)

-- ── Leaning books on a mirrored row ────────────────────────────────────────

-- leaners(R) -> { i, ... }: the entries the plan leans.
local function leaners(R)
    local out = {}
    for i, e in ipairs(R.p.entries) do if e.lean then out[#out + 1] = i end end
    return out
end
-- spriteOf(R, i) -> the leaned sprite's blit for entry i.
local function spriteOf(R, i)
    local deg, x = R.tile[i].lean.deg, R.x[i]
    for _, b in ipairs(R.bb.blits) do
        if type(b.src) == "table" and b.src.sprite == deg and b.x >= x - 7 and b.x <= x then return b end
    end
end
-- nearestOn(R, i, toward) -> j: the entry drawn nearest entry i on that side.
local function nearestOn(R, i, toward)
    local best
    for j in ipairs(R.p.entries) do
        if j ~= i and ((toward > 0 and R.x[j] > R.x[i]) or (toward < 0 and R.x[j] < R.x[i])) then
            if not best or math.abs(R.x[j] - R.x[i]) < math.abs(R.x[best] - R.x[i]) then best = j end
        end
    end
    return best
end
-- roomTo(R, i, j) -> px: the empty row drawn between entries i and j.
local function roomTo(R, i, j)
    if R.x[j] > R.x[i] then return R.x[j] - (R.x[i] + R.w[i]) end
    return R.x[i] - (R.x[j] + R.w[j])
end

test("on a mirrored row each leaning book tips onto the neighbour drawn beside it", function(kind)
    for _, fx in ipairs({ PIN, ROW_A }) do
        for _, mirrored in ipairs({ false, true }) do
            build(kind, mirrored, fx, nil, function(R)
                local ls = leaners(R)
                eq(#ls, 5, "not five leaners")
                for _, i in ipairs(ls) do
                    local e, s = R.p.entries[i], R.tile[i]
                    local l = e.lean
                    local where = (mirrored and "mirrored" or "left to right") .. ", leaner " .. i
                    -- Drawn mirrored, the next book in shelf order is to the left.
                    eq(s.lean.deg, mirrored and -l.deg or l.deg, where .. ": its drawn angle")
                    local toward = (s.lean.deg > 0) and 1 or -1
                    eq(nearestOn(R, i, toward), l.support, where .. ": it tips onto another book")
                    -- The room between them, as planned (before the later of the two).
                    local room = R.p.entries[math.max(i, l.support)].gap_before or 0
                    eq(roomTo(R, i, l.support), room, where .. ": the room drawn toward its support")
                    assert(room >= 1, where .. ": no room toward its support")
                    -- Its top reaches out on that side (the stand-in: 6 px on
                    -- the side it tips, 1 on the other).
                    local sp = assert(spriteOf(R, i), where .. ": no sprite")
                    local past_r, past_l = sp.x + sp.w - (R.x[i] + R.w[i]), R.x[i] - sp.x
                    eq((past_r > past_l) and 1 or -1, toward, where .. ": its sprite reaches the other way")
                end
            end)
        end
    end
end)

-- Every book of a row of spines, the first and last both wishing inward or
-- both outward.
local ROW_ENDS = { W = 1000, RH = 300, poses = {},
                   items = function()
                       local items = {}
                       for i = 1, 7 do items[i] = book("b" .. i) end
                       return items
                   end }

test("no book leans out past either end of a mirrored row", function(kind)
    for _, wishes in ipairs({ { ["/b1"] = 1.5, ["/b7"] = -1.5, ["/b4"] = 1.5 },
                              { ["/b1"] = -1.5, ["/b7"] = 1.5, ["/b4"] = -1.5 } }) do
        build(kind, true, ROW_ENDS, { wishes = wishes }, function(R)
            local inward = wishes["/b1"] > 0
            if inward then
                assert(R.p.entries[1].lean and R.p.entries[7].lean, "the row's end books do not lean inward")
            end
            local left, right = 1, 1
            for i in ipairs(R.p.entries) do
                if R.x[i] < R.x[left] then left = i end
                if R.x[i] > R.x[right] then right = i end
            end
            local ll, rl = R.tile[left].lean, R.tile[right].lean
            assert(not (ll and ll.deg < 0), "the leftmost book leans out past the row's left end")
            assert(not (rl and rl.deg > 0), "the rightmost book leans out past the row's right end")
            local n = 0
            for _, i in ipairs(leaners(R)) do
                n = n + 1
                local toward = (R.tile[i].lean.deg > 0) and 1 or -1
                local j = nearestOn(R, i, toward)
                assert(j, "leaner " .. i .. " tips toward the row's end")
                eq(j, R.p.entries[i].lean.support, "leaner " .. i .. " tips onto another book")
            end
            assert(n > 0, "nothing leans")
        end)
    end
end)

-- mirrorShape(L, W): the shape a lean's shadow has drawn mirrored.
local function mirrorShape(L, W)
    if not L then return nil end
    local halo = {}
    for k = #L.halo, 1, -1 do
        local r = L.halo[k]
        halo[#halo + 1] = { x = W - r.x - r.w, w = r.w, h = r.h }
    end
    return { dir = (L.dir == "right") and "left" or "right", shear = -L.shear,
             near_h = L.near_h, far_h = L.far_h, halo = halo }
end
local function shapeEq(a, b, where)
    eq(a.dir, b.dir, where .. ": dir"); eq(a.shear, b.shear, where .. ": shear")
    eq(a.near_h, b.near_h, where .. ": near_h"); eq(a.far_h, b.far_h, where .. ": far_h")
    eq(#a.halo, #b.halo, where .. ": halo runs")
    for k = 1, #a.halo do
        eq(a.halo[k].x, b.halo[k].x, where .. ": halo " .. k .. " x")
        eq(a.halo[k].w, b.halo[k].w, where .. ": halo " .. k .. " w")
        eq(a.halo[k].h, b.halo[k].h, where .. ": halo " .. k .. " h")
    end
end

test("a mirrored lean's shadow leans the way the book is drawn", function(kind)
    for _, fx in ipairs({ PIN, ROW_A }) do
        build(kind, true, fx, nil, function(R)
            for _, i in ipairs(leaners(R)) do
                local e, s = R.p.entries[i], R.tile[i]
                local col
                for _, c in ipairs(R.cols) do if c.fp == e.book.filepath then col = c end end
                local where = "leaner " .. i
                assert(col and col.lean_shape, where .. ": no lean shape in its column")
                eq(col.x, s.dimen.x, where .. ": its column is not where it is drawn")
                shapeEq(col.lean_shape, Lean.shape(s.dimen.x, e.w, math.min(e.h, s.height), s.lean.deg), where)
                eq(col.lean_shape.dir, (s.lean.deg > 0) and "right" or "left", where .. ": the shadow leans the other way")
            end
        end)
    end
    -- Spines and groups only: the left to right row's columns, mirrored.
    local ltr
    for _, mirrored in ipairs({ false, true }) do
        build(kind, mirrored, ROW_A_SPINES, nil, function(R)
            if not mirrored then ltr = R.cols; return end
            eq(#R.cols, #ltr)
            local leaning = 0
            for k, c in ipairs(R.cols) do
                local m = ltr[#ltr - k + 1]
                local where = "column " .. k
                eq(c.x, R.W - m.x - m.w, where .. "'s x"); eq(c.w, m.w, where); eq(c.h, m.h, where)
                eq(c.foot, m.foot, where); eq(c.fp, m.fp, where)
                eq(c.lean_shape == nil, m.lean_shape == nil, where .. ": leaning one way, not the other")
                if c.lean_shape then
                    leaning = leaning + 1
                    shapeEq(c.lean_shape, mirrorShape(m.lean_shape, R.W), where)
                end
            end
            assert(leaning >= 3, "too few leaning columns to compare: " .. leaning)
        end)
    end
end)

-- withMasks(fn): fn() with lib/bookshelf_shadow_assets the real painter over
-- stand-in masks (as the lean paint suite's), each blit's source a buffer
-- of its own; put back after.
local function withMasks(fn)
    local had_mupdf = package.loaded["ffi/mupdf"]
    local had_sa = package.loaded["lib/bookshelf_shadow_assets"]
    package.loaded["ffi/mupdf"] = { scaleBlitBuffer = function(_src, w, h) return surface(w, h) end }
    local ok, err = pcall(function()
        local SA = dofile("lib/bookshelf_shadow_assets.lua")
        local Screen = require("device").screen
        local SW = math.max(1, Screen:scaleBySize(SA.DP.side))
        local a = { up_r = surface(SW, 500), up_l = surface(SW, 500),
                    low_r = surface(SW, 5), low_l = surface(SW, 5),
                    top = surface(48, 6), foot_l = surface(53, 4), foot_r = surface(53, 4),
                    side_w = SW, low = 5, wall = 3, below = 2, above = 2, tile = 48, cap = 5,
                    halo = 6, foot = 4, lip = 1, wedges = {}, n_wedges = 0, lows = {} }
        SA.get = function() return a end
        package.loaded["lib/bookshelf_shadow_assets"] = SA
        fn()
    end)
    package.loaded["ffi/mupdf"] = had_mupdf
    package.loaded["lib/bookshelf_shadow_assets"] = had_sa
    if not ok then error(err, 0) end
end

-- Lifted (or set down), a leaning book stands upright (or leans again), and
-- its shadow with it: the selection repaint refreshes its refreshRect and
-- the pad above it. Over the wall and the books, every recess pixel that
-- changes is inside that. Below the books' feet, where a side wedge reaches
-- onto the plank, the mirrored row changes exactly what the left to right
-- row changes, mirrored (a lean at a row end, its far side's wedge at the
-- row's end; pinned so a change there shows). Lifted, it stands in the
-- middle of its room (_standDx), its column with it, where the left to
-- right row's stands, mirrored; set down, the recess is as it was.
--
-- The contact line's middle is one column of the mask laid across a run
-- (ShadowAssets.foot): every column of it alike in the real mask, so where
-- a run starts only moves which source column lands where, nothing that
-- shows. A lift that opens a gap beside a touching book starts a run at
-- that book on one side and not on the other (a run is laid left to
-- right), so here every middle column reads as one.
test("lifting a leaning book on a mirrored row refreshes every recess pixel its lean changes", function(kind)
    withMasks(function()
        local real = SS.paintShadowAssets
        local below_ltr, lifted_ltr = {}, {}
        for _, mirrored in ipairs({ false, true }) do
            build(kind, mirrored, ROW_A, { paintShadowAssets = real }, function(R)
                local recess = R.row[2]
                local ids, n_ids = {}, 0
                local function id(src)
                    if not ids[src] then n_ids = n_ids + 1; ids[src] = n_ids end
                    return ids[src]
                end
                local A = require("lib/bookshelf_shadow_assets").get()
                -- srcX(src, sx) -> the source column, or "mid" for one in
                -- the contact line's middle (foot_l past its cap, foot_r
                -- before its).
                local function srcX(src, sx)
                    if src == A.foot_l and sx >= A.cap then return "mid" end
                    if src == A.foot_r and sx < A.tile then return "mid" end
                    return sx
                end
                local function px()
                    local bb = surface(R.W, R.RH + 100)
                    recess:paintTo(bb, 0, 0)
                    local out = {}
                    for _, b in ipairs(bb.blits) do
                        if b.alpha then
                            local tag = id(b.src)
                            for yy = 0, b.h - 1 do
                                for xx = 0, b.w - 1 do
                                    local key = (b.y + yy) * 10000 + b.x + xx
                                    out[key] = (out[key] or "") .. tag .. ":" .. srcX(b.src, b.sx + xx) .. ","
                                               .. (b.sy + yy) .. ";"
                                end
                            end
                        end
                    end
                    return out
                end
                -- colX(s) -> where the recess column of slot s stands.
                local function colX(s)
                    local bb = surface(R.W, R.RH + 100)
                    local had = SS.paintShadowAssets
                    local x
                    SS.paintShadowAssets = function(_bb, _x, _y, cs)
                        for _, c in ipairs(cs) do if c.slot == s then x = c.x end end
                        return true
                    end
                    local ok, err = pcall(recess.paintTo, recess, bb, 0, 0)
                    SS.paintShadowAssets = had
                    if not ok then error(err, 0) end
                    return x
                end
                local pad = require("device").screen:scaleBySize(12)
                for _, i in ipairs(leaners(R)) do
                    local s = R.tile[i]
                    local where = (mirrored and "mirrored" or "left to right") .. ", leaner " .. i
                    local leaning = px()
                    local x0 = colX(s)
                    eq(x0, s.dimen.x, where .. ": leaning, its column is not under it")
                    s.is_selected = true
                    local lifted = px()
                    -- Lifted: in the middle of its room, toward its support
                    -- as drawn, half the room.
                    local half = math.floor(s.lean.room / 2)
                    assert(half > 0, where .. ": no room to stand in")
                    eq(s:_standDx(), (s.lean.deg > 0) and half or -half, where .. ": stands off the middle")
                    local lx = colX(s)
                    eq(lx, x0 + s:_standDx(), where .. ": lifted, its column stayed in its slot")
                    if mirrored then
                        eq(R.W - lx - s.dimen.w, lifted_ltr[i], where .. ": not where the left to right one stands")
                    else
                        lifted_ltr[i] = lx
                    end
                    s.is_selected = false
                    -- Set down: it leans again, its shadow as it was.
                    eq(colX(s), x0, where .. ": set down, its column did not go back")
                    local again = px()
                    local same = true
                    for key, v in pairs(leaning) do if again[key] ~= v then same = false end end
                    for key in pairs(again) do if not leaning[key] then same = false end end
                    assert(same, where .. ": set down, the recess is not what it was leaning")
                    local r = s:refreshRect()
                    local feet = s.dimen.y + s.height
                    local n, below = 0, {}
                    local seen = {}
                    for key in pairs(leaning) do seen[key] = true end
                    for key in pairs(lifted) do seen[key] = true end
                    for key in pairs(seen) do
                        if leaning[key] ~= lifted[key] then
                            n = n + 1
                            local xx, yy = key % 10000, math.floor(key / 10000)
                            if yy >= feet then
                                below[#below + 1] = ((mirrored and (R.W - 1 - xx)) or xx) .. "," .. yy
                            else
                                assert(xx >= r.x and xx < r.x + r.w and yy >= r.y - pad and yy < r.y + r.h,
                                       ("%s: the recess changes at %d,%d, outside its refresh %d,%d %dx%d"):format(
                                           where, xx, yy, r.x, r.y, r.w, r.h))
                            end
                        end
                    end
                    assert(n > 0, where .. ": lifting it changed no recess pixel")
                    table.sort(below)
                    if mirrored then
                        eq(table.concat(below, " "), below_ltr[i], where .. ": below its feet it changes "
                           .. "other than the left to right row does")
                    else
                        below_ltr[i] = table.concat(below, " ")
                    end
                    local sp = assert(spriteOf(R, i), where .. ": no sprite")
                    assert(sp.x >= r.x and sp.x + sp.w <= r.x + r.w, where .. ": its refresh misses its sprite")
                end
            end)
        end
    end)
end)

-- Opened, a leaning book tips off the shelf from where it stands lifted, the
-- middle of its room (_standDx), lifted first or straight from leaning: on a
-- mirrored row where the left to right row's tips from, mirrored, and its
-- refresh takes in its slot and the tilt.
test("a leaning book on a mirrored row opens from the middle of its room", function(kind)
    local Screen = require("device").screen
    local had_bb = Screen.bb
    local ok, err = pcall(function()
        local ltr = {}
        for _, mirrored in ipairs({ false, true }) do
            build(kind, mirrored, ROW_A, nil, function(R)
                Screen.bb = R.bb
                local function tiltOf(s)
                    R.bb.blits = {}
                    local x, _y, w = SS.paintOpeningTilt(s)
                    local tilt
                    for _, b in ipairs(R.bb.blits) do
                        if type(b.src) == "table" and b.w == s.width and b.h == s.height and b.src ~= s._under then
                            tilt = tilt or b
                        end
                    end
                    return tilt, x, w
                end
                for _, i in ipairs(leaners(R)) do
                    local s = R.tile[i]
                    local where = (mirrored and "mirrored" or "left to right") .. ", leaner " .. i
                    local dx = s:_standDx()
                    assert(dx ~= 0, where .. ": no room to stand in")
                    for _, lift in ipairs({ false, true }) do
                        local how = where .. (lift and ", lifted" or ", leaning")
                        s.is_selected = lift
                        local tilt, x, w = tiltOf(s)
                        s.is_selected = false
                        assert(tilt, how .. ": no tilt frame")
                        eq(tilt.x, s.dimen.x + dx, how .. ": the tilt is not where a lift stands")
                        local key = i .. (lift and "l" or "s")
                        if mirrored then
                            eq(R.W - tilt.x - s.width, ltr[key], how .. ": not where the left to right one tips")
                        else
                            ltr[key] = tilt.x
                        end
                        assert(x and x <= math.min(s.dimen.x, tilt.x)
                               and x + w >= math.max(s.dimen.x, tilt.x) + s.width,
                               how .. ": the tilt's refresh misses the slot or where it stands")
                    end
                end
            end)
        end
    end)
    Screen.bb = had_bb
    if not ok then error(err, 0) end
end)

-- A lifted spine fills the gap under it with the shelf just past its flush
-- run (SpineBookSlot:_liftFrom): left of the run left to right; drawn
-- mirrored, the run begins on its right, so right of it. Never a column of
-- a book (a band of it stretched over the gap), and the left to right
-- row's column, mirrored.
test("a lifted spine on a mirrored row fills its gap from the shelf past its run", function(kind)
    for _, fx in ipairs({ PIN, ROW_A, ROW_B }) do
        local ltr = {}
        for _, mirrored in ipairs({ false, true }) do
            build(kind, mirrored, fx, nil, function(R)
                for i = 1, #R.p.entries do
                    local s = R.tile[i]
                    if s._liftFrom then
                        local where = (mirrored and "mirrored" or "left to right") .. ", entry " .. i
                        local from = s:_liftFrom(s.dimen.x)
                        for j = 1, #R.p.entries do
                            assert(not (from >= R.x[j] and from < R.x[j] + R.w[j]),
                                   ("%s: fills from column %d, in entry %d"):format(where, from, j))
                        end
                        if mirrored then
                            eq(from, R.W - 1 - ltr[i], where .. ": not the left to right one's column, mirrored")
                        else
                            ltr[i] = from
                        end
                    end
                end
            end)
        end
    end
end)

local function inRange(g, x, y)
    return x >= g.x and x < g.x + g.w and y >= g.y and y < g.y + g.h
end

test("a tap on a mirrored leaning book is its own, and on its overhang its support's", function(kind)
    build(kind, true, ROW_A, nil, function(R)
        local over = 0
        for _, i in ipairs(leaners(R)) do
            local e, s = R.p.entries[i], R.tile[i]
            local where = "leaner " .. i
            local rg = s.ges_events.Tap[1].range
            assert(rg == s.dimen, where .. ": its tap range is not its slot")
            eq(rg.x, R.x[i], where); eq(rg.w, e.w, where)
            -- Its top corner on the side it tips, where it is drawn.
            local h = math.min(e.h, s.height)
            local k = Lean.corners(e.w, h, s.lean.deg)
            local tx = math.floor(s.dimen.x + k.near_top.x)
            if s.lean.deg > 0 then tx = math.ceil(s.dimen.x + k.near_top.x) - 1 end
            local ty = s.dimen.y + (s.height - h) + math.ceil(k.near_top.y)
            assert(not inRange(rg, tx, ty), where .. ": its top is in its own tap range")
            local sup = R.p.entries[e.lean.support]
            for j in ipairs(R.p.entries) do
                if j ~= i and j ~= e.lean.support then
                    assert(not inRange(R.tile[j].dimen, tx, ty), where .. ": its top over entry " .. j)
                end
            end
            -- Resting on a shorter support's corner, its top reaches over it.
            if sup.h < e.h then
                over = over + 1
                assert(inRange(R.tile[e.lean.support].dimen, tx, ty), where .. ": its top is not over its support")
            end
        end
        assert(over >= 2, "too few leaners over a shorter support: " .. over)
    end)
end)

-- Six spines, the second leaning 2 deg.
local ROW_SIX = { W = 1000, RH = 300, poses = {}, wishes = { ["/b2"] = 2.0 },
                  items = function()
                      local items = {}
                      for i = 1, 6 do items[i] = book("b" .. i) end
                      return items
                  end }

test("the banded shadow shades the sliver a mirrored lean uncovers on its far side", function(kind)
    local had_wp = package.loaded["lib/bookshelf_wallpaper"]
    local shades = {}
    package.loaded["lib/bookshelf_wallpaper"] = { shadeRect = function(_, x, y, w, h)
        shades[#shades + 1] = { x = x, y = y, w = w, h = h }
        return true
    end }
    local ok, err = pcall(build, kind, true, ROW_SIX, { paintShadowAssets = function() return false end }, function(R)
        local real = SS.paintShadowAssets
        SS.paintShadowAssets = function() return false end
        local ok2, err2 = pcall(function()
            local i = leaners(R)[1]
            eq(i, 2, "b2 does not lean")
            local s = R.tile[i]
            assert(s.lean.deg < 0, "drawn mirrored, b2 tips right")
            local function shaded(px, py)
                for _, r in ipairs(shades) do
                    if px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h then return true end
                end
                return false
            end
            local x1 = R.x[i] + R.w[i] - 1
            local low = s.height - 4
            shades = {}
            R.row[2]:paintTo(surface(R.W, R.RH + 100), 0, 0)
            assert(shaded(x1, low), "the far side's sliver is left bright")
            s.is_selected = true
            shades = {}
            R.row[2]:paintTo(surface(R.W, R.RH + 100), 0, 0)
            assert(not shaded(x1 - 1, low), "an upright book's own column is shaded under it")
            s.is_selected = false
        end)
        SS.paintShadowAssets = real
        if not ok2 then error(err2, 0) end
    end)
    package.loaded["lib/bookshelf_wallpaper"] = had_wp
    if not ok then error(err, 0) end
end)

-- ── A stack's room ─────────────────────────────────────────────────────────

-- freeBeside(R, i) -> left, right: the empty row drawn either side of entry
-- i: to the nearest book drawn there, or to the row's end.
local function freeBeside(R, i)
    local x, w = R.x[i], R.w[i]
    local left, right = x, R.W - (x + w)
    for j in ipairs(R.p.entries) do
        if j ~= i then
            local xj, wj = R.x[j], R.w[j]
            if xj + wj <= x then left = math.min(left, x - (xj + wj)) end
            if xj >= x + w then right = math.min(right, xj - (x + w)) end
        end
    end
    return left, right
end

test("a stack on a mirrored row is handed the room drawn beside it", function(kind)
    for _, mirrored in ipairs({ false, true }) do
        build(kind, mirrored, ROW_B, nil, function(R)
            local n = 0
            for i in ipairs(R.p.entries) do
                local st = R.stacks[i]
                if st then
                    n = n + 1
                    local left, right = freeBeside(R, i)
                    local where = (mirrored and "mirrored" or "left to right") .. ", stack " .. i
                    eq(st.room_left, left, where .. ": room on its left")
                    eq(st.room_right, right, where .. ": room on its right")
                    -- A book turned out stays in that room.
                    for b = 1, #st:_stack().books do
                        local P = st:_poseOf(b, FlatStack.TURN_DEG)
                        local bx = st:_layout().books[b].x
                        assert(bx + P.dx + P.xl >= -st.room_left - 0.001, where .. ": book " .. b .. " past its left")
                        assert(bx + P.dx + P.L <= st.width + st.room_right + 0.001,
                               where .. ": book " .. b .. " past its right")
                    end
                end
            end
            eq(n, 3, "not three stacks")
        end)
    end
end)

-- ── Left to right, as before ───────────────────────────────────────────────

-- record(R) -> lines: the row as drawn: each entry, its plan lean and its
-- slot's angle; each recess column with its lean's shape; each leaned
-- sprite; each leaner's refresh rect.
local function record(R)
    local out = {}
    for i, e in ipairs(R.p.entries) do
        local s = R.tile[i]
        out[#out + 1] = ("entry %d %s x %s w %d lean %s tile_deg %s"):format(i, tostring(e.book and e.book.filepath),
            tostring(R.x[i]), e.w, e.lean and string.format("%+.4f>%d", e.lean.deg, e.lean.support) or "-",
            s.lean and string.format("%+.4f", s.lean.deg) or "-")
    end
    for k, c in ipairs(R.cols) do
        local L = c.lean_shape
        local halo = {}
        if L then for _, r in ipairs(L.halo) do halo[#halo + 1] = r.x .. "+" .. r.w .. "@" .. r.h end end
        out[#out + 1] = ("col %d x %d w %d h %d foot %s raised %s fp %s %s"):format(k, c.x, c.w, c.h,
            tostring(c.foot), tostring(c.raised), tostring(c.fp),
            L and ("lean " .. L.dir .. " " .. string.format("%.5f", L.shear) .. " " .. L.near_h .. "/" .. L.far_h
                   .. " halo " .. table.concat(halo, ",")) or "")
    end
    for _, b in ipairs(R.bb.blits) do
        if type(b.src) == "table" and b.src.sprite then
            out[#out + 1] = ("sprite deg %+.4f at %d,%d %dx%d"):format(b.src.sprite, b.x, b.y, b.w, b.h)
        end
    end
    for i, e in ipairs(R.p.entries) do
        if e.lean then
            local r = R.tile[i]:refreshRect()
            out[#out + 1] = ("refresh %d %d,%d %dx%d"):format(i, r.x, r.y, r.w, r.h)
        end
    end
    return out
end

-- Recorded from this row before leaning learnt the drawn side (3f04c2ea,
-- the same at a1ad6d49 and 91d0e7d7), under KOReader's own groups.
local PIN_RECORD = {
    "entry 1 /b1 x 233 w 25 lean +1.6211>2 tile_deg +1.6211",
    "entry 2 /b2 x 264 w 25 lean - tile_deg -",
    "entry 3 /b3 x 295 w 25 lean -1.6211>2 tile_deg -1.6211",
    "entry 4 /b4 x 320 w 25 lean +1.5014>5 tile_deg +1.5014",
    "entry 5 /b5 x 351 w 25 lean - tile_deg -",
    "entry 6 /l1 x 388 w 245 lean - tile_deg -",
    "entry 7 /b6 x 645 w 25 lean - tile_deg -",
    "entry 8 /b7 x 675 w 25 lean -1.4040>7 tile_deg -1.4040",
    "entry 9 /g1 x 712 w 25 lean - tile_deg -",
    "entry 10 /g2 x 742 w 25 lean -1.2961>9 tile_deg -1.2961",
    "col 1 x 233 w 25 h 245 foot 0 raised nil fp /b1 lean right 0.02830 245/246 halo 240+4@246,244+21@245",
    "col 2 x 264 w 25 h 212 foot 0 raised nil fp /b2 ",
    "col 3 x 295 w 25 h 261 foot 0 raised nil fp /b3 lean left -0.02830 261/262 halo 288+21@261,309+4@262",
    "col 4 x 320 w 25 h 229 foot 0 raised nil fp /b4 lean right 0.02621 229/230 halo 326+3@230,329+22@229",
    "col 5 x 351 w 25 h 245 foot 0 raised nil fp /b5 ",
    "col 6 x 388 w 245 h 58 foot 0 raised nil fp nil ",
    "col 7 x 645 w 25 h 204 foot 0 raised nil fp /b6 ",
    "col 8 x 675 w 25 h 253 foot 0 raised nil fp /b7 lean left -0.02451 253/254 halo 669+23@253,692+2@254",
    "col 9 x 712 w 25 h 221 foot 0 raised nil fp /g1 ",
    "col 10 x 742 w 25 h 245 foot 0 raised nil fp /g2 lean left -0.02262 245/246 halo 736+25@245",
    "sprite deg +1.6211 at 232,42 32x246",
    "sprite deg -1.6211 at 289,26 32x262",
    "sprite deg +1.5014 at 319,58 32x230",
    "sprite deg -1.4040 at 669,34 32x254",
    "sprite deg -1.2961 at 736,42 32x246",
    "refresh 1 216,0 66x288",
    "refresh 3 270,0 67x288",
    "refresh 4 303,0 65x288",
    "refresh 8 651,0 66x288",
    "refresh 10 719,0 65x288",
}

test("a left-to-right leaning row draws exactly as before", function(kind)
    build(kind, false, PIN, nil, function(R)
        local got = record(R)
        for k = 1, math.max(#got, #PIN_RECORD) do
            eq(got[k], PIN_RECORD[k], "record line " .. k)
        end
    end)
end)

t.done()
