-- tests/_test_shadow_assets.lua
-- The book-shadow wedge is a taper (stretched to the book, height rounded up
-- to a bucket) joined to a plank part, painted only where a neighbour leaves
-- it showing. Fake buffers record every copy and blit, so these check which
-- wedge rows land on which screen rows.
package.path = "./?.lua;./?/init.lua;" .. package.path
package.loaded["logger"] = { dbg=function() end, info=function() end,
                             warn=function() end, err=function() end }

local function fakeBuf(name, w, h)
    local b = { name = name, w = w, h = h, copies = {} }
    function b:getWidth() return self.w end
    function b:getHeight() return self.h end
    function b:blitFrom(src, dx, dy, sx, sy, cw, ch)
        self.copies[#self.copies + 1] = { src = src, dy = dy, h = ch }
    end
    function b:free() end
    return b
end
package.loaded["ffi/blitbuffer"] = {
    TYPE_BB8A = 2,
    new = function(w, h) return fakeBuf("wedge", w, h) end,
}
package.loaded["device"] = { screen = { scaleBySize = function(_s, v) return v end } }
local scaled = {}
package.loaded["ffi/mupdf"] = { scaleBlitBuffer = function(src, w, h)
    scaled[#scaled + 1] = { src = src.name, w = w, h = h }
    return fakeBuf(src.name .. "@" .. w .. "x" .. h, w, h)
end }

local SA = dofile("lib/bookshelf_shadow_assets.lua")

local pass, fail = 0, 0
local function ok(cond, msg)
    if cond then pass = pass + 1 else fail = fail + 1; print("FAIL " .. msg) end
end

local function fakeBB()
    local bb = { blits = {} }
    function bb:alphablitFrom(src, dx, dy, sx, sy, w, h)
        self.blits[#self.blits + 1] = { src = src, dx = dx, dy = dy, sx = sx, sy = sy, w = w, h = h }
    end
    return bb
end

-- side 4 wide; plank part 5 rows (wall 3 + below 2); bucket 4
local function set()
    return { up_r = fakeBuf("UP", 4, 50), up_l = fakeBuf("UPL", 4, 50),
             low_r = fakeBuf("LOW", 4, 5), low_l = fakeBuf("LOWL", 4, 5),
             top = "TOP", foot_l = "FL", foot_r = "FR",
             side_w = 4, low = 5, wall = 3, below = 2, above = 1,
             tile = 5, cap = 2, halo = 2, foot = 2, lip = 1, wedges = {}, n_wedges = 0, lows = {} }
end

-- a free-standing wedge: book top 10, floor 30 -> rows 9 (one above the top)
-- to 32 (two below the floor); taper 18 rows, bucketed to 20
do
    local a, bb = set(), fakeBB()
    scaled = {}
    SA.side(bb, a, 100, "right", 10, 30, { { 0, 4, 0, 99 } })
    ok(#bb.blits == 1, "one blit for the whole wedge: " .. #bb.blits)
    local b = bb.blits[1]
    ok(b.dy == 9 and b.h == 23, "rows 9..31: " .. b.dy .. "+" .. b.h)
    ok(b.sy == 2, "the two spare bucket rows cut from the tip: sy " .. b.sy)
    ok(b.dx == 100 and b.sx == 0 and b.w == 4, "right wedge at the edge")
    local w = b.src
    ok(w.h == 25, "joined wedge: 20 taper + 5 plank rows: " .. w.h)
    ok(w.copies[1].src.name == "UP@4x20" and w.copies[1].dy == 0, "taper stretched to the bucket, on top")
    ok(w.copies[2].src.name == "LOW" and w.copies[2].dy == 20, "plank part under it, unscaled")
end

-- heights in the same bucket share one wedge
do
    local a = set()
    scaled = {}
    SA.side(fakeBB(), a, 100, "right", 10, 30, { { 0, 4, 0, 99 } })   -- taper 18
    SA.side(fakeBB(), a, 200, "right", 11, 30, { { 0, 4, 0, 99 } })   -- 17
    SA.side(fakeBB(), a, 300, "right", 12, 30, { { 0, 4, 0, 99 } })   -- 16
    ok(#scaled == 2 and scaled[1].h == 20 and scaled[2].h == 16, "18 and 17 share a stretch, 16 its own")
end

-- the plank part is stretched once for every wedge on the same wall line
do
    local a = set()
    scaled = {}
    SA.side(fakeBB(), a, 100, "right", 10, 30, { { 0, 4, 0, 99 } }, 7)
    SA.side(fakeBB(), a, 200, "right", 16, 30, { { 0, 4, 0, 99 } }, 7)
    local lows = 0
    for _i, sc in ipairs(scaled) do if sc.src == "LOW" then lows = lows + 1 end end
    ok(lows == 1, "one plank stretch for two wedges: " .. lows)
end

-- a left wedge is joined from the mirrored parts, cropped nearest the book
do
    local a, bb = set(), fakeBB()
    SA.side(bb, a, 100, "left", 10, 30, { { 0, 3, 0, 99 } })
    local b = bb.blits[1]
    ok(b.src.copies[1].src.name == "UPL@4x20" and b.dx == 97 and b.sx == 1 and b.w == 3,
       "left wedge: mirrored, near columns")
end

-- the plank part stretches to the row's real wall line
do
    local a, bb = set(), fakeBB()
    SA.side(bb, a, 100, "right", 10, 30, { { 0, 4, 0, 99 } }, 7)
    local w = bb.blits[1].src
    ok(w.copies[2].src.name == "LOW@4x9" and w.copies[1].src.name == "UP@4x16",
       "wall 7 up: plank part 9 rows, taper 14 bucketed to 16")
end

-- paintRow: a tall book, a shorter one touching it, a gap of 2, a third
do
    SA._cache["dg100"] = set()
    local bb = fakeBB()
    local cols = { { x = 10, w = 5, h = 12 }, { x = 15, w = 5, h = 8 }, { x = 22, w = 5, h = 8 } }
    SA.paintRow(bb, 0, 0, cols, { stand_h = 20, width = 40, below = 2 })
    -- book 1's right wedge (edge 15) lies over book 2: only above its top
    local covered = false
    for _i, b in ipairs(bb.blits) do
        if b.dx == 15 and b.src.name == "wedge" and b.dy + b.h > 12 then covered = true end
    end
    ok(not covered, "nothing painted where the shorter neighbour stands")
    -- both sides of the 2px gap paint into it: the wedges overlap
    local from_left, from_right = false, false
    for _i, b in ipairs(bb.blits) do
        if b.dx == 20 and b.w >= 2 then from_left = true end
        if b.dx + b.w == 22 and b.dx <= 20 then from_right = true end
    end
    ok(from_left and from_right, "a narrow gap takes a wedge from each side")
    local tops = 0
    for _i, b in ipairs(bb.blits) do if b.src == "TOP" then tops = tops + 1 end end
    ok(tops == 3, "one halo per book: " .. tops)
end

-- the LAST book still gets its right wedge (no neighbour must not mean
-- "the book to the left")
do
    SA._cache["dg100"] = set()
    local bb = fakeBB()
    local cols = { { x = 10, w = 5, h = 8 }, { x = 15, w = 5, h = 8 } }
    SA.paintRow(bb, 0, 0, cols, { stand_h = 20, width = 40, below = 2 })
    local right_end = false
    for _i, b in ipairs(bb.blits) do
        if b.dx == 20 and b.w == 4 and b.dy < 20 then right_end = true end
    end
    ok(right_end, "the last book's right wedge is painted")
end

-- a shelf end with less room than the wedge: squeezed to fit, not cut off
do
    SA._cache["dg100"] = set()
    local bb = fakeBB()
    SA.paintRow(bb, 0, 0, { { x = 10, w = 5, h = 8 } }, { stand_h = 20, width = 17, below = 2 })
    local squeezed, cut = false, false
    for _i, b in ipairs(bb.blits) do
        if b.dx == 15 and b.src.name == "wedge" then
            if b.src.w == 2 and b.w == 2 and b.sx == 0 then squeezed = true else cut = true end
        end
    end
    ok(squeezed and not cut, "row end: the wedge squeezed into 2px")
end

-- a face-out (foot = its push back) gets the same contact line at its own
-- foot, over the strip up to where the spines stand; the spines keep theirs
do
    SA._cache["dg100"] = set()
    local bb = fakeBB()
    local cols = { { x = 10, w = 5, h = 8 }, { x = 15, w = 9, h = 6, foot = 2 }, { x = 24, w = 5, h = 8 } }
    SA.paintRow(bb, 0, 0, cols, { stand_h = 20, width = 40, below = 2 })
    local fo_w, spines = 0, 0
    for _i, b in ipairs(bb.blits) do
        if b.src == "FL" and b.dy == 18 and b.h == 2 and b.dx >= 15 and b.dx < 24 then fo_w = fo_w + b.w end
        if b.src == "FL" and b.dy == 20 then spines = spines + 1 end
    end
    ok(fo_w == 9, "contact line across the face-out at its foot (row 18, 2 rows): " .. fo_w)
    ok(spines >= 2, "the spines either side keep theirs: " .. spines)
end

-- a stack with a book turned out: its columns replaced by those of the
-- books still lying (empty for a book alone), so its neighbour's wedge runs
-- on into where it stood and nothing marks it; books raised off the foot
-- (lying on the turned one) get no contact line and their wedge no plank
-- part (it tapers to their foot)
do
    SA._cache["dg100"] = set()
    local bb = fakeBB()
    local cols = { { x = 0, w = 5, h = 8 }, { x = 7, w = 5, h = 8, replace = {} } }
    SA.paintRow(bb, 0, 0, cols, { stand_h = 20, width = 40, below = 2 })
    local reach, at_gone = 0, false
    for _i, b in ipairs(bb.blits) do
        local wedge = type(b.src) == "table" and b.src.name == "wedge"
        if wedge and b.dx >= 5 then reach = math.max(reach, b.dx + b.w) end
        if wedge and (b.dx == 12 or b.dx + b.w == 7) then at_gone = true end
        if b.src == "FL" and b.dx >= 7 then at_gone = true end
        if b.src == "TOP" and b.dx == 7 then at_gone = true end
    end
    ok(reach == 9, "the neighbour's wedge runs its whole width into the empty spot: " .. reach)
    ok(not at_gone, "a replaced column still painted")
    ok(#SA.flatten(cols) == 1 and SA.flatten({ cols[1] })[1] == cols[1], "flatten")
    SA._cache["dg100"] = set()
    bb = fakeBB()
    cols = { { x = 10, w = 5, h = 12, foot = 6, raised = true } }
    SA.paintRow(bb, 0, 0, cols, { stand_h = 20, width = 40, below = 2, wall = 3 })
    local feet, low_rows = 0, false
    for _i, b in ipairs(bb.blits) do
        if b.src == "FL" or b.src == "FR" then feet = feet + 1 end
        if type(b.src) == "table" and b.src.name == "wedge" and b.dy + b.h > 14 + 2 then low_rows = true end
    end
    ok(feet == 0, "a contact line under raised books")
    ok(not low_rows, "a raised column's wedge reaches below its foot")
    local joined
    for _i, b in ipairs(bb.blits) do if type(b.src) == "table" and b.src.name == "wedge" then joined = b.src end end
    ok(joined and joined.copies[2] and joined.copies[2].src.name:match("^LOWL?@4x3$"),
       "a raised column's wedge has a plank part of more than its one row: "
       .. tostring(joined and joined.copies[2] and joined.copies[2].src.name))
end

-- the halo runs on over the spine's top row: the page block leaves that
-- row unpainted between its boards for the shadow behind to show
do
    local a, bb = set(), fakeBB()
    SA.top(bb, a, 10, 5, 30)
    local b = bb.blits[1]
    ok(b and b.dy == 29 and b.dy + b.h == 31, "halo rows 29..30, ending one row INTO the book at 30")
end

-- a contact strip shorter than the mask gets the mask STRETCHED to it, so
-- its fade always finishes (cropping cut it off: a flat band, then a step)
do
    local a, bb = set(), fakeBB()
    a.foot_l, a.foot_r, a.foot = fakeBuf("FL", 7, 4), fakeBuf("FR", 7, 4), 4
    a.feet = {}
    scaled = {}
    SA.foot(bb, a, 10, 20, 30, 2, 0, 0)
    local b = bb.blits[1]
    ok(b and b.h == 2 and b.sy == 0 and b.src.name == "FL@7x2", "foot mask stretched to 2 rows: " .. tostring(b and b.src.name))
    SA.foot(fakeBB(), a, 10, 20, 30, 2, 0, 0)
    local n = 0
    for _i, sc in ipairs(scaled) do if sc.src == "FL" then n = n + 1 end end
    ok(n == 1, "stretched once per height: " .. n)
end

-- ── a leaning book (lib/bookshelf_lean) ────────────────────────────────────
-- Its column carries its shape (Lean.shape's fields): which way it
-- leans, how far its sides stand over per pixel up, its top corners' heights,
-- and the runs of columns its top crosses. The shadow follows the book as it
-- stands, both slants: the far side, where the rotation uncovers a sliver of
-- the slot the upright book stood in, gets the shadow open shelf beside a
-- book gets, and nothing is painted over the book itself. A large angle, so
-- the slants are many pixels wide on a small row.
local Lean = dofile("lib/bookshelf_lean.lua")
local function leanSet()
    local a = set()
    a.side_w = 12
    a.up_r, a.up_l = fakeBuf("UP", 12, 50), fakeBuf("UPL", 12, 50)
    a.low_r, a.low_l = fakeBuf("LOW", 12, 5), fakeBuf("LOWL", 12, 5)
    return a
end
local function leanCol(x, w, h, deg)
    local k = Lean.corners(w, h, deg)
    local top = Lean.outline(w, h, deg, math.huge)
    local halo = {}
    local lo, hi = math.min(k.far_top.x, k.near_top.x), math.max(k.far_top.x, k.near_top.x)
    for px = math.ceil(lo - 0.5), math.floor(hi - 0.5) do
        local hh = math.floor(h - top(px) + 0.5)
        local r = halo[#halo]
        if r and r.h == hh then r.w = r.w + 1 else halo[#halo + 1] = { x = x + px, w = 1, h = hh } end
    end
    return { x = x, w = w, h = h, lean = { dir = deg > 0 and "right" or "left", shear = k.shear,
             near_h = math.floor(h - k.near_top.y + 0.5), far_h = math.floor(h - k.far_top.y + 0.5),
             halo = halo } }, k
end
-- How far inside the leaned book a pixel's centre is (negative: outside).
local function depth(k, bx, by, px, py)
    local x, y = px + 0.5 - bx, py + 0.5 - by
    local q = { k.pivot, k.near_top, k.far_top, k.foot }
    local cx, cy = 0, 0
    for _i, c in ipairs(q) do cx, cy = cx + c.x / 4, cy + c.y / 4 end
    local least = math.huge
    for j = 1, 4 do
        local a, b = q[j], q[j % 4 + 1]
        local nx, ny = b.y - a.y, a.x - b.x
        local len = math.sqrt(nx * nx + ny * ny)
        local d = (nx * (x - a.x) + ny * (y - a.y)) / len
        if (nx * (cx - a.x) + ny * (cy - a.y)) < 0 then d = -d end
        least = math.min(least, d)
    end
    return least
end
local function wedgeCover(bb)
    local cov = {}
    for _i, b in ipairs(bb.blits) do
        if type(b.src) == "table" and b.src.name == "wedge" then
            for yy = b.dy, b.dy + b.h - 1 do
                for xx = b.dx, b.dx + b.w - 1 do cov[yy * 1000 + xx] = (cov[yy * 1000 + xx] or 0) + 1 end
            end
        end
    end
    return cov
end
-- The far side, the room and the book itself, for a book leaning by deg
-- between two taller ones, each fl flush with it on the far side (or with a
-- gap there of far_gap px). Returns what failed, or nil.
local function leanRow(deg, far_gap)
    local stand_h, w, h = 120, 10, 100
    local gap = math.floor(Lean.gap(h, 110, deg) + 0.5)
    local cols, L, k = {}, nil, nil
    if deg > 0 then
        L, k = leanCol(30 + far_gap, w, h, deg)
        cols = { { x = 20, w = 10, h = 110 }, L, { x = L.x + w + gap, w = 10, h = 110 } }
    else
        L, k = leanCol(30 + gap, w, h, deg)
        cols = { { x = 20, w = 10, h = 110 }, L, { x = L.x + w + far_gap, w = 10, h = 110 } }
    end
    SA._cache["dg100"] = leanSet()
    local bb = fakeBB()
    SA.paintRow(bb, 0, 0, cols, { stand_h = stand_h, width = 200, below = 2 })
    local cov = wedgeCover(bb)
    local by = stand_h - h
    local far_lo = deg > 0 and (L.x - far_gap) or (L.x + w - 1)
    local far_hi = deg > 0 and (L.x + 2) or (L.x + w + far_gap)
    for py = stand_h - L.lean.far_h + 2, stand_h - 3 do
        for px = math.min(far_lo, far_hi), math.max(far_lo, far_hi) + math.ceil(h * math.abs(k.shear)) do
            local dp = depth(k, L.x, by, px, py)
            local beside = (deg > 0 and px < L.x + w) or (deg < 0 and px >= L.x)
            if dp < -1 and beside and not cov[py * 1000 + px]
                    and px >= cols[1].x + cols[1].w and px < cols[3].x then
                return ("far side: open pixel %d,%d has no shadow"):format(px, py)
            end
        end
    end
    -- The room under the top that leans over it.
    local r0, r1 = (deg > 0) and (L.x + w) or (L.x - gap), (deg > 0) and (L.x + w + gap) or L.x
    for py = stand_h - L.lean.near_h + 3, stand_h - 3 do
        for px = r0, r1 - 1 do
            if depth(k, L.x, by, px, py) < -1 and not cov[py * 1000 + px] then
                return ("room: open pixel %d,%d has no shadow"):format(px, py)
            end
        end
    end
    -- Nothing over the book itself.
    for key, _n in pairs(cov) do
        local py, px = math.floor(key / 1000), key % 1000
        if depth(k, L.x, by, px, py) > 1 then
            return ("a wedge over the book at %d,%d"):format(px, py)
        end
    end
    -- Its halo is over its top as it leans, not where its top stood: over
    -- each column the top crosses, a halo ending one lip into the top there
    -- (the tile may cut a run into several blits).
    local halo_end = {}
    for _i, b in ipairs(bb.blits) do
        if b.src == "TOP" then
            for xx = b.dx, b.dx + b.w - 1 do
                halo_end[xx] = halo_end[xx] or {}
                halo_end[xx][b.dy + b.h] = true
            end
        end
    end
    for _i, p in ipairs(L.lean.halo) do
        for xx = p.x, p.x + p.w - 1 do
            if not (halo_end[xx] and halo_end[xx][stand_h - p.h + 1]) then
                return ("no halo over the leaned top at x %d"):format(xx)
            end
        end
    end
    local far_col = deg > 0 and L.x or (L.x + w - 1)
    if halo_end[far_col] then
        return "a halo over the far side, where the top no longer is"
    end
    -- The book's own far wedge runs down its slanted side: at a row near the
    -- top it starts at the side as it stands there, not at the upright edge.
    local row = stand_h - L.lean.far_h + 4
    local side_x = L.x + k.far_top.x - k.shear * (row + 0.5 - (stand_h - L.lean.far_h))
    local found = false
    for _i, b in ipairs(bb.blits) do
        if type(b.src) == "table" and b.src.name == "wedge" and row >= b.dy and row < b.dy + b.h then
            local edge = (deg > 0) and (b.dx + b.w) or b.dx
            if math.abs(edge - side_x) <= 1.5 then found = true end
        end
    end
    if not found then return ("no wedge from the slanted far side at row %d (side at %.1f)"):format(row, side_x) end
    return nil
end

for _i, case in ipairs({ { 6, 0 }, { -6, 0 }, { 6, 8 }, { -6, 8 }, { 3, 0 } }) do
    local err = leanRow(case[1], case[2])
    ok(err == nil, ("lean %s deg, far gap %d: %s"):format(case[1], case[2], tostring(err)))
end

-- A row with no leaning book paints exactly as it did before leaning books
-- came in: the blits the painter at 15c84aa0 laid for this row (recorded by
-- running that commit's lib/bookshelf_shadow_assets.lua over these fakes),
-- each as "source dx,dy sx,sy wxh". A wedge is named by its size and the
-- masks it was joined from. The row takes the branches an upright row can:
-- a shorter neighbour (the wedge over it), a column whose corners differ
-- (left_h / right_h), a face-out's foot, a raised column with no halo, a book
-- taller than the stand, and room at both ends.
do
    local function tag(src)
        if type(src) ~= "table" then return tostring(src) end
        if src.name ~= "wedge" then return src.name end
        local parts = {}
        for _i, c in ipairs(src.copies) do parts[#parts + 1] = c.src.name end
        return src.w .. "x" .. src.h .. "(" .. table.concat(parts, "+") .. ")"
    end
    local want = {
        "TOP 5,8 0,0 5x2",
        "4x17(UP@4x12+LOW) 10,8 0,2 4x5",
        "2x17(UPL@2x12+LOWL@2x5) 3,8 0,2 2x15",
        "TOP 10,12 0,0 5x2",
        "4x13(UP@4x8+LOW) 15,12 0,2 2x11",
        "TOP 17,10 0,0 5x2",
        "TOP 22,10 0,0 1x2",
        "4x13(UPL@4x8+LOWL) 15,10 2,0 2x13",
        "4x13(UPL@4x8+LOWL) 13,10 0,0 2x3",
        "TOP 23,6 0,0 5x2",
        "TOP 28,6 0,0 3x2",
        "4x17(UP@4x12+LOW) 31,6 0,2 2x15",
        "4x17(UP@4x12+LOW) 33,6 2,2 2x6",
        "4x17(UPL@4x12+LOWL) 19,6 0,2 4x9",
        "4x15(UPL@4x12+LOWL@4x3) 31,11 2,3 2x12",
        "TOP 37,0 0,0 5x2",
        "4x25(UP@4x20+LOW) 42,0 0,2 4x23",
        "4x25(UPL@4x20+LOWL) 33,0 0,2 4x12",
        "FL 3,21 0,0 2x2",
        "FL 5,21 2,0 5x2",
        "FL 10,21 2,0 5x2",
        "FR 15,21 5,0 2x2",
        "FL 15,21 0,0 2x2",
        "FL 17,21 2,0 5x2",
        "FL 22,21 2,0 1x2",
        "FL 23,19 2,0 5x2",
        "FL 28,19 2,0 3x2",
        "FR 31,19 5,0 2x2",
        "FL 37,21 2,0 5x2",
        "FR 42,21 5,0 2x2",
    }
    local cols = {
        { x = 2, w = 5, h = 12 },
        { x = 7, w = 5, h = 8 },
        { x = 14, w = 6, h = 10, left_h = 10, right_h = 6 },
        { x = 20, w = 8, h = 14, foot = 2 },
        { x = 30, w = 4, h = 9, raised = true, no_halo = true },
        { x = 34, w = 5, h = 25 },
    }
    SA._cache["dg100"] = set()
    local bb = fakeBB()
    SA.paintRow(bb, 3, 1, cols, { stand_h = 20, width = 44, below = 2 })
    local got = {}
    for j, b in ipairs(bb.blits) do
        got[j] = string.format("%s %d,%d %d,%d %dx%d", tag(b.src), b.dx, b.dy, b.sx, b.sy, b.w, b.h)
    end
    local first
    for j = 1, math.max(#want, #got) do
        if want[j] ~= got[j] then first = j; break end
    end
    ok(first == nil, first and ("upright rows unchanged: blit %d is %s, was %s"):format(
        first, tostring(got[first]), tostring(want[first])) or "upright rows unchanged")
end

-- A square stack's step columns (FlatStack.shadowColumns: a column per step,
-- tagged with the book on top) paint exactly as before twisted stacks came
-- in: recorded by running 3f04c2ea's lib/bookshelf_shadow_assets.lua over
-- these fakes. A wedge at each step between different books remains.
do
    local function tag(src)
        if type(src) ~= "table" then return tostring(src) end
        if src.name ~= "wedge" then return src.name end
        local parts = {}
        for _i, c in ipairs(src.copies) do parts[#parts + 1] = c.src.name end
        return src.w .. "x" .. src.h .. "(" .. table.concat(parts, "+") .. ")"
    end
    local want = {
        "TOP 5,8 0,0 5x2",
        "4x17(UP@4x12+LOW) 10,8 0,2 3x15",
        "4x17(UP@4x12+LOW) 13,8 3,2 1x7",
        "2x17(UPL@2x12+LOWL@2x5) 3,8 0,2 2x15",
        "4x9(UPL@4x4+LOWL) 10,14 1,0 3x9",
        "4x13(UPL@4x8+LOWL) 13,10 1,0 3x5",
        "4x17(UP@4x12+LOW) 24,6 0,0 2x5",
        "4x17(UPL@4x12+LOWL) 16,6 2,0 2x5",
        "4x13(UP@4x8+LOW) 26,10 0,0 3x5",
        "4x9(UP@4x4+LOW) 29,14 0,0 3x9",
        "TOP 32,11 0,0 5x2",
        "4x13(UP@4x8+LOW) 37,11 0,1 4x12",
        "4x13(UPL@4x8+LOWL) 29,11 1,1 3x12",
        "4x13(UPL@4x8+LOWL) 28,11 0,1 1x4",
        "FL 3,21 0,0 2x2",
        "FL 5,21 2,0 5x2",
        "FR 10,21 5,0 2x2",
        "FL 11,21 0,0 2x2",
        "FL 13,21 2,0 5x2",
        "FL 18,21 2,0 5x2",
        "FL 23,21 2,0 5x2",
        "FL 28,21 2,0 1x2",
        "FR 29,21 5,0 2x2",
        "FL 30,21 0,0 2x2",
        "FL 32,21 2,0 5x2",
        "FR 37,21 5,0 2x2",
    }
    local cols = {
        { x = 2, w = 5, h = 12 },
        { x = 10, w = 3, h = 6, top = 1, foot = 0, no_halo = true },
        { x = 13, w = 2, h = 10, top = 2, foot = 0, no_halo = true },
        { x = 15, w = 6, h = 14, top = 3, foot = 0, no_halo = true },
        { x = 21, w = 2, h = 10, top = 2, foot = 0, no_halo = true },
        { x = 23, w = 3, h = 6, top = 1, foot = 0, no_halo = true },
        { x = 29, w = 5, h = 9 },
    }
    SA._cache["dg100"] = set()
    local bb = fakeBB()
    SA.paintRow(bb, 3, 1, cols, { stand_h = 20, width = 40, below = 2 })
    local got = {}
    for j, b in ipairs(bb.blits) do
        got[j] = string.format("%s %d,%d %d,%d %dx%d", tag(b.src), b.dx, b.dy, b.sx, b.sy, b.w, b.h)
    end
    local first
    for j = 1, math.max(#want, #got) do
        if want[j] ~= got[j] then first = j; break end
    end
    ok(first == nil, first and ("square stack steps unchanged: blit %d is %s, was %s"):format(
        first, tostring(got[first]), tostring(want[first])) or "square stack steps unchanged")
end

-- ── twisted stacks: posed columns ───────────────────────────────────────────
-- posedRow(cols, width) -> the wedge cover (wedgeCover) of a row painted with
-- leanSet's 12 px wedges, stand_h 40.
local function posedRow(cols, width)
    SA._cache["dg100"] = leanSet()
    local bb = fakeBB()
    SA.paintRow(bb, 0, 0, cols, { stand_h = 40, width = width or 80, below = 2 })
    return wedgeCover(bb), bb
end
-- insidePosed(cov, cols) -> "x,y" of a wedge pixel inside what a posed column
-- stands for (its x, from the floor up to its h), or nil.
local function insidePosed(cov, cols)
    for _i, c in ipairs(cols) do
        if c.posed then
            for xx = c.x, c.x + c.w - 1 do
                for yy = 40 - c.h, 39 do
                    if cov[yy * 1000 + xx] then return xx .. "," .. yy end
                end
            end
        end
    end
end

-- Touching columns under one posed book are the steps its skyline is drawn
-- in: no side between them, so no wedge anywhere over the book (its
-- neighbours both shorter, so none of theirs reaches over it either); the
-- same steps under two books keep the wedge at the step between them.
do
    local T = {}
    local function run(t2)
        return {
            { x = 2, w = 5, h = 8 },
            { x = 10, w = 3, h = 14, posed = T, no_halo = true },
            { x = 13, w = 4, h = 20, posed = t2, no_halo = true },
            { x = 17, w = 3, h = 16, posed = t2, no_halo = true },
            { x = 30, w = 5, h = 9 },
        }
    end
    local cov = posedRow(run(T))
    local over
    for yy = 0, 39 do
        for xx = 10, 19 do
            if cov[yy * 1000 + xx] then over = xx .. "," .. yy end
        end
    end
    ok(over == nil, "one posed book's steps: a wedge between them at " .. tostring(over))
    -- Two books: the step between them casts (here over the shorter one).
    local cov2 = posedRow(run({}))
    local seen = false
    for yy = 40 - 20, 40 - 14 - 1 do
        if cov2[yy * 1000 + 12] then seen = true end
    end
    ok(seen, "a step between two posed books lost its wedge")
end

-- A posed book's slanted end (stairs_r on its outermost column): the side's
-- wedge runs up the steps into the gap beside them, above the foot of the
-- ramp too; never over the book.
do
    local T = {}
    local stairs = { { h = 11, d = 0 }, { h = 14, d = -1 }, { h = 17, d = -2 }, { h = 20, d = -3 } }
    local cols = {
        { x = 10, w = 10, h = 20, posed = T, no_halo = true },
        { x = 20, w = 1, h = 17, posed = T, no_halo = true, slant = true },
        { x = 21, w = 1, h = 14, posed = T, no_halo = true, slant = true },
        { x = 22, w = 1, h = 11, posed = T, no_halo = true, slant = true,
          stairs_r = stairs, right_h = 20, left_h = 11 },
    }
    local cov = posedRow(cols)
    local bad = insidePosed(cov, cols)
    ok(bad == nil, "slanted end: a wedge over the book at " .. tostring(bad))
    -- At each step's rows above the ramp's foot (h 11), the wedge starts at
    -- that step's outer edge.
    local missing
    for k = 2, #stairs do
        local yy = 40 - stairs[k].h + 1
        local edge = 23 + stairs[k].d
        if not cov[yy * 1000 + edge] then missing = edge .. "," .. yy end
    end
    ok(missing == nil, "slanted end: no wedge in the gap above the ramp's foot at " .. tostring(missing))
    -- Without its steps the side would start at the ramp's foot.
    cols[4].stairs_r, cols[4].right_h, cols[4].left_h = nil, nil, nil
    local flat = posedRow(cols)
    ok(not flat[(40 - 17 + 1) * 1000 + 21], "slanted end: the steps made no difference")
end

-- A taller column facing a posed book's slanted end (a tall spine beside a
-- twisted pile's pivot end): above the corner the room already reaches the
-- corner, so the wedge over the steps and the book beyond starts there,
-- each part over its own column; none lands inside the book, and the wedge
-- still shows over the book's top above it. Both ends, flush and with gaps.
do
    local function slanted(right, gap)
        local T = {}
        local cols
        if right then
            cols = {
                { x = 10, w = 10, h = 20, posed = T, no_halo = true },
                { x = 20, w = 1, h = 17, posed = T, no_halo = true, slant = true },
                { x = 21, w = 1, h = 14, posed = T, no_halo = true, slant = true },
                { x = 22, w = 1, h = 11, posed = T, no_halo = true, slant = true, right_h = 20, left_h = 11,
                  stairs_r = { { h = 11, d = 0 }, { h = 14, d = -1 }, { h = 17, d = -2 }, { h = 20, d = -3 } } },
                { x = 23 + gap, w = 6, h = 35 },
            }
        else
            cols = {
                { x = 21 - gap, w = 6, h = 35 },
                { x = 27, w = 1, h = 11, posed = T, no_halo = true, slant = true, left_h = 20, right_h = 11,
                  stairs_l = { { h = 11, d = 0 }, { h = 14, d = 1 }, { h = 17, d = 2 }, { h = 20, d = 3 } } },
                { x = 28, w = 1, h = 14, posed = T, no_halo = true, slant = true },
                { x = 29, w = 1, h = 17, posed = T, no_halo = true, slant = true },
                { x = 30, w = 10, h = 20, posed = T, no_halo = true },
            }
        end
        return cols
    end
    for _, right in ipairs({ true, false }) do
        for _, gap in ipairs({ 0, 3, 6 }) do
            local what = (right and "right" or "left") .. " end, gap " .. gap
            local cols = slanted(right, gap)
            local cov = posedRow(cols, 60)
            local bad = insidePosed(cov, cols)
            ok(bad == nil, "tall beside a slanted end (" .. what .. "): a wedge inside the book at " .. tostring(bad))
            -- On the row above the book's top, the tall column's wedge (12
            -- px) runs on unbroken over the steps and the book.
            local tall = right and cols[5] or cols[1]
            local open
            for k = 0, 11 do
                local xx = right and (tall.x - 1 - k) or (tall.x + tall.w + k)
                if not cov[19 * 1000 + xx] then open = xx; break end
            end
            ok(open == nil, "tall beside a slanted end (" .. what .. "): no wedge over the book's top at x "
                .. tostring(open))
        end
    end
end

-- Past a posed neighbour shorter than the book beside it, the wedge shows
-- over the whole run of its steps (each a pixel or so across), not just the
-- first: the wall over the book's top beyond the first step is not bare.
do
    local T = {}
    local cols = {
        { x = 2, w = 8, h = 30 },
        { x = 10, w = 1, h = 12, posed = T, no_halo = true },
        { x = 11, w = 1, h = 11, posed = T, no_halo = true },
        { x = 12, w = 9, h = 10, posed = T, no_halo = true },
    }
    local cov = posedRow(cols)
    local bad = insidePosed(cov, cols)
    ok(bad == nil, "over a posed run: a wedge over the book at " .. tostring(bad))
    -- The row just over each step's top, across the wedge's 12 px.
    local open
    for _i, c in ipairs(cols) do
        if c.posed then
            for xx = c.x, math.min(c.x + c.w, 10 + 12) - 1 do
                if not cov[(40 - c.h - 1) * 1000 + xx] then open = xx end
            end
        end
    end
    ok(open == nil, "over a posed run: the wedge stops short, open at x " .. tostring(open))
    -- Past the last step, open wall (the row's end here, or an end face out
    -- in the air): the wedge goes on over it above that step, as far as it
    -- reaches.
    local past
    for xx = 21, 10 + 12 - 1 do
        if not cov[(40 - 10 - 3) * 1000 + xx] then past = xx end
    end
    ok(past == nil, "over a posed run: the wedge stops at its last step, open at x " .. tostring(past))
end

-- A leaning spine beside a twisted stack, leaning away from it, taller: its
-- wedge lies in the gap and over the stack's posed steps above them (both
-- parts), and the stack's own side wedge runs into the gap; nothing lands
-- inside a posed column.
do
    local T = {}
    local L = leanCol(2, 10, 30, -6)
    local cols = {
        L,
        { x = 18, w = 3, h = 14, posed = T, no_halo = true },
        { x = 21, w = 8, h = 16, posed = T, no_halo = true },
        { x = 29, w = 2, h = 12, posed = T, no_halo = true },
    }
    local cov = posedRow(cols, 60)
    local bad = insidePosed(cov, cols)
    ok(bad == nil, "lean beside posed: a wedge over the stack at " .. tostring(bad))
    local gap, over = false, false
    for yy = 0, 39 do
        for xx = 12, 17 do if cov[yy * 1000 + xx] then gap = true end end
        if yy < 40 - 16 then
            for xx = 18, 28 do if cov[yy * 1000 + xx] then over = true end end
        end
    end
    ok(gap, "lean beside posed: no wedge in the gap")
    ok(over, "lean beside posed: no wedge over the shorter posed steps")
end

-- A mirrored row (a right-to-left UI) hands the painter its columns where
-- the books are drawn: in order left to right, each at x' = width - x - w, a
-- leaning book's shape the mirror of its own (Lean.shape at x' and -deg),
-- left_h and right_h swapped. paintRow then lays the row's shadow as the
-- mirror image of the row's, pixel for pixel: which mask and which of its
-- pixels, counted from the book's side, lands on each. The spine row relies
-- on it (SpineShelf.rowWidget); a negative control (the lean not turned
-- round) keeps the check from passing on nothing.
do
    local Lean = dofile("lib/bookshelf_lean.lua")
    local SIDE, CAP = 6, 2
    local function mset()
        return { up_r = fakeBuf("UP", SIDE, 60), up_l = fakeBuf("UPL", SIDE, 60),
                 low_r = fakeBuf("LOW", SIDE, 5), low_l = fakeBuf("LOWL", SIDE, 5),
                 top = "TOP", foot_l = "FL", foot_r = "FR",
                 side_w = SIDE, low = 5, wall = 3, below = 2, above = 1,
                 tile = 5, cap = CAP, halo = 2, foot = 2, lip = 1, wedges = {}, n_wedges = 0, lows = {} }
    end
    -- tokens(bb) -> { ["x,y"] = "tok|tok" }: what lands on each pixel.
    local function tokens(bb)
        local px = {}
        for _, b in ipairs(bb.blits) do
            for k = 0, b.w - 1 do
                for r = 0, b.h - 1 do
                    local row, tok = b.sy + r
                    if type(b.src) == "table" and b.src.name == "wedge" then
                        local left = b.src.copies[#b.src.copies].src.name:sub(1, 4) == "LOWL"
                        local col = b.sx + k
                        tok = "W" .. b.src.w .. "x" .. b.src.h .. ":" .. (left and (b.src.w - 1 - col) or col)
                              .. ":" .. row
                    elseif b.src == "TOP" then
                        tok = "T:" .. row
                    elseif b.src == "FL" then
                        tok = (b.sx < CAP) and ("Fcap:" .. (CAP - (b.sx + k)) .. ":" .. row) or ("Fmid:" .. row)
                    elseif b.src == "FR" then
                        tok = "Fcap:" .. (k + 1) .. ":" .. row
                    else
                        tok = "?" .. tostring(b.src)
                    end
                    local key = (b.dx + k) .. "," .. (b.dy + r)
                    px[key] = px[key] or {}
                    px[key][#px[key] + 1] = tok
                end
            end
        end
        local out = {}
        for key, l in pairs(px) do
            table.sort(l)
            out[key] = table.concat(l, "|")
        end
        return out
    end
    local function mirrorShape(L, W, turn)
        if not L then return nil end
        local halo = {}
        for i = #L.halo, 1, -1 do
            local r = L.halo[i]
            halo[#halo + 1] = { x = W - r.x - r.w, w = r.w, h = r.h }
        end
        local dir, shear = L.dir, L.shear
        if turn then dir, shear = (L.dir == "right") and "left" or "right", -L.shear end
        return { dir = dir, shear = shear, near_h = L.near_h, far_h = L.far_h, halo = halo }
    end
    local function mirrorCols(cols, W, turn)
        local out = {}
        for i = #cols, 1, -1 do
            local c, m = cols[i], {}
            for k, v in pairs(c) do m[k] = v end
            m.x = W - c.x - c.w
            m.left_h, m.right_h = c.right_h, c.left_h
            m.lean = mirrorShape(c.lean, W, turn)
            out[#out + 1] = m
        end
        return out
    end
    -- The shape itself: its mirror is the shape where the mirror stands.
    local shapes_bad = 0
    for _, deg in ipairs({ 0.8, 1.17, 1.5, 2.0, -0.8, -1.4, -2.0 }) do
        for _, c in ipairs({ { 370, 25, 245 }, { 401, 31, 212 }, { 10, 12, 260 } }) do
            local a = mirrorShape(Lean.shape(c[1], c[2], c[3], deg), 1000, true)
            local b = Lean.shape(1000 - c[1] - c[2], c[2], c[3], -deg)
            local same = a.dir == b.dir and a.shear == b.shear and a.near_h == b.near_h
                         and a.far_h == b.far_h and #a.halo == #b.halo
            for k = 1, #a.halo do
                same = same and a.halo[k].x == b.halo[k].x and a.halo[k].w == b.halo[k].w
                       and a.halo[k].h == b.halo[k].h
            end
            if not same then shapes_bad = shapes_bad + 1 end
        end
    end
    ok(shapes_bad == 0, "mirror: a lean's shape mirrored is not the shape where it is drawn (" .. shapes_bad .. ")")
    local W, STAND = 300, 200
    local function col(x, w, h, deg, foot)
        local c = { x = x, w = w, h = h, foot = foot }
        if deg then c.lean = Lean.shape(x, w, h, deg) end
        return c
    end
    local rows = {
        { "upright, gaps, a face-out", false, { col(20, 25, 180), col(45, 20, 150), col(80, 30, 170, nil, 4),
                                                col(110, 22, 120), col(140, 25, 190) } },
        { "a right lean onto a taller book", true, { col(20, 25, 180), col(45, 25, 160, 1.6), col(76, 25, 190),
                                                     col(101, 20, 140) } },
        { "a left lean onto a shorter book", true, { col(30, 25, 150), col(60, 25, 185, -1.4), col(85, 25, 170) } },
        { "leans facing away beside a stack's corners", true, { col(20, 25, 170, -1.2),
              { x = 50, w = 40, h = 60, left_h = 60, right_h = 45 }, col(95, 25, 175, 1.8), col(126, 25, 160) } },
        { "leans at both row ends", true, { col(4, 25, 180, -1.0), col(35, 25, 175), col(250, 25, 180, 1.0) } },
    }
    local function paint(cols)
        local a = mset()
        local had = SA.get
        SA.get = function() return a end
        local bb = fakeBB()
        SA.paintRow(bb, 0, 0, cols, { stand_h = STAND, width = W, below = 2, wall = 3 })
        SA.get = had
        return tokens(bb)
    end
    -- differ(ta, tb) -> pixels, differing: tb against ta flipped about the row.
    local function differ(ta, tb)
        local n, d, seen = 0, 0, {}
        for key, la in pairs(ta) do
            n = n + 1
            local x, y = key:match("(-?%d+),(-?%d+)")
            local mk = (W - 1 - tonumber(x)) .. "," .. y
            seen[mk] = true
            if la ~= (tb[mk] or "") then d = d + 1 end
        end
        for key in pairs(tb) do if not seen[key] then d = d + 1 end end
        return n, d
    end
    for _, r in ipairs(rows) do
        local name, leaning, cols = r[1], r[2], r[3]
        local ta = paint(cols)
        local n, d = differ(ta, paint(mirrorCols(cols, W, true)))
        ok(n > 1000, "mirror, " .. name .. ": too few shadow pixels to tell (" .. n .. ")")
        ok(d == 0, "mirror, " .. name .. ": " .. d .. " of " .. n .. " pixels differ from the mirror image")
        -- The negative control: a lean not turned round differs.
        local _, dn = differ(ta, paint(mirrorCols(cols, W, false)))
        if leaning then
            ok(dn > 0, "mirror, " .. name .. ": a lean not turned round paints the same: the check sees nothing")
        else
            ok(dn == 0, "mirror, " .. name .. ": an upright row differs with nothing to turn round")
        end
    end
end

-- no C blitter: nothing painted, and reported done
do
    local bb = fakeBB()
    function bb:canUseCbb() return false end
    ok(SA.paintRow(bb, 0, 0, { { x = 0, w = 5, h = 8 } }, { stand_h = 20, width = 40 }) == true
       and #bb.blits == 0, "no C blitter: no blits, done")
end

print(string.format("shadow assets: %d pass, %d fail", pass, fail))
if fail > 0 then os.exit(1) end
