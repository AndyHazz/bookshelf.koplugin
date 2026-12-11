-- bookshelf_lean.lua
-- Untidy shelf, Spines: now and then a standing spine leans over
-- onto its neighbour, the way books do on a shelf that is not quite full.
-- This module is the geometry and the drawing; the planner decides where the
-- room goes and the spine slot paints with it.
--
-- ── THE MODEL ───────────────────────────────────────────────────────────────
--
--   wish    <- a hash of the book's path: about one book in ONE_IN wishes to
--              lean, to one side, by MIN_DEG..MAX_DEG. The path alone, so a
--              book leans the same way on every page and after a restart.
--              At the end of a run more of them do (pickEnd), inward.
--   lean    <- the shelf order grants a wish or not (resolve): a book leans
--              only onto a standing spine or a face-out beside it on its
--              row, one that is not leaning itself.
--   room    <- real contact. A book tipped by angle a about its foot on the
--              lean side moves its top over by h * sin(a). Against a taller
--              support the top corner meets its face, so that is the gap;
--              against a shorter one its face rests on the support's top
--              corner, h_support * tan(a) out. An existing gap (a group's or a
--              face-out's) is bridged by the angle that spans it exactly.
--   paint   <- a true rotation of the upright render about the pivot corner,
--              which stays on the plank; edges are soft, and nothing is
--              invented around the book (no shadow of its own).

local Lean = {}

-- About one book in ONE_IN wishes to lean.
Lean.ONE_IN = 3
-- At the end of a run (pickEnd), one in END_ONE_IN of the rest as well.
Lean.END_ONE_IN = 2
-- Degrees: the range a wish is drawn from. An existing gap may be bridged
-- from BRIDGE_MIN_DEG up to MAX_DEG, so a narrow gap still gets its lean.
Lean.MIN_DEG = 1.5
Lean.MAX_DEG = 3.5
Lean.BRIDGE_MIN_DEG = 0.8

-- ── wish ────────────────────────────────────────────────────────────────────

-- The hash SpineShelf.randomPick uses (Park-Miller over the path's bytes),
-- kept below 2^53 at every step so LuaJIT's doubles and Lua 5.3's integers
-- agree. It starts from its own seed and runs one round more, so a face-out
-- "random" pick with the same one_in does not pick the same books: those
-- would all be face-outs, which never lean, and leave no spine wishing to.
local PM_M = 2147483647
local LEAN_SEED = 0x4C45414E
local function _pmStep(h) return (h * 48271) % PM_M end

local function _hash(fp)
    local h = LEAN_SEED % PM_M + 1
    for i = 1, #fp do h = (h * 131 + fp:byte(i)) % PM_M end
    for _i = 1, 4 do h = _pmStep(h) end
    return h
end

-- _deg(h) -> the side and the degrees a wish drawn at h leans by.
local function _deg(h)
    h = _pmStep(h)
    local sign = (h % 2 == 0) and 1 or -1
    h = _pmStep(h)
    return sign, Lean.MIN_DEG + (Lean.MAX_DEG - Lean.MIN_DEG) * ((h % 1201) / 1200)
end

-- pick(fp) -> signed degrees (negative leans left, its top to the left), or
-- nil for a book that stands upright (and for a path that is not a string).
function Lean.pick(fp)
    if type(fp) ~= "string" then return nil end
    local h = _hash(fp)
    if h % Lean.ONE_IN ~= 0 then return nil end
    local sign, d = _deg(h)
    return sign * d
end

-- pickEnd(fp) -> degrees (positive), or nil: the wish of a book standing at
-- the end of a run (the planner's leanRows says which those are), which
-- leans inward, onto the one neighbour that holds it up, whichever side it
-- wished. Every book pick() leans wishes here too, by its own angle; of the
-- rest, one in END_ONE_IN, drawn further along the same hash. The path
-- alone, as pick's.
function Lean.pickEnd(fp)
    if type(fp) ~= "string" then return nil end
    local h = _hash(fp)
    if h % Lean.ONE_IN ~= 0 then
        h = _pmStep(_pmStep(_pmStep(h)))
        if h % Lean.END_ONE_IN ~= 0 then return nil end
    end
    local _sign, d = _deg(h)
    return d
end

-- ── contact ─────────────────────────────────────────────────────────────────

-- gap(h_lean, h_support, deg) -> px between the leaning book's foot and its
-- support (the side of deg does not matter). Which contact holds turns on
-- where the top corner is: at height h_lean * cos(a), below the support's
-- top it touches the face, above it the face rests on the support's corner.
-- The two agree where they meet, so the room never jumps.
function Lean.gap(h_lean, h_support, deg)
    local a = math.rad(math.abs(deg))
    if h_support >= h_lean * math.cos(a) then
        return h_lean * math.sin(a)
    end
    return h_support * math.tan(a)
end

-- _solve(gap, h_lean, h_support) -> degrees (positive) at which the lean
-- spans exactly `gap`, or nil when no angle can. The top corner against the
-- face first; if at that angle the corner is still above the support, the
-- face rests on the support's corner instead. gap() grows with the angle,
-- so only one of the two can be right.
local function _solve(gap, h_lean, h_support)
    if not (gap > 0 and h_lean > 0 and h_support > 0) or gap > h_lean then return nil end
    local a = math.asin(gap / h_lean)
    if h_support < h_lean * math.cos(a) then
        a = math.atan(gap / h_support)
    end
    return math.deg(a)
end

-- solveDeg(gap, h_lean, h_support) -> degrees (positive) that bridge exactly
-- `gap`, or nil when that angle is outside BRIDGE_MIN_DEG..MAX_DEG.
function Lean.solveDeg(gap, h_lean, h_support)
    local d = _solve(tonumber(gap) or 0, tonumber(h_lean) or 0, tonumber(h_support) or 0)
    if d and d >= Lean.BRIDGE_MIN_DEG and d <= Lean.MAX_DEG then return d end
    return nil
end

-- ── which wishes the shelf grants ───────────────────────────────────────────

-- What a book may lean on: a standing spine or a face-out. Never a lay-flat
-- stack, a series box, a group or an ornament, and never the bare plank.
local SUPPORTS = { spine = true, face = true }

-- _lean(seq, i, j, d) -> the lean of seq[i] onto seq[j] at the wished d, or
-- nil when the support or the geometry will not have it.
local function _lean(seq, i, j, d)
    local e, s = seq[i], seq[j]
    if not (s and SUPPORTS[s.kind]) then return nil end
    local h_lean, h_sup = tonumber(e.h) or 0, tonumber(s.h) or 0
    if h_lean <= 0 or h_sup <= 0 then return nil end
    -- The gap already between the two: before the support for a right lean,
    -- before the leaner for a left one (never the gap on the far side).
    local existing
    if j > i then existing = s.gap_before else existing = e.gap_before end
    existing = tonumber(existing) or 0
    local a, room, bridged
    if existing > 0 then
        -- Bridge it at whatever angle spans it, adding no room of its own.
        a = Lean.solveDeg(existing, h_lean, h_sup)
        room, bridged = existing, true
    else
        -- Room comes in whole pixels; the angle is nudged to the room so the
        -- corner meets the support rather than stopping short of it or
        -- sinking into it. Under a pixel of room is no lean at all.
        room = math.floor(Lean.gap(h_lean, h_sup, d) + 0.5)
        if room < 1 then return nil end
        a = _solve(room, h_lean, h_sup)
        bridged = false
    end
    if not a then return nil end
    -- Resting on a shorter book: the top must not tip past its far edge.
    if h_lean * math.sin(math.rad(a)) > room + (tonumber(s.w) or 0) + 1e-9 then return nil end
    return { deg = d > 0 and a or -a, gap = bridged and 0 or room, support = j, bridged = bridged }
end

-- onto(seq, i, j, d) -> the lean of seq[i] onto its neighbour seq[j] at the
-- wished d (signed toward j), as resolve grants one ({ deg, gap, support,
-- bridged }), or nil when the support or the geometry will not have it.
-- seq as resolve's (only i and j are read). For the planner's run ends,
-- which it settles itself (SpineShelf.leanRows).
function Lean.onto(seq, i, j, d)
    return _lean(seq, i, j, d)
end

-- resolve(seq) -> leans: seq[i] = { fp, w, h, kind, gap_before } in shelf
-- order (kind "spine", "face", "flat", "box", "group" or "ornament";
-- gap_before the room already before the entry); leans[i] = { deg, gap,
-- support, bridged } for each entry that leans, gap the room to add before
-- the support (right lean) or before the leaner (left lean), 0 with bridged
-- when an existing gap is used. Rows are not known here: Lean.trim drops the
-- leans whose support lands on another row once the rows are filled.
--
-- One at a time: no book rests on a leaning book, a support may hold one
-- from each side, and where two neighbours wish to lean onto each other the
-- earlier in shelf order wins.
--
-- Not the last word on the shelf: the planner (SpineShelf.leanBase) keeps
-- a lean granted here only where its support does not itself wish to lean
-- the same way. Along a line of books all wishing one way, which of them
-- this grants depends on where the list starts, and the page map plans the
-- whole shelf while the render plans from the page's first book: unless
-- every kept lean is settled by its two books alone, the two break pages in
-- different places. That cut is what keeps them agreeing; it is not
-- something to fold away here.
function Lean.resolve(seq)
    local n = #seq
    local wish = {}
    for i = 1, n do
        -- Asked through the module table, so a rig or a test can force wishes.
        if seq[i].kind == "spine" then wish[i] = Lean.pick(seq[i].fp) end
    end
    local leans = {}
    -- Right leans first, from the far end: a book can rest on its right-hand
    -- neighbour only if that one is not leaning right itself. A neighbour
    -- wishing left, back onto it, loses to the earlier book, so it does not
    -- count here (it is turned down below if this lean stands).
    for i = n, 1, -1 do
        local d = wish[i]
        if d and d > 0 and not leans[i + 1] then leans[i] = _lean(seq, i, i + 1, d) end
    end
    -- Then left leans in shelf order, with the left-hand neighbour already
    -- settled: a book leaning either way is no support.
    for i = 1, n do
        local d = wish[i]
        if d and d < 0 and i > 1 and not leans[i - 1] then leans[i] = _lean(seq, i, i - 1, d) end
    end
    return leans
end

-- trim(seq, leans, first, last) -> px of room removed: drops (in place) the
-- leans of entries first..last whose support is outside that row. Done after
-- the fill, so a row only gets shorter and nothing has to be laid out again.
function Lean.trim(seq, leans, first, last)
    local room = 0
    for i = first, math.min(last, #seq) do
        local l = leans[i]
        if l and (l.support < first or l.support > last) then
            room = room + (l.gap or 0)
            leans[i] = nil
        end
    end
    return room
end

-- ── outline ─────────────────────────────────────────────────────────────────

-- corners(w, h, deg) -> where the leaned book's corners are, and how its
-- sides slope: { pivot, foot, far_top, near_top, shear }, each corner
-- { x = , y = } in the frame outline() uses (x from the upright book's left
-- edge, y down from its upright top, the plank at h). The pivot is the foot
-- on the lean side, which stays where it was; foot is the other one, lifted
-- off the plank; near_top is the top corner over the room it leans across,
-- far_top the one over its far side. shear is how far its sides stand over
-- for each pixel of height, tan of the angle, signed as deg: the shelf's
-- shadow follows the sides with it (lib/bookshelf_shadow_assets).
function Lean.corners(w, h, deg)
    local a = math.rad(math.abs(deg))
    local s, c = math.sin(a), math.cos(a)
    -- A right lean; a left one is its mirror image.
    local k = {
        pivot    = { x = w, y = h },
        foot     = { x = w - w * c, y = h - w * s },
        far_top  = { x = w - w * c + h * s, y = h - w * s - h * c },
        near_top = { x = w + h * s, y = h - h * c },
    }
    if deg < 0 then
        for _, p in pairs(k) do p.x = w - p.x end
    end
    k.shear = (deg < 0 and -1 or 1) * s / c
    return k
end

-- outline(w, h, deg, gap) -> function(x) -> top_y or nil: the top of the
-- leaned book's silhouette in pixel column x, for the shelf's shadow, over
-- every column it reaches: the far side, where the rotation uncovers a sliver
-- of the slot the upright book stood in, the book's own columns, and the
-- room it leans across. x is counted from the upright book's left edge (the
-- frame paint() draws in), so the room is columns w .. w+gap-1 for a right
-- lean and -gap .. -1 for a left one; top_y counts down from the upright
-- book's top, the plank at h. gap is the room actually there, an existing
-- gap's when the lean bridges one; past it is the support. nil where the
-- book does not reach.
function Lean.outline(w, h, deg, gap)
    local a = math.rad(math.abs(deg))
    local s, c = math.sin(a), math.cos(a)
    local right = deg > 0
    -- The leaned book's upper edge, from its far side over to the support,
    -- heights above the plank, d measured from the pivot toward the support:
    -- its lifted foot (x1, y1) up the far side to the top's far corner (x2,
    -- y2), across the top to the corner nearest the support (x3, y3). A thin
    -- book shows its far side in the room too; a wider one only its top.
    local x1, y1 = -w * c, w * s
    local x2, y2 = -w * c + h * s, w * s + h * c
    local x3, y3 = h * s, h * c
    return function(x)
        local d = right and (x + 0.5 - w) or -(x + 0.5)
        if d <= x1 or d > x3 or (d > 0 and d >= gap) then return nil end
        local top
        if d <= x2 then
            top = y1 + (y2 - y1) * (d - x1) / (x2 - x1)
        else
            top = y2 + (y3 - y2) * (d - x2) / (x3 - x2)
        end
        return h - top
    end
end

-- ── paint ───────────────────────────────────────────────────────────────────
--
-- Three shears make a rotation (Paeth): x by -tan(t/2), y by sin(t), x by
-- -tan(t/2) again. Each moves whole rows (or columns) of the stage before by
-- a fraction of a pixel, which blitbuffer can do in bulk: a copy at the whole
-- part and a mix (addblit) of the copy one further on by the fraction.
--
-- The shears run on premultiplied colour, every byte of a pixel alike: each
-- pane is looked at as plain bytes (a grey view as many bytes wide as its
-- rows), so the bulk mix mixes alpha with the colour, and a linear mix of
-- premultiplied bytes is exact for both. The ends of each line and any
-- see-through pixels inside the book (the notch between a spine top's ears
-- in a see-through render) then need no pixel of their own: nothing is read
-- or set one pixel at a time.
--
-- The sprite is wanted straight (not premultiplied), so it can go over
-- anything at the end with one alphablitFrom, ground or wallpaper, in day or
-- night (an inverted target inverts a straight colour correctly; a
-- premultiplied one it does not). Only partly covered pixels differ between
-- the two, and those lie near the book's edge (a see-through render's open
-- pixels are in its top and bottom rows): so the colour is divided by the
-- alpha again in a band along the edge only, from Lean._unpm_out px outside
-- the book's outline to Lean._unpm_in px inside its solid part. Inside that
-- the book is solid, where premultiplied and straight are the same bytes;
-- outside it nothing is. Alpha comes out exactly as a straight mix would
-- give it, colour within a level of it (two rounds, not one).

-- Shifts are taken to a sixteenth of a pixel (finer than e-ink's sixteen
-- greys can show an edge move), so neighbouring lines share one and move
-- together in a single blit: a row's shift changes by only tan(t/2) a row.
local SUBPX = 16
local function _q(off) return math.floor(off * SUBPX + 0.5) / SUBPX end

local floor, ceil, abs, min, max = math.floor, math.ceil, math.abs, math.min, math.max

-- The unpremultiply band, px inside the solid part and outside the outline
-- (read per call; the tests widen them to cover the whole sprite, which must
-- give the same bytes), and whether to call the C blitter straight. Below 3
-- and 2 a sharp lean can leave a partly covered pixel outside the band.
Lean._unpm_in = 3
Lean._unpm_out = 2
Lean._direct = true
-- A see-through render's open pixels sit in its top and bottom rows; up to
-- CAP rows of them at either end keep the band narrow down the sides.
local CAP = 8

-- ── platform seam ──
-- Set up on the first render, not at load: the planner's tests load this
-- module with no blitbuffer at all. BB is ffi/blitbuffer (or a test's
-- stand-in, with bytes in a 0-based table); the rest is only there under
-- LuaJIT with KOReader's blitbuffer loaded.
local BB, ffi, CBB, PBB, U8P, MEMCMP
local function _seam()
    if BB then return end
    BB = require("ffi/blitbuffer")
    local ok_ffi, f = pcall(require, "ffi")
    if not ok_ffi then return end
    ffi = f
    U8P = ffi.typeof("uint8_t *")
    -- KOReader declares memcmp already (ffi/posix_h); a second cdef throws.
    pcall(ffi.cdef, "int memcmp(const void *s1, const void *s2, size_t n);")
    MEMCMP = pcall(function() return ffi.C.memcmp end)
    -- Only with KOReader's blitbuffer cdefs loaded, not under a stand-in.
    local okp, p = pcall(ffi.typeof, "BlitBuffer *")
    if okp and ffi.loadlib then
        local okl, lib = pcall(ffi.loadlib, "blitbuffer")
        if okl and lib then CBB, PBB = lib, p end
    end
end
-- A buffer's bytes, indexed from 0.
local function _bytes(bb)
    if ffi and type(bb.data) == "cdata" then return ffi.cast(U8P, bb.data) end
    return bb.data
end
-- A grey view of a pane bpp times as wide, over the same bytes.
local function _view(pane, bpp)
    return BB.new(pane:getWidth() * bpp, pane:getHeight(), BB.TYPE_BB8, pane.data, pane.stride)
end
-- n bytes from base[off] all 0xFF.
local function _all255(base, off, n)
    if base[off] ~= 255 then return false end
    if n == 1 then return true end
    if MEMCMP and type(base) == "cdata" then return ffi.C.memcmp(base + off, base + off + 1, n - 1) == 0 end
    for i = off + 1, off + n - 1 do if base[i] ~= 255 then return false end end
    return true
end
-- Whether blitbuffer uses its C blitter, and whether to call it straight.
local function _cbb() return BB:getUseCBB() and true or false end
local function _direct() return (CBB and Lean._direct and _cbb()) and true or false end
-- A call straight into C skips blitbuffer's clipping: only when it is all
-- inside both buffers.
local function _inside(d, s, dx, dy, sx, sy, w, h)
    return dx >= 0 and dy >= 0 and sx >= 0 and sy >= 0 and w > 0 and h > 0
       and dx + w <= d.w and dy + h <= d.h and sx + w <= s.w and sy + h <= s.h
end
local function _cp(d, s, pd, ps, dx, dy, sx, sy, w, h)
    if pd and _inside(d, s, dx, dy, sx, sy, w, h) then CBB.BB_blit_to(ps, pd, dx, dy, sx, sy, w, h)
    else d:blitFrom(s, dx, dy, sx, sy, w, h) end
end
-- The mix as a byte, f8: addblitFrom turns intensity * 255 into a byte by
-- truncation, and the half keeps it on f8 through any rounding on the way.
local function _add(d, s, pd, ps, dx, dy, sx, sy, w, h, f8)
    if pd and _inside(d, s, dx, dy, sx, sy, w, h) then CBB.BB_add_blit_from(pd, ps, dx, dy, sx, sy, w, h, f8)
    else d:addblitFrom(s, dx, dy, sx, sy, w, h, (f8 + 0.5) / 255) end
end

-- ── where the book is solid ──
-- _scanDepth(base, stride, x0, w, h, bpp) -> how far in (px, +1) the book's
-- deepest not-solid pixel lies, every pixel read: the exact fallback.
local function _scanDepth(base, stride, x0, w, h, bpp)
    local depth = 0
    for y = 0, h - 1 do
        local i0 = y * stride + x0 * bpp + bpp - 1
        for x = 0, w - 1 do
            if base[i0 + x * bpp] ~= 255 then
                local d = min(x, w - 1 - x, y, h - 1 - y) + 1
                if d > depth then depth = d end
            end
        end
    end
    return depth
end
-- _margins(book, bx, w, h, ty, rgb, bpp) -> mT, mB, mL, mR: the book less
-- these is solid; 0, 0, 0, 0 for a wholly solid one. With the C blitter: a
-- copy of the book with its colour made white, keeping its alpha, is all
-- 0xFF bytes where it is solid, so whole rows compare at once.
local function _margins(book, bx, w, h, ty, rgb, bpp)
    if _cbb() then
        local tmp = BB.new(w, h, ty)
        tmp:blitFrom(book, 0, 0, bx, 0, w, h)
        local white = BB.new(w, h, BB.TYPE_BB8)
        white:fill(BB.COLOR_WHITE)
        if rgb then tmp:alphablitFrom(white, 0, 0, 0, 0, w, h)
        else tmp:blitFrom(white, 0, 0, 0, 0, w, h) end
        white:free()
        -- Rows are stride bytes apart; each row's w * bpp bytes are compared.
        local base, row, stride = _bytes(tmp), w * bpp, tonumber(tmp.stride)
        local function rows(y, n)
            if stride == row then return _all255(base, y * stride, n * row) end
            for r = y, y + n - 1 do
                if not _all255(base, r * stride, row) then return false end
            end
            return true
        end
        if rows(0, h) then
            tmp:free()
            return 0, 0, 0, 0
        end
        local t, b = 0, 0
        while t < CAP and t < h and not rows(t, 1) do t = t + 1 end
        while b < CAP and t + b < h and not rows(h - 1 - b, 1) do b = b + 1 end
        local solid = t + b < h and rows(t, h - t - b)
        tmp:free()
        if solid then return t, b, 0, 0 end
    end
    local d = _scanDepth(_bytes(book), tonumber(book.stride), bx, w, h, bpp)
    return d, d, d, d
end

-- ── straight colour again, in the band ──
-- _quad(...) -> the book's rectangle (columns bx..bx+w, rows OY-h..OY, in by
-- eL, eT, eR, eB; a negative inset grows it) through the three shears, a
-- rotated rectangle: { y0, y1, aL, bL, aR, bR, ymin, ymax }, its sides
-- x = a + b * y spanning rows y0..y1 and the whole of it ymin..ymax. nil
-- when the insets leave nothing.
local function _quad(bx, OY, w, h, eL, eT, eR, eB, kx, ky, OX)
    if eL + eR >= w or eT + eB >= h then return nil end
    local x1, x2, x3, x4 = bx + eL, bx + w - eR, bx + w - eR, bx + eL
    local y1, y2, y3, y4 = OY - h + eT, OY - h + eT, OY - eB, OY - eB
    local function shear(x, y)
        x = x + kx * (y - OY)
        y = y + ky * (x - OX)
        return x + kx * (y - OY), y
    end
    x1, y1 = shear(x1, y1)
    x2, y2 = shear(x2, y2)
    x3, y3 = shear(x3, y3)
    x4, y4 = shear(x4, y4)
    local bl = (x4 - x1) / (y4 - y1)
    local br = (x3 - x2) / (y3 - y2)
    return { max(y1, y2), min(y3, y4), x1 - bl * y1, bl, x2 - br * y2, br, min(y1, y2), max(y3, y4) }
