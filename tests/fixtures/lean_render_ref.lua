-- bookshelf_lean.lua
-- Untidy shelf > Leaning books: now and then a standing spine leans over
-- onto its neighbour, the way books do on a shelf that is not quite full.
-- This module is the geometry and the drawing; the planner decides where the
-- room goes and the spine slot paints with it.
--
-- ── THE MODEL ───────────────────────────────────────────────────────────────
--
--   wish    <- a hash of the book's path: about one book in ONE_IN wishes to
--              lean, to one side, by MIN_DEG..MAX_DEG. The path alone, so a
--              book leans the same way on every page and after a restart.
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
-- Degrees: the range a wish is drawn from, and the range an existing gap
-- may be bridged within.
Lean.MIN_DEG = 0.8
Lean.MAX_DEG = 2.0

-- ── wish ────────────────────────────────────────────────────────────────────

-- The hash SpineShelf.randomPick uses (Park-Miller over the path's bytes),
-- kept below 2^53 at every step so LuaJIT's doubles and Lua 5.3's integers
-- agree. It starts from its own seed and runs one round more, so a face-out
-- "random" pick with the same one_in does not pick the same books: those
-- would all be face-outs, which never lean, and leave no spine wishing to.
local PM_M = 2147483647
local LEAN_SEED = 0x4C45414E
local function _pmStep(h) return (h * 48271) % PM_M end

-- pick(fp) -> signed degrees (negative leans left, its top to the left), or
-- nil for a book that stands upright (and for a path that is not a string).
function Lean.pick(fp)
    if type(fp) ~= "string" then return nil end
    local h = LEAN_SEED % PM_M + 1
    for i = 1, #fp do h = (h * 131 + fp:byte(i)) % PM_M end
    for _i = 1, 4 do h = _pmStep(h) end
    if h % Lean.ONE_IN ~= 0 then return nil end
    h = _pmStep(h)
    local sign = (h % 2 == 0) and 1 or -1
    h = _pmStep(h)
    return sign * (Lean.MIN_DEG + (Lean.MAX_DEG - Lean.MIN_DEG) * ((h % 1201) / 1200))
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
-- `gap`, or nil when that angle is outside MIN_DEG..MAX_DEG.
function Lean.solveDeg(gap, h_lean, h_support)
    local d = _solve(tonumber(gap) or 0, tonumber(h_lean) or 0, tonumber(h_support) or 0)
    if d and d >= Lean.MIN_DEG and d <= Lean.MAX_DEG then return d end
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
-- part and a mix (addblitFrom) of the copy one further on by the fraction.
--
-- The stages keep how much of each pixel the book covers in its alpha,
-- straight (not premultiplied), so the result can go over anything at the
-- end with one alphablitFrom, ground or wallpaper, in day or night (an
-- inverted target inverts a straight colour correctly; a premultiplied one
-- it does not). The bulk mix only mixes colour, though, keeping the alpha
-- the copy put down: exact wherever both pixels it mixes are solid, wrong
-- wherever either is see-through or partly so. That is at the ends of each
-- line, where the book's edge crosses it, and anywhere inside it the render
-- itself is see-through (the notch between a spine top's ears, in a
-- see-through render). So each stage knows, line by line, which of its
-- input pixels are not solid, and sets every output pixel mixed from one of
-- them pixel by pixel; those it leaves not solid are the next stage's list.

-- A pixel of a scratch pane, in its own type (grey or RGB, with alpha),
-- never rotated or inverted, so getPixelP is the pixel itself.
local function _read(bb, rgb, x, y)
    local p = bb:getPixelP(x, y)[0]
    if rgb then return p.r, p.g, p.b, p.alpha end
    return p.a, p.a, p.a, p.alpha
end
local function _write(bb, rgb, x, y, r, g, b, alpha)
    local p = bb:getPixelP(x, y)[0]
    if rgb then p.r, p.g, p.b = r, g, b else p.a = r end
    p.alpha = alpha
end

-- _mixAt(...) -> alpha: sets pixel o of the output line from its sources
-- (in[o-n] by 1-f, in[o-n-1] by f, either see-through off the span lo..hi),
-- each weighted by its own alpha, and returns the alpha it set. nil when o
-- is off the output.
local function _mixAt(inp, out, rgb, horiz, il, ol, lo, hi, n, f, o, size)
    if o < 0 or o >= size then return nil end
    local i0, i1 = o - n, o - n - 1
    local r0, g0, b0, a0, r1, g1, b1, a1 = 0, 0, 0, 0, 0, 0, 0, 0
    if i0 >= lo and i0 <= hi then
        if horiz then r0, g0, b0, a0 = _read(inp, rgb, i0, il)
        else r0, g0, b0, a0 = _read(inp, rgb, il, i0) end
    end
    if i1 >= lo and i1 <= hi then
        if horiz then r1, g1, b1, a1 = _read(inp, rgb, i1, il)
        else r1, g1, b1, a1 = _read(inp, rgb, il, i1) end
    end
    local w0, w1 = (1 - f) * a0, f * a1
    local alpha = w0 + w1
    local r, g, b = 0, 0, 0
    if alpha > 0 then
        r = math.floor((w0 * r0 + w1 * r1) / alpha + 0.5)
        g = math.floor((w0 * g0 + w1 * g1) / alpha + 0.5)
        b = math.floor((w0 * b0 + w1 * b1) / alpha + 0.5)
    end
    alpha = math.floor(alpha + 0.5)
    if horiz then _write(out, rgb, o, ol, r, g, b, alpha)
    else _write(out, rgb, ol, o, r, g, b, alpha) end
    return alpha
end

-- _note(list_by_line, o, line): output pixel o of `line` is not solid; the
-- next stage runs across, so it lists `line` under o. Lines are visited in
-- order, so each list comes out sorted.
local function _note(ns_out, o, line)
    local l = ns_out[o]
    if not l then l = {}; ns_out[o] = l end
    l[#l + 1] = line
end

-- Shifts are taken to a sixteenth of a pixel (finer than e-ink's sixteen
-- greys can show an edge move), so neighbouring lines share one and move
-- together in a single blit: a row's shift changes by only tan(t/2) a row.
local SUBPX = 16
local function _q(off) return math.floor(off * SUBPX + 0.5) / SUBPX end

-- _shiftLines(inp, out, rgb, horiz, il, ol, count, lo, hi, off, ns_in,
-- ns_out) -> first, last: pixels lo..hi of `count` lines from il of inp
-- (rows when horiz, else columns) moved `off` (fractional) along the lines
-- into the lines from ol of out, which are blank there. ns_in[line] lists
-- (sorted) where an input line is not solid; where an output line is not,
-- goes into ns_out (when given). Returns the span written, clipped to out,
-- or nil when none is.
local function _shiftLines(inp, out, rgb, horiz, il, ol, count, lo, hi, off, ns_in, ns_out)
    local n = math.floor(off)
    -- The fraction as the byte addblitFrom will really mix by.
    local f8 = math.floor((off - n) * 255 + 0.5)
    local len = hi - lo + 1
    if horiz then out:blitFrom(inp, lo + n, ol, lo, il, len, count)
    else out:blitFrom(inp, ol, lo + n, il, lo, count, len) end
    local size = horiz and out:getWidth() or out:getHeight()
    local first, last = lo + n, hi + n
    if f8 == 0 then
        -- A plain copy: what was not solid moves with it.
        if ns_out then
            for c = 0, count - 1 do
                local l = ns_in[il + c]
                if l then
                    for k = 1, #l do
                        local o = l[k] + n
                        if o >= 0 and o < size then _note(ns_out, o, ol + c) end
                    end
                end
            end
        end
    else
        -- addblitFrom turns intensity * 255 into a byte by truncation; the
        -- half keeps it on f8 through any rounding on the way.
        local mix = (f8 + 0.5) / 255
        if horiz then out:addblitFrom(inp, lo + n + 1, ol, lo, il, len, count, mix)
        else out:addblitFrom(inp, ol, lo + n + 1, il, lo, count, len, mix) end
        last = last + 1
        local f = f8 / 255
        for c = 0, count - 1 do
            local line, l = ol + c, ns_in[il + c]
            -- Output o mixes in[o-n] and in[o-n-1]: the line's two ends,
            -- and either side of each pixel listed, in order, each once.
            local prev, k, step = nil, 1, 0
            local o = first
            while o do
                if o ~= prev then
                    local a = _mixAt(inp, out, rgb, horiz, il + c, line, lo, hi, n, f, o, size)
                    if ns_out and a and a < 255 then _note(ns_out, o, line) end
                    prev = o
                end
                if l and k <= #l then
                    o = l[k] + n + step
                    if step == 1 then k = k + 1; step = 0 else step = 1 end
                elseif o ~= last then
                    o = last
                else
                    o = nil
                end
            end
        end
    end
    if first < 0 then first = 0 end
    if last > size - 1 then last = size - 1 end
    if first > last then return nil end
    return first, last
end

-- _crossSpans(lo, hi, k0, k1) -> first, last, p0, p1: lines k0..k1 hold the
-- shape at lo[k]..hi[k]; for each position p0..p1 across them, the first and
-- last line that reaches it. Shears of a rectangle are convex and their
-- neighbouring lines overlap, so the lines reaching any one position are a
-- run and the positions seen so far stay one interval: a sweep from each end
-- meets every position once, rather than every pixel.
local function _crossSpans(lo, hi, k0, k1)
    local function sweep(into, from, to, step)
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
    local first, last = {}, {}
    local p0, p1 = sweep(first, k0, k1, 1)
    sweep(last, k1, k0, -1)
    return first, last, p0, p1
end

-- shape(x, w, h, deg) -> what the recess shadow needs of a book leaning by
-- deg whose upright slot starts at x (row px): { dir, shear, near_h, far_h,
-- halo } (lib/bookshelf_shadow_assets, paintRow), or nil for an upright
-- book. near_h / far_h: its top corners' heights over the plank, toward the
-- lean and away from it. halo: runs { x, w, h } of the columns its sloped
-- top crosses, h the top's height over each, in whole px, so the halo over
-- the top steps with it.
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
    return { dir = (deg > 0) and "right" or "left", shear = k.shear,
             near_h = math.floor(h - k.near_top.y + 0.5),
             far_h = math.floor(h - k.far_top.y + 0.5), halo = halo }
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
-- leaning book).
-- The leaned book cannot be painted into a see-through buffer and blitted on
-- later instead: alphablitFrom keeps the target's alpha, so on a see-through
-- target the book would come out see-through too.
function Lean.render(src, w, h, deg)
    deg = tonumber(deg)
    if not (src and deg and deg ~= 0 and w and h and w >= 1 and h >= 1) then return nil end
    local BB = require("ffi/blitbuffer")
    local t = math.rad(deg)
    local kx, ky = -math.tan(t / 2), math.sin(t)
    local right = deg > 0
    local slot_h = src:getHeight()
    -- The panes share one frame, the pivot (the plank line under the foot on
    -- the lean side) at (OX, OY): the book on one side of it, room on the
    -- other for the top to swing into, and above it for the foot to lift.
    local reach = math.ceil(h * math.abs(ky)) + 3
    local lift = math.ceil(w * math.abs(ky)) + 3
    local PW, PH = w + reach + 3, h + lift + 2
    local OX = right and (w + 2) or (reach + 1)
    local OY = h + lift
    local rgb = src:isRGB()
    -- One scratch buffer, calloc'd see-through, cut into the book and the
    -- three stages: a shear can't work in place, as each line it writes may
    -- still be needed to make the next. The parts are bands of whole rows:
    -- blitbuffer's fast fills take a viewport as wide as itself to own its
    -- parent's whole rows, so parts side by side would paint over each other.
    local scratch = BB.new(PW, h + 3 * PH, rgb and BB.TYPE_BBRGB32 or BB.TYPE_BB8A)
    local book = scratch:viewport(0, 0, w, h)
    local sa = scratch:viewport(0, h, PW, PH)
    local sb = scratch:viewport(0, h + PH, PW, PH)
    local sc = scratch:viewport(0, h + 2 * PH, PW, PH)
    -- The book in the scratch's own type (addblitFrom will not mix two), and
    -- solid wherever its render has no alpha: a copy into grey+alpha from a
    -- plain grey buffer keeps the alpha already there.
    book:paintRect(0, 0, w, h, BB.Color8A(0, 0xFF))
    book:blitFrom(src, 0, 0, 0, slot_h - h, w, h)
    -- Where the book itself is not solid, row by row: only a render with
    -- alpha can have such pixels (a see-through one, between the ears).
    local ns1, ns2, ns3 = {}, {}, {}
    local sty = src:getType()
    if sty == BB.TYPE_BB8A or sty == BB.TYPE_BBRGB32 then
        for y = 0, h - 1 do
            local p = book:getPixelP(0, y)
            for x = 0, w - 1 do
                if p[x].alpha < 255 then _note(ns1, y, x) end
            end
        end
    end

    -- 1: rows across, by -tan(t/2) times their height over the pivot; rows
    -- with the same shift go together.
    local lo, hi = {}, {}
    local book_x = OX - (right and w or 0)
    local j = 0
    while j < h do
        local off = _q(book_x + kx * (j + 0.5 - h))
        local k = j + 1
        while k < h and _q(book_x + kx * (k + 0.5 - h)) == off do k = k + 1 end
        local a, b = _shiftLines(book, sa, rgb, true, j, OY - h + j, k - j, 0, w - 1, off, ns1, ns2)
        for r = OY - h + j, OY - h + k - 1 do lo[r], hi[r] = a, b end
        j = k
    end
    -- 2: columns down, by sin(t) times their distance from the pivot. Their
    -- spans differ column to column, so one at a time.
    local top, bot, c0, c1 = _crossSpans(lo, hi, OY - h, OY - 1)
    lo, hi = {}, {}
    for x = c0, c1 do
        if top[x] then
            lo[x], hi[x] = _shiftLines(sa, sb, rgb, false, x, x, 1, top[x], bot[x],
                                       _q(ky * (x + 0.5 - OX)), ns2, ns3)
        end
    end
    -- 3: rows across again, together where shift and span agree.
    local left, rgt, r0, r1 = _crossSpans(lo, hi, c0, c1)
    local x0, x1 = math.huge, -math.huge
    local r = r0
    while r <= r1 do
        local k = r + 1
        if left[r] then
            local off = _q(kx * (r + 0.5 - OY))
            while k <= r1 and left[k] == left[r] and rgt[k] == rgt[r]
                and _q(kx * (k + 0.5 - OY)) == off do
                k = k + 1
            end
            local a, b = _shiftLines(sb, sc, rgb, true, r, r, k - r, left[r], rgt[r], off, ns3)
            if a then
                if a < x0 then x0 = a end
                if b > x1 then x1 = b end
            end
        end
        r = k
    end
    -- Down to the plank and no further, copied out (alpha and all: the two
    -- buffers are one type) so the scratch can go.
    local r_last = math.min(r1, OY - 1)
    local out
    if x0 <= x1 and r0 <= r_last then
        out = BB.new(x1 - x0 + 1, r_last - r0 + 1, sc:getType())
        out:blitFrom(sc, 0, 0, x0, r0, x1 - x0 + 1, r_last - r0 + 1)
    end
    scratch:free()
    if not out then return nil end
    -- The pivot is the render's foot corner on the lean side, (OX, OY) here.
    return out, (right and w or 0) + x0 - OX, slot_h + r0 - OY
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