end
-- Colour bytes before each alpha byte from i0 to i1 (every bpp), divided by it.
local function _unpmSpan(base, i0, i1, bpp)
    if bpp == 2 then
        for i = i0, i1, 2 do
            local al = base[i]
            if al ~= 0 and al ~= 255 then
                local v = floor(base[i - 1] * 255 / al + 0.5); if v > 255 then v = 255 end
                base[i - 1] = v
            end
        end
    else
        for i = i0, i1, 4 do
            local al = base[i]
            if al ~= 0 and al ~= 255 then
                local v = floor(base[i - 3] * 255 / al + 0.5); if v > 255 then v = 255 end
                base[i - 3] = v
                v = floor(base[i - 2] * 255 / al + 0.5); if v > 255 then v = 255 end
                base[i - 2] = v
                v = floor(base[i - 1] * 255 / al + 0.5); if v > 255 then v = 255 end
                base[i - 1] = v
            end
        end
    end
end
-- Rows r0..r1, columns x0..x1: on each side from the outer quad's edge to
-- the core's; the whole row where the core does not reach it; nothing in
-- rows outside the outer quad.
local function _unpmRows(base, stride, bpp, r0, r1, x0, x1, cq, oq)
    local AL = bpp - 1
    for yy = r0, r1 do
        local y = yy + 0.5
        if y >= oq[7] and y <= oq[8] then
            local v0, v1 = x0, x1
            if y >= oq[1] and y <= oq[2] then
                v0 = max(x0, floor(oq[3] + oq[4] * y))
                v1 = min(x1, ceil(oq[5] + oq[6] * y))
            end
            local rb = yy * stride + AL
            if cq and y >= cq[1] and y <= cq[2] then
                local a1 = min(v1, ceil(cq[3] + cq[4] * y - 0.5) - 1)
                local b0 = max(v0, a1 + 1, floor(cq[5] + cq[6] * y - 0.5) + 1)
                _unpmSpan(base, rb + v0 * bpp, rb + a1 * bpp, bpp)
                _unpmSpan(base, rb + b0 * bpp, rb + v1 * bpp, bpp)
            else
                _unpmSpan(base, rb + v0 * bpp, rb + v1 * bpp, bpp)
            end
        end
    end
end

-- ── each line's shift, and the sprite's box ──
-- Reused arrays (no garbage a render): a line's shift by its index, and the
-- spans the box is worked out from.
local S1, S2, S3 = {}, {}, {}
local TOP, BOT, LEFT, RGT = {}, {}, {}, {}
local SL, SH, CL, CH = {}, {}, {}, {}
-- _sweep(into, lo, hi, from, to, step) -> p0, p1: lines from..to hold the
-- shape at lo[k]..hi[k]; into[p] gets the first line (in the sweep's order)
-- that reaches position p. Shears of a rectangle are convex and their
-- neighbouring lines overlap, so the lines reaching any one position are a
-- run and the positions seen so far stay one interval: each position is
-- met once, rather than every pixel.
local function _sweep(into, lo, hi, from, to, step)
    local u0, u1
    for k = from, to, step do
        local l, h = lo[k], hi[k]
        if l then
            if not u0 then
                for p = l, h do into[p] = k end
                u0, u1 = l, h
            else
                for p = l, u0 - 1 do into[p] = k end
                for p = u1 + 1, h do into[p] = k end
                if l < u0 then u0 = l end
                if h > u1 then u1 = h end
            end
        end
    end
    return u0, u1
end
-- _span(lo, hi, off, size) -> first, last: pixels lo..hi of a line moved
-- by off cover first..last (one more when the move has a fraction),
-- clipped to the pane; nil when none of it is on the pane.
local function _span(lo, hi, off, size)
    local n = floor(off)
    local first, last = lo + n, hi + n
    if floor((off - n) * 255 + 0.5) ~= 0 then last = last + 1 end
    if first < 0 then first = 0 end
    if last > size - 1 then last = size - 1 end
    if first > last then return nil end
    return first, last
end
-- _box(w, h, PW, PH, OY) -> x0, x1, r0, r_last: the sprite's box in the
-- last pane, from the spans alone (stage 1 rows, stage 2 columns, stage 3
-- rows), never from the pixels: a see-through row at its edge stays in.
local function _box(w, h, PW, PH, OY)
    for j = 0, h - 1 do
        local r = OY - h + j
        SL[r], SH[r] = _span(0, w - 1, S1[j], PW)
    end
    local c0, c1 = _sweep(TOP, SL, SH, OY - h, OY - 1, 1)
    _sweep(BOT, SL, SH, OY - 1, OY - h, -1)
    for j = 0, h - 1 do SL[OY - h + j], SH[OY - h + j] = nil, nil end
    for x = c0, c1 do CL[x], CH[x] = _span(TOP[x], BOT[x], S2[x], PH) end
    local r0, r1 = _sweep(LEFT, CL, CH, c0, c1, 1)
    _sweep(RGT, CL, CH, c1, c0, -1)
    for x = c0, c1 do CL[x], CH[x] = nil, nil end
    local x0, x1 = math.huge, -math.huge
    for r = r0, r1 do
        local a, b = _span(LEFT[r], RGT[r], S3[r], PW)
        if a then
            if a < x0 then x0 = a end
            if b > x1 then x1 = b end
        end
    end
    return x0, x1, r0, min(r1, OY - 1)
end

-- ── the shears ──
-- _rows(inv, outv, pin, pout, bpp, i0, o0, count, lo, hi, S, sk, base)
-- -> leftmost, rightmost written: rows i0.. of byte view inv into rows o0..
-- of outv, row k (0-based) moved by S[k + sk] - base px: one copy for each
-- run of rows with the same whole shift, one mix for each with the same
-- shift. lo..hi (px) is the span read, see-through at both ends.
local function _rows(inv, outv, pin, pout, bpp, i0, o0, count, lo, hi, S, sk, base)
    local len = (hi - lo + 1) * bpp
    local wl, wr = math.huge, -math.huge
    local k = 0
    while k < count do
        local n = floor(S[k + sk] - base)
        local e = k + 1
        while e < count and floor(S[e + sk] - base) == n do e = e + 1 end
        _cp(outv, inv, pout, pin, (lo + n) * bpp, o0 + k, lo * bpp, i0 + k, len, e - k)
        if lo + n < wl then wl = lo + n end
        if hi + n > wr then wr = hi + n end
        k = e
    end
    k = 0
    while k < count do
        local off = S[k + sk] - base
        local e = k + 1
        while e < count and S[e + sk] - base == off do e = e + 1 end
        local n = floor(off)
        local f8 = floor((off - n) * 255 + 0.5)
        if f8 > 0 then
            _add(outv, inv, pout, pin, (lo + n + 1) * bpp, o0 + k, lo * bpp, i0 + k, len, e - k, f8)
            if hi + n + 1 > wr then wr = hi + n + 1 end
        end
        k = e
    end
    return wl, wr
end

-- shape(x, w, h, deg) -> what the recess shadow needs of a book leaning by
-- deg whose upright slot starts at x (row px): { dir, shear, near_h, far_h,
-- halo } (lib/bookshelf_shadow_assets, paintRow), or nil for an upright
-- book. near_h / far_h: its top corners' heights over the plank, toward the
-- lean and away from it. halo: runs { x, w, h } of the columns its sloped
-- top crosses, h the top's height over each, in whole px, so the halo over
-- the top steps with it.
-- feet: runs { x, w, h } under its lifted bottom edge, h the gap between
-- that edge and the plank over each column, in whole px (none where it
-- rounds to 0): the shade the book casts into that gap.
function Lean.shape(x, w, h, deg)
    if not deg or deg == 0 or w <= 0 or h <= 0 then return nil end
    local k = Lean.corners(w, h, deg)
    local top = Lean.outline(w, h, deg, math.huge)
    local lo = math.min(k.far_top.x, k.near_top.x)
    local hi = math.max(k.far_top.x, k.near_top.x)
    local halo = {}
    for px = math.ceil(lo - 0.5), math.floor(hi - 0.5) do
        local y = top(px)
        if y then
            local hh = math.floor(h - y + 0.5)
            local r = halo[#halo]
            if r and r.h == hh and r.x + r.w == x + px then
                r.w = r.w + 1
            else
                halo[#halo + 1] = { x = x + px, w = 1, h = hh }
            end
        end
    end
    -- The bottom edge rises from the pivot to the lifted foot, by the sine
    -- for each px across.
    local feet, sn = {}, math.sin(math.rad(math.abs(deg)))
    for px = 0, w - 1 do
        local d = (deg > 0) and (w - px - 0.5) or (px + 0.5)
        local hh = math.floor(d * sn + 0.5)
        if hh > 0 then
            local r = feet[#feet]
            if r and r.h == hh and r.x + r.w == x + px then
                r.w = r.w + 1
            else
                feet[#feet + 1] = { x = x + px, w = 1, h = hh }
            end
        end
    end
    return { dir = (deg > 0) and "right" or "left", shear = k.shear,
             near_h = math.floor(h - k.near_top.y + 0.5),
             far_h = math.floor(h - k.far_top.y + 0.5), halo = halo, feet = feet }
end

-- render(src, w, h, deg) -> sprite, ox, oy: the upright w x h book standing
-- at the foot of its render src (the slot's render, which may be taller than
-- the book; whatever is above the book is left out), tipped by deg about its
-- foot on the lean side, alone in a buffer of its own: straight alpha, see-
-- through wherever the leaned book is not (grey with alpha, or RGB32 for a
-- colour render). (ox, oy) is where the sprite's top-left goes from the
-- render's own top-left, left of it or above it as the book leans; nothing
-- goes below the plank. The caller owns the sprite. nil for an upright book,
-- a missing buffer or one with nothing to show.
--
-- A sprite rather than a paint so the slot can keep it: the rotation is the
-- dear part, and with it kept a repaint of the book itself is one alpha blit
-- (the slot also copies what the lean covers, for the opening tilt, and the
-- recess shadow lays its slanted side wedges in bands, a few dozen blits a
-- leaning book). The rotation itself is a few dozen bulk blits too, on
-- premultiplied bytes, with no pixel read or set one at a time (above).
-- The leaned book cannot be painted into a see-through buffer and blitted on
-- later instead: alphablitFrom keeps the target's alpha, so on a see-through
-- target the book would come out see-through too.
function Lean.render(src, w, h, deg)
    deg = tonumber(deg)
    if not (src and deg and deg ~= 0 and w and h and w >= 1 and h >= 1) then return nil end
    _seam()
    local t = math.rad(deg)
    local kx, ky = -math.tan(t / 2), math.sin(t)
    local right = deg > 0
    local slot_h = src:getHeight()
    -- The panes share one frame, the pivot (the plank line under the foot on
    -- the lean side) at (OX, OY): the book on one side of it, room on the
    -- other for the top to swing into, and above it for the foot to lift.
    local reach = ceil(h * abs(ky)) + 3
    local lift = ceil(w * abs(ky)) + 3
    local PW, PH = w + reach + 3, h + lift + 2
    local OX = right and (w + 2) or (reach + 1)
    local OY = h + lift
    local rgb = src:isRGB()
    local ty = rgb and BB.TYPE_BBRGB32 or BB.TYPE_BB8A
    local bpp = rgb and 4 or 2
    local bx = OX - (right and w or 0)
    -- Every line's shift, once.
    for j = 0, h - 1 do S1[j] = _q(bx + kx * (j + 0.5 - h)) end
    for x = 0, PW - 1 do S2[x] = _q(ky * (x + 0.5 - OX)) end
    for r = 0, PH - 1 do S3[r] = _q(kx * (r + 0.5 - OY)) end

    -- The book and the three stages, each its own buffer (calloc'd, so
    -- see-through): a shear can't work in place, as each line it writes may
    -- still be needed to make the next.
    local book = BB.new(PW, h, ty)
    local sa = BB.new(PW, PH, ty)
    local sb = BB.new(PW, PH, ty)
    local sc = BB.new(PW, PH, ty)
    -- The book in the panes' own type (addblit will not mix two), and solid
    -- wherever its render has no alpha: a copy into grey+alpha from a plain
    -- grey buffer keeps the alpha already there.
    book:paintRect(bx, 0, w, h, BB.Color8A(0, 0xFF))
    book:blitFrom(src, bx, 0, 0, slot_h - h, w, h)
    -- Premultiplied: only a render with alpha can have pixels that are not
    -- solid, and only a book that has some needs it.
    local mT, mB, mL, mR = 0, 0, 0, 0
    local sty = src:getType()
    if sty == BB.TYPE_BB8A or sty == BB.TYPE_BBRGB32 then
        mT, mB, mL, mR = _margins(book, bx, w, h, ty, rgb, bpp)
        if mT + mB + mL + mR > 0 then
            if _cbb() then
                -- Colour to black keeping the alpha, then the render over it.
                local zero = BB.new(w, h, BB.TYPE_BB8)
                if rgb then book:alphablitFrom(zero, bx, 0, 0, 0, w, h)
                else book:blitFrom(zero, bx, 0, 0, 0, w, h) end
                zero:free()
                book:alphablitFrom(src, bx, 0, 0, slot_h - h, w, h)
            else
                local base, st = _bytes(book), tonumber(book.stride)
                for y = 0, h - 1 do
                    local i0 = y * st + bx * bpp + bpp - 1
                    for i = i0, i0 + (w - 1) * bpp, bpp do
                        local a = base[i]
                        if a < 255 then
                            for c = i - bpp + 1, i - 1 do base[c] = floor(base[c] * a / 255 + 0.5) end
                        end
                    end
                end
            end
        end
    end
    local bv, av, bvv, cv = _view(book, bpp), _view(sa, bpp), _view(sb, bpp), _view(sc, bpp)
    local pbv, pav, pbvv, pcv
    if _direct() then
        pbv, pav, pbvv, pcv = ffi.cast(PBB, bv), ffi.cast(PBB, av), ffi.cast(PBB, bvv), ffi.cast(PBB, cv)
    end
    -- 1: rows across, by -tan(t/2) times their height over the pivot (the
    -- span read: the book and a see-through px either side).
    local c0, c1 = _rows(bv, av, pbv, pav, bpp, 0, OY - h, h, bx - 1, bx + w, S1, 0, bx)
    if c0 < 0 then c0 = 0 end
    if c1 > PW - 1 then c1 = PW - 1 end
    -- 2: columns down, by sin(t) times their distance from the pivot, as
    -- runs of columns with the same shift (the span read: the book's rows
    -- and a px more either end).
    local rlo, rhi = OY - h - 1, OY
    local rlen = rhi - rlo + 1
    local r0, r1 = math.huge, -math.huge
    local x = c0
    while x <= c1 do
        local n = floor(S2[x])
        local e = x + 1
        while e <= c1 and floor(S2[e]) == n do e = e + 1 end
        _cp(bvv, av, pbvv, pav, x * bpp, rlo + n, x * bpp, rlo, (e - x) * bpp, rlen)
        if rlo + n < r0 then r0 = rlo + n end
        if rhi + n > r1 then r1 = rhi + n end
        x = e
    end
    x = c0
    while x <= c1 do
        local off = S2[x]
        local e = x + 1
        while e <= c1 and S2[e] == off do e = e + 1 end
        local n = floor(off)
        local f8 = floor((off - n) * 255 + 0.5)
        if f8 > 0 then
            _add(bvv, av, pbvv, pav, x * bpp, rlo + n + 1, x * bpp, rlo, (e - x) * bpp, rlen, f8)
            if rhi + n + 1 > r1 then r1 = rhi + n + 1 end
        end
        x = e
    end
    if r0 < 0 then r0 = 0 end
    if r1 > PH - 1 then r1 = PH - 1 end
    -- 3: rows across again (the span read: the columns stage 2 filled).
    _rows(bvv, cv, pbvv, pcv, bpp, r0, r0, r1 - r0 + 1, c0, c1, S3, r0, 0)
    -- Down to the plank and no further, copied out (alpha and all: the two
    -- buffers are one type) so the panes can go.
    local x0, x1, y0, y1 = _box(w, h, PW, PH, OY)
    local out
    if x0 <= x1 and y0 <= y1 then
        local base, stride = _bytes(sc), tonumber(sc.stride)
        local e_in, e_out = Lean._unpm_in, Lean._unpm_out
        _unpmRows(base, stride, bpp, y0, y1, x0, x1,
                  _quad(bx, OY, w, h, mL + e_in, mT + e_in, mR + e_in, mB + e_in, kx, ky, OX),
                  _quad(bx, OY, w, h, -e_out, -e_out, -e_out, -e_out, kx, ky, OX))
        out = BB.new(x1 - x0 + 1, y1 - y0 + 1, ty)
        out:blitFrom(sc, 0, 0, x0, y0, x1 - x0 + 1, y1 - y0 + 1)
    end
    book:free(); sa:free(); sb:free(); sc:free()
    if not out then return nil end
    -- The pivot is the render's foot corner on the lean side, (OX, OY) here.
    return out, (right and w or 0) + x0 - OX, slot_h + y0 - OY
end

-- paint(dst, dx, dy, src, w, h, deg) -> true when painted: render()'s book
-- drawn into dst over whatever is there, (dx, dy) being the upright slot's
-- top-left on dst. Pixels outside the leaned book are left as they were.
-- false (and nothing drawn) for an upright book or a missing buffer.
function Lean.paint(dst, dx, dy, src, w, h, deg)
    if not dst then return false end
    local sp, ox, oy = Lean.render(src, w, h, deg)
    if not sp then return false end
    dst:alphablitFrom(sp, dx + ox, dy + oy, 0, 0, sp:getWidth(), sp:getHeight())
    sp:free()
    return true
end

return Lean
