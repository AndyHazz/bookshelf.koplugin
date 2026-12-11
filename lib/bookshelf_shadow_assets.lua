--[[
Book shadows from three image masks (assets/shadows), in place of the banded
ramps the recess painter computes. Each file is a black PNG whose alpha is
the shadow's opacity; loaded once per screen scale and night state as a
BB8A (black by day, white in a night frame, as Wallpaper.shadeRect darkens
or lightens) and alpha-blitted, so where two shadows overlap they multiply:
a narrow gap is darker than either side.

  side  the wedge beside a book, drawn for its RIGHT side and mirrored for
        the left. Its outline runs from just above the book's top corner,
        out and down to the wall line (where the plank's surface meets the
        wall), then back to the book's bottom corner. The taper is stretched
        to the book's height and joined to the plank part, one buffer per
        size, cached.
  top   the halo above a spine: uniform across, tiled to the spine's width.
  foot  the contact line on the plank surface under a run of books, with a
        fade-in cap at each end.
]]
local Blitbuffer = require("ffi/blitbuffer")
local Device     = require("device")
local logger     = require("logger")
local Screen     = Device.screen

local M = {}

-- dp layout of the files; keep in step with shadowgen.py
M.DP = { side = 16, up = 96, wall = 10, below = 0, above = 2,
         halo = 6, tile = 48, cap = 5, foot = 4 }
-- how deep the shade in the gap under a leaning book's lifted foot is
M.FOOT_SHADE = 0.4
-- joined wedges kept per set (a page holds a few dozen book heights)
M.WEDGE_CACHE = 96

M._cache = {}

local function pluginRoot()
    local src = debug.getinfo(1, "S").source or ""
    local dir = src:match("^@(.*)/lib/[^/]+$")
    return dir or "."
end

-- load(path, w, h) -> the file at w x h as a BB8A (black, alpha = the
-- shadow), or nil. The files are LA PNGs, which MuPDF decodes straight into
-- a BB8A (black premultiplied is still black), so nothing is tinted per
-- pixel in Lua.
local function load(path, w, h)
    local ok_r, RenderImage = pcall(require, "ui/renderimage")
    if not ok_r then return nil end
    local ok, bb = pcall(function()
        return RenderImage:renderImageFile(path, false, w, h)
    end)
    if not ok or not bb then return nil end
    if bb:getWidth() ~= w or bb:getHeight() ~= h then
        local ok_s, sc = pcall(function()
            return RenderImage:scaleBlitBuffer(bb, w, h)
        end)
        if ok_s and sc then bb = sc end
    end
    if bb:getType() ~= Blitbuffer.TYPE_BB8A then
        logger.warn("[bookshelf] shadow asset is not grey + alpha:", path)
        pcall(function() bb:free() end)
        return nil
    end
    return bb
end

-- typeOf(bb) -> bb's buffer type: a set's buffers are all grey + alpha, or
-- all RGB32 (the colour set, see M._colourMask).
local function typeOf(bb)
    return (type(bb.getType) == "function" and bb:getType()) or Blitbuffer.TYPE_BB8A
end

-- M._colourMask(bb) -> a BB8A mask as an RGB32 one: the same shade (black,
-- or a night frame's white) with the same alpha. KOReader's C alpha blit of
-- a BB8A onto a colour buffer flattens what is under it to grey (beige under
-- black at 25% came out (169,169,169)); an RGB32 source darkens it and keeps
-- its hue (184,168,145), so a shadow over a colour wallpaper is the colour
-- darker, not grey (maintainer). Per pixel in Lua, once per set: the three
-- masks are a few thousand pixels. Frees bb.
function M._colourMask(bb)
    local w, h = bb:getWidth(), bb:getHeight()
    local out = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local c = bb:getPixel(x, y)
            out:setPixel(x, y, Blitbuffer.ColorRGB32(c.a, c.a, c.a, c.alpha))
        end
    end
    pcall(function() bb:free() end)
    return out
end

-- rows(bb, y0, h) -> rows [y0, y0+h) of bb as their own buffer (a C copy)
local function rows(bb, y0, h)
    local out = Blitbuffer.new(bb:getWidth(), h, typeOf(bb))
    out:blitFrom(require("lib/bookshelf_clip_bb").real(bb), 0, 0, 0, y0, bb:getWidth(), h)
    return out
end

-- mirrored(bb) -> bb flipped left to right: one C copy per column
local function mirrored(bb)
    local w, h = bb:getWidth(), bb:getHeight()
    local out = Blitbuffer.new(w, h, typeOf(bb))
    for x = 0, w - 1 do out:blitFrom(require("lib/bookshelf_clip_bb").real(bb), w - 1 - x, 0, x, 0, 1, h) end
    return out
end

-- lit(bb, night) -> bb itself by day; in a night frame a white copy (the
-- grey inverted, alpha kept), as Wallpaper.shadeRect lightens there
local function lit(bb, night)
    if not night then return bb end
    local out = bb:copy()
    out:invertRect(0, 0, out:getWidth(), out:getHeight())
    return out
end

-- Taper heights are rounded UP to this many px and the spare rows cut from
-- the tip, where the wedge is faintest: a page's books then share a handful
-- of stretched wedges instead of one per height.
M.BUCKET = 4

local function scaled(src, w, h)
    if src:getWidth() == w and src:getHeight() == h then return src end
    return require("ffi/mupdf").scaleBlitBuffer(src, w, h)
end

-- wedge(a, up_b, low_h, dir, w) -> the whole wedge, taper (up_b rows) over
-- plank part (low_h rows), w wide, joined once into one buffer so each
-- visible part is a single blit; cached per size
local function wedge(a, up_b, low_h, dir, w)
    local key = dir .. up_b .. "/" .. low_h .. "x" .. w
    local t = a.wedges[key]
    if t then return t end
    local side = (dir == "left") and "_l" or "_r"
    local ok, out = pcall(function()
        local o = Blitbuffer.new(w, up_b + low_h, typeOf(a.up_r))
        if up_b > 0 then
            local u = scaled(a["up" .. side], w, up_b)
            o:blitFrom(u, 0, 0, 0, 0, w, up_b)
            if u ~= a["up" .. side] then u:free() end
        end
        -- the plank part only changes with the row's wall line and the
        -- width, so it is stretched once for all the wedges that share them
        local lkey = side .. low_h .. "x" .. w
        local l = a.lows[lkey]
        if not l then
            l = scaled(a["low" .. side], w, low_h)
            a.lows[lkey] = l
        end
        o:blitFrom(l, 0, up_b, 0, 0, w, low_h)
        return o
    end)
    if not ok or not out then return nil end
    a.n_wedges = a.n_wedges + 1
    if a.n_wedges > M.WEDGE_CACHE then
        for k, bb in pairs(a.wedges) do
            pcall(function() bb:free() end)
            a.wedges[k] = nil
        end
        a.n_wedges = 1
    end
    a.wedges[key] = out
    return out
end

-- get(night, colour) -> the set for this screen, or nil (files missing).
-- colour: the masks as RGB32, for a colour buffer (M._colourMask).
function M.get(night, colour)
    local key = (night and "n" or "d") .. (colour and "c" or "g") .. Screen:scaleBySize(100)
    local c = M._cache[key]
    if c ~= nil then return c or nil end
    local D = M.DP
    local s = function(dp) return math.max(1, Screen:scaleBySize(dp)) end
    local side_w, up = s(D.side), s(D.up)
    local below = Screen:scaleBySize(D.below)
    local low = s(D.wall) + below
    local tile, cap, halo, foot = s(D.tile), s(D.cap), s(D.halo), s(D.foot)
    local dir = pluginRoot() .. "/assets/shadows/"
    local side = load(dir .. "shadow.side.png", side_w, up + low)
    local top  = load(dir .. "shadow.top.png", tile, halo)
    local ft   = load(dir .. "shadow.foot.png", cap + tile, foot)
    if not (side and top and ft) then
        logger.warn("[bookshelf] shadow assets missing in", dir)
        for _k, bb in pairs({ side, top, ft }) do pcall(function() bb:free() end) end
        M._cache[key] = false
        return nil
    end
    side, top, ft = lit(side, night), lit(top, night), lit(ft, night)
    if colour then
        side, top, ft = M._colourMask(side), M._colourMask(top), M._colourMask(ft)
    end
    local up_r, low_r = rows(side, 0, up), rows(side, up, low)
    c = {
        up_r = up_r, up_l = mirrored(up_r), low_r = low_r, low_l = mirrored(low_r),
        top = top, foot_l = ft, foot_r = mirrored(ft),
        side_w = side_w, low = low, wall = s(D.wall), below = below,
        above = s(D.above), tile = tile, cap = cap, halo = halo, foot = foot,
        lip = math.max(1, Screen:scaleBySize(1)),   -- the page block's hairline
        wedges = {}, n_wedges = 0, lows = {},
    }
    pcall(function() side:free() end)
    M._cache[key] = c
    return c
end

local function blit(bb, src, dx, dy, sx, sy, w, h)
    if w > 0 and h > 0 then bb:alphablitFrom(src, dx, dy, sx, sy, w, h) end
end

-- side(bb, a, edge_x, dir, book_top, floor, parts, wall_h, fit): the wedge
-- beside a book whose edge is at edge_x, toward dir ("right" or "left"). It
-- runs from a.above over book_top, out to the wall line wall_h above the
-- floor (where the plank's top surface meets the wall; default a.wall), and
-- back across the plank to a.below under the floor. parts: a list of
-- { x0, x1, y0, y1 } (x measured from the edge, y absolute) where the
-- wedge shows; the rest is under a neighbour. fit: squeeze the wedge to
-- that width (the room left at a shelf's end) instead of cutting it off.
-- Absolute bb coordinates.
--
-- sideSrc finds the joined wedge and where its rows sit; sideParts lays the
-- parts of it. They are apart so a leaning book's slanted side (leanSide,
-- below) can lay one wedge in bands, each shifted, without looking it up
-- again for every band.
local function sideSrc(a, dir, book_top, floor, wall_h, fit)
    local W = a.side_w
    if fit and fit < W then W = math.max(1, math.floor(fit)) end
    wall_h = math.max(1, math.floor(tonumber(wall_h) or a.wall))
    local top  = book_top - a.above
    local wall = floor - wall_h                -- taper / plank boundary
    local bot  = floor + a.below
    local up_h = wall - top
    local up_b = up_h > 0 and (math.ceil(up_h / M.BUCKET) * M.BUCKET) or 0
    local src  = wedge(a, up_b, bot - wall, dir, W)
    -- origin: the wedge buffer's row 0
    return src, wall - up_b, top, bot, W
end

local function sideParts(bb, src, origin, top, bot, W, edge_x, dir, parts, n)
    for i = 1, n or #parts do
        local p = parts[i]
        local x0, x1 = math.max(0, p[1]), math.min(W, p[2])
        if x1 > x0 then
            local sx, dx
            if dir == "left" then sx, dx = W - x1, edge_x - x1
            else sx, dx = x0, edge_x + x0 end
            local r0, r1 = math.max(p[3], top, origin), math.min(p[4], bot)
            if r1 > r0 then blit(bb, src, dx, r0, sx, r0 - origin, x1 - x0, r1 - r0) end
        end
    end
end

function M.side(bb, a, edge_x, dir, book_top, floor, parts, wall_h, fit, n)
    local src, origin, top, bot, W = sideSrc(a, dir, book_top, floor, wall_h, fit)
    if not src then return end
    sideParts(bb, src, origin, top, bot, W, edge_x, dir, parts, n)
end

-- edgeFill(bb, a, x0, x1, book_top, floor, y0, y1, wall_h): the wedge's
-- edge column (its darkest, at the book's end: M.side's wedge for a book
-- top at book_top on the floor, wall line wall_h above it) laid over every
-- column of [x0, x1), rows [y0, y1): the wall in under an overhang, as dark
-- across as the wedge is where it leaves the overhang's end, so it joins
-- the wedge outside. One 1 px blit a column. Absolute bb coordinates.
function M.edgeFill(bb, a, x0, x1, book_top, floor, y0, y1, wall_h)
    if x1 <= x0 then return end
    wall_h = math.max(1, math.floor(tonumber(wall_h) or a.wall))
    local top  = book_top - a.above
    local wall = floor - wall_h
    local bot  = floor + a.below
    local up_h = wall - top
    local up_b = up_h > 0 and (math.ceil(up_h / M.BUCKET) * M.BUCKET) or 0
    local src  = wedge(a, up_b, bot - wall, "right", a.side_w)
    if not src then return end
    local origin = wall - up_b
    local r0, r1 = math.max(y0, top, origin), math.min(y1, bot)
    if r1 <= r0 then return end
    for x = x0, x1 - 1 do blit(bb, src, x, r0, 0, r0 - origin, 1, r1 - r0) end
end

-- across(bb, src, tile, sx, x0, x1, y, sy, h): src columns [sx, sx+tile)
-- tiled over [x0, x1).
local function across(bb, src, tile, sx, x0, x1, y, sy, h)
    local x = x0
    while x < x1 do
        local n = math.min(tile, x1 - x)
        blit(bb, src, x, y, sx, sy, n, h)
        x = x + n
    end
end

-- top(bb, a, x, w, book_top): the halo above a spine at [x, x+w). It ends
-- one lip INTO the book: the page block leaves its top row unpainted between
-- the boards (the nick) for the shadow behind the head to show there.
function M.top(bb, a, x, w, book_top)
    local y = book_top + (a.lip or 0) - a.halo
    local sy, h = 0, a.halo
    if y < 0 then sy = -y; h = h + y; y = 0 end
    if h <= 0 or w <= 0 then return end
    across(bb, a.top, a.tile, 0, x, x + w, y, sy, h)
end

-- foot(bb, a, x0, x1, y, h, lcap, rcap): the contact line under a run
-- [x0, x1), rows [y, y+h), with end caps lcap / rcap px wide (0: none).
-- A strip SHORTER than the mask gets the mask stretched to it (once per
-- height), not cropped: cropped, the fade was cut off part way, a flat band
-- ending in a step on the plank.
local function feet(a, h)
    if h >= a.foot then return a.foot_l, a.foot_r end
    a.feet = a.feet or {}
    local f = a.feet[h]
    if not f then
        local ok, l, r = pcall(function()
            return scaled(a.foot_l, a.foot_l:getWidth(), h),
                   scaled(a.foot_r, a.foot_r:getWidth(), h)
        end)
        if not ok or not l then return nil end
        f = { l, r }
        a.feet[h] = f
    end
    return f[1], f[2]
end

function M.foot(bb, a, x0, x1, y, h, lcap, rcap)
    h = math.min(h, a.foot)
    if h <= 0 or x1 <= x0 then return end
    local fl, fr = feet(a, h)
    if not fl then return end
    lcap = math.min(lcap or a.cap, a.cap); rcap = math.min(rcap or a.cap, a.cap)
    if lcap > 0 then blit(bb, fl, x0 - lcap, y, a.cap - lcap, 0, lcap, h) end
    across(bb, fl, a.tile, a.cap, x0, x1, y, 0, h)
    if rcap > 0 then blit(bb, fr, x1, y, a.tile, 0, rcap, h) end
end

-- drop(bb, a, x0, x1, y, h, lcap, rcap, passes): a soft drop shadow under
-- an overhang, from the contact line's mask stretched to h rows (taller or
-- shorter than the file, once per height) and laid passes times (default
-- 1), each pass multiplying the last: two give a peak of about 0.65 where
-- one gives 0.41, still fading to nothing at the far row.
function M.drop(bb, a, x0, x1, y, h, lcap, rcap, passes)
    if h <= 0 or x1 <= x0 then return end
    local fl, fr
    if h == a.foot then
        fl, fr = a.foot_l, a.foot_r
    else
        a.drops = a.drops or {}
        local f = a.drops[h]
        if not f then
            local ok, l, r = pcall(function()
                return scaled(a.foot_l, a.foot_l:getWidth(), h),
                       scaled(a.foot_r, a.foot_r:getWidth(), h)
            end)
            if not ok or not l then return end
            f = { l, r }
            a.drops[h] = f
        end
        fl, fr = f[1], f[2]
    end
    lcap = math.min(lcap or a.cap, a.cap); rcap = math.min(rcap or a.cap, a.cap)
    for _ = 1, passes or 1 do
        if lcap > 0 then blit(bb, fl, x0 - lcap, y, a.cap - lcap, 0, lcap, h) end
        across(bb, fl, a.tile, a.cap, x0, x1, y, 0, h)
        if rcap > 0 then blit(bb, fr, x1, y, a.tile, 0, rcap, h) end
    end
end

-- flatten(cols) -> cols with each column's replace list (maybe empty) in
-- its place: a column standing in for others while they change (a stack
-- with a book turned out has the recess of the books still lying, none
-- under the turned one). cols itself when none has one.
function M.flatten(cols)
    for k = 1, #cols do
        if cols[k].replace then
            local flat = {}
            for _, c in ipairs(cols) do
                if c.replace then
                    for _, r in ipairs(c.replace) do flat[#flat + 1] = r end
                else
                    flat[#flat + 1] = c
                end
            end
            return flat
        end
    end
    return cols
end

local DIRS  = { "right", "left" }
local PARTS = { { 0, 0, 0, 0 }, { 0, 0, 0, 0 } }

-- ── leaning books ───────────────────────────────────────────────────────────
-- A column for a leaning book (lib/bookshelf_lean) carries lean = { dir,
-- shear, near_h, far_h, halo }: the side it leans toward, how far its sides
-- move across for each row up (Lean.corners' shear, signed), the heights of
-- its top corners over the floor (the one toward the lean, then the other),
-- and the runs { x, w, h } of columns its sloped top crosses. Its shadow is
-- the one a book standing that way casts: the halo over the top where the
-- top is, and each side's wedge running up the slanted side, so the sliver
-- of the slot that the rotation uncovers on the far side is open shelf with
-- open shelf's shadow, and nothing is laid over the book.

-- cornerH(c, side) -> the height over the floor of column c's top corner on
-- that side: a leaning book's two differ, as do a stack's with a book
-- turned out (left_h / right_h).
local function cornerH(c, side)
    local L = c.lean
    if L then return (side == L.dir) and L.near_h or L.far_h end
    return ((side == "left") and c.left_h or c.right_h) or c.h
end

-- ── a posed book's slanted end ──────────────────────────────────────────────
-- A stack's book twisted askew (lib/bookshelf_flat_stack's posedColumns):
-- its cover's end runs back at a slant from its pivot corner, drawn as steps
-- of columns, each a pixel or more across. The outermost column carries them
-- (stairs_l / stairs_r: { h, d } from it inward, each step's height over the
-- floor and how far its outer edge stands from the column's own), and its
-- side's wedge is laid up them as a leaning book's is up its slanted side.

-- stairsOf(c, side) -> the steps column c's side on that side is drawn in,
-- or nil (spelled out: `side == "left" and c.stairs_l or c.stairs_r` takes
-- the right's when there is no left).
local function stairsOf(c, side)
    if side == "left" then return c.stairs_l end
    return c.stairs_r
end

-- overRun(cols, i, dir, side_h, width) -> n, tail_w, tail_h: the steps past
-- a posed neighbour that column i's wedge on side dir also shows over, in
-- RUN[1..n] ({ w, h, x }: each one's width, height over the floor and x,
-- outward from the neighbour): each touching posed column after it that stands
-- lower than side_h too. A posed skyline is drawn in steps a pixel or so
-- across, so the neighbour alone would cut the wedge off a pixel out over
-- the book's top. Where they end at open wall (a gap, the row's end, or an
-- end face out in the air, which stands on no column), the wedge goes on
-- over it above the last of them: tail_w px of it (0 where a column touches
-- them), tail_h that last one's height. 0, 0 past any other neighbour.
local RUN = {}
local function overRun(cols, i, dir, side_h, width)
    local step = (dir == "right") and 1 or -1
    local prev = cols[i + step]
    if not (prev and prev.posed) then return 0, 0 end
    local n, k = 0, i + 2 * step
    local tail_w
    while true do
        local c2 = cols[k]
        local gap
        if not c2 then
            gap = (dir == "right") and (width - (prev.x + prev.w)) or prev.x
        else
            gap = (dir == "right") and (c2.x - (prev.x + prev.w)) or (prev.x - (c2.x + c2.w))
        end
        if gap > 0 or not c2 then tail_w = math.max(0, gap); break end
        if not c2.posed or math.max(c2.h, c2.left_h or 0, c2.right_h or 0) >= side_h then
            tail_w = 0
            break
        end
        n = n + 1
        local r = RUN[n]
        if not r then r = {}; RUN[n] = r end
        r[1], r[2], r[3] = c2.w, c2.h, c2.x
        prev, k = c2, k + step
    end
    return n, tail_w, prev.h
end

-- partAt(k) -> PARTS[k], made the first time a row needs that many parts.
local function partAt(k)
    local p = PARTS[k]
    if not p then p = { 0, 0, 0, 0 }; PARTS[k] = p end
    return p
end

-- leanShift(c, side, floor_row, y) -> whole px that column c's side on that
-- side stands over from upright at row y (its centre): none at the floor,
-- the most at its top corner, the same above it (where the side has ended,
-- the corner is what a wedge meets). 0 for an upright column. For a posed
-- end's steps (stairsOf), the outer edge of the outermost step reaching
-- over the row (the corner's above them all).
local function leanShift(c, side, floor_row, y)
    local L = c and c.lean
    if not L then
        local st = c and stairsOf(c, side)
        if not st then return 0 end
        local up = floor_row - y - 0.5
        for k = 1, #st do
            if up < st[k].h then return st[k].d end
        end
        return st[#st].d
    end
    local up = floor_row - y - 0.5
    local top = (side == L.dir) and L.near_h or L.far_h
    if up < 0 then up = 0 elseif up > top then up = top end
    return math.floor(up * L.shear + 0.5)
end

-- leanSteps(c, side, floor_row, out) -> out, with the rows (absolute) where
-- column c's side on that side moves on by a pixel (leanShift changes),
-- added; nothing for an upright column. Worked out rather than found row by
-- row: a side moves k px or more on the rows whose centre stands at least
-- (k - 0.5) / |shear| over the floor, so the band moving k px less starts
-- on the row after the last of those.
local function leanSteps(c, side, floor_row, out)
    local L = c and c.lean
    if not L then
        -- A posed end's steps: the band under each step but the corner
        -- starts on that step's top row.
        local st = c and stairsOf(c, side)
        if st then
            for k = 1, #st - 1 do out[#out + 1] = floor_row - st[k].h end
        end
        return out
    end
    local s = math.abs(L.shear)
    if s <= 0 then return out end
    local top = (side == L.dir) and L.near_h or L.far_h
    for k = math.floor(top * s + 0.5), 1, -1 do
        out[#out + 1] = math.floor(floor_row - 0.5 - (k - 0.5) / s) + 1
    end
    return out
end
local CUTS = {}

-- leanSide(...): the wedge on c's side dir where c or its neighbour nb on
-- that side leans. The rows are laid in bands, each band's wedge shifted to
-- where c's side stands in it and cut where nb's facing side stands; a band
-- ends where either has moved on by a whole pixel, so the steps the slant
-- is drawn in are a pixel each and no wedge reaches in over the book.
-- room0: the room at the floor (where neither has moved); at a row end the
-- wedge is squeezed to that, the narrowest the room gets there.
local function leanSide(bb, a, ox, oy, c, nb, dir, edge, room0, stand_h, floor, plank_end, wall, at_end,
                        n_run, tail_w, tail_h)
    local other = (dir == "right") and "left" or "right"
    local side_top = stand_h - math.min(cornerH(c, dir), stand_h)
    local src, origin, top, bot, W = sideSrc(a, dir, oy + side_top, oy + floor, wall,
                                             at_end and room0 or nil)
    if not src then return end
    -- Over a shorter neighbour the wedge shows above it (the upright rule).
    -- A leaning one's top slopes; above its higher corner is clear of it.
    -- Past a posed one, over each of its steps after it too (overRun's
    -- n_run, in RUN), each down to its own top, each over its own column:
    -- where nb is a slanted end facing c, above its corner the room already
    -- reaches the corner, and the steps it passed are in it.
    local nb_top
    if nb then
        local nbh = nb.lean and math.max(nb.lean.near_h, nb.lean.far_h) or cornerH(nb, other)
        nb_top = oy + stand_h - math.min(nbh, stand_h)
        if nb_top <= oy + side_top then nb_top = nil end
    end
    n_run = nb_top and n_run or 0
    tail_w = nb_top and tail_w or 0
    local sign = (dir == "right") and 1 or -1
    local floor_row = oy + stand_h
    local p1, p2 = PARTS[1], PARTS[2]
    local cuts = CUTS
    for k = #cuts, 1, -1 do cuts[k] = nil end
    leanSteps(nb, other, floor_row, leanSteps(c, dir, floor_row, cuts))
    table.sort(cuts)
    local y, last, ci = top, math.min(bot, plank_end), 1
    while y < last do
        local es = leanShift(c, dir, floor_row, y)
        local eo = leanShift(nb, other, floor_row, y)
        while cuts[ci] and cuts[ci] <= y do ci = ci + 1 end
        local y1 = math.min(cuts[ci] or last, last)
        -- The room in this band: c's side moving toward nb shrinks it, nb's
        -- facing side moving away grows it.
        local room = room0 + sign * (eo - es)
        p1[1], p1[2], p1[3], p1[4] = 0, math.max(0, room), y, y1
        local np = 1
        if nb_top and y < nb_top then
            p2[1], p2[2], p2[3], p2[4] = room, room + nb.w, y, math.min(y1, nb_top)
            np = 2
            -- Parts are px out from c's side as it stands in this band
            -- (edge + es); none starts inside what p1 and p2 cover.
            local at, done = edge + es, room + nb.w
            local off = (sign > 0) and (nb.x + nb.w - at) or (at - nb.x)
            for r = 1, n_run do
                local st = RUN[r]
                local lo = (sign > 0) and (st[3] - at) or (at - st[3] - st[1])
                off = lo + st[1]
                if lo < done then lo = done end
                local st_top = oy + stand_h - math.min(st[2], stand_h)
                if off > lo and y < st_top then
                    np = np + 1
                    local q = partAt(np)
                    q[1], q[2], q[3], q[4] = lo, off, y, math.min(y1, st_top)
                end
            end
            local t_top = oy + stand_h - math.min(tail_h or 0, stand_h)
            local lo = math.max(off, done)
            if tail_w > 0 and y < t_top and off + tail_w > lo then
                np = np + 1
                local q = partAt(np)
                q[1], q[2], q[3], q[4] = lo, off + tail_w, y, math.min(y1, t_top)
            end
        end
        sideParts(bb, src, origin, top, bot, W, ox + edge + es, dir, PARTS, np)
        y = y1
    end
end

-- paintRow(bb, ox, oy, cols, opts): the whole recess of one row.
--   cols      recess_cols: { x, w, h, foot } left to right, row-local
--   opts      { stand_h, width, below, wall, night }: the floor row, the
--             row's width, the plank surface rows under the floor (inset),
--             how far above the floor the surface meets the wall
function M.paintRow(bb, ox, oy, cols, opts)
    -- Without the C blitter an alpha blit is per-pixel Lua: no shadow beats a
    -- paint measured in seconds (Wallpaper.shadeRect's rule). Done, not
    -- failed, so the banded painter does not try either.
    if type(bb.canUseCbb) == "function" and not bb:canUseCbb() then return true end
    local colour = type(bb.getType) == "function" and bb:getType() == Blitbuffer.TYPE_BBRGB32
    local a = M.get(opts.night, colour)
    if not a then return false end
    local stand_h, width = opts.stand_h, opts.width
    local below = math.max(0, opts.below or 0)
    cols = M.flatten(cols)
    local n = #cols
    for i = 1, n do
        local c = cols[i]
        local book_top = stand_h - math.min(c.h, stand_h)
        local floor = stand_h - (c.foot or 0)
        -- no_halo: a stack paints its own halo (it moves it with a turned
        -- book in a frame that repaints no recess).
        if c.lean and not c.no_halo then
            -- A leaning book's halo runs over its sloped top in steps, each
            -- run of columns at its own height.
            for _k, p in ipairs(c.lean.halo) do
                M.top(bb, a, ox + p.x, p.w, oy + stand_h - math.min(p.h, stand_h))
            end
            -- The gap under its lifted foot is in the book's shade: an even
            -- shade, as deep as the contact line's, over each run of
            -- columns (a few px tall at most).
            local op = opts.night and bb.lightenRect or bb.darkenRect
            for _k, p in ipairs(c.lean.feet or {}) do
                if op then op(bb, ox + p.x, oy + floor - p.h, p.w, p.h, M.FOOT_SHADE) end
            end
        elseif not c.no_halo then
            M.top(bb, a, ox + c.x, c.w, oy + book_top)
        end
        -- Each side: the whole wedge in the gap before the next book; over
        -- that book, only what shows above it when it is shorter (under it
        -- the contact line is the shadow). Wedges from both sides of a gap
        -- overlap and multiply.
        local plank_end = oy + stand_h + below
        for _s = 1, 2 do
            local dir = DIRS[_s]
            -- left_h / right_h: a column whose two corners stand at
            -- different heights (a stack's turned book), each side's wedge
            -- from its own corner.
            local side_top = book_top
            local sh = (dir == "left") and c.left_h or c.right_h
            if sh then side_top = stand_h - math.min(sh, stand_h) end
            -- not `and cols[i + 1] or cols[i - 1]`: with no book to the
            -- right that picks the one to the LEFT
            local nb
            if dir == "right" then nb = cols[i + 1] else nb = cols[i - 1] end
            local edge = (dir == "right") and (c.x + c.w) or c.x
            local room
            if nb then
                room = (dir == "right") and (nb.x - edge) or (edge - (nb.x + nb.w))
            else
                room = (dir == "right") and (width - edge) or edge
            end
            room = math.max(0, room)
            local other = (dir == "right") and "left" or "right"
            -- Touching columns under one posed book are the steps its
            -- skyline is drawn in: one book, no side between them.
            local one_book = nb and c.posed and nb.posed == c.posed and room == 0
            local n_run, tail_w, tail_h = 0, 0, 0
            if nb and nb.posed and not one_book then
                n_run, tail_w, tail_h = overRun(cols, i, dir, cornerH(c, dir), width)
            end
            if not one_book and (c.lean or (nb and nb.lean) or stairsOf(c, dir)
                                 or (nb and stairsOf(nb, other))) then
                leanSide(bb, a, ox, oy, c, nb, dir, edge, room, stand_h, floor, plank_end,
                         c.raised and 1 or opts.wall, not nb, n_run, tail_w, tail_h)
            elseif not one_book then
                -- the visible parts, in reused tables (a row has ~50 sides)
                local p1, np = PARTS[1], 1
                p1[1], p1[2], p1[3], p1[4] = 0, room, 0, plank_end
                if nb then
                    local nbh = ((dir == "right") and nb.left_h or nb.right_h) or nb.h
                    local nb_top = stand_h - math.min(nbh, stand_h)
                    if nb_top > side_top then
                        local p2 = PARTS[2]
                        p2[1], p2[2], p2[3], p2[4] = room, room + nb.w, 0, oy + nb_top
                        np = 2
                        -- Past a posed neighbour, over its steps after it,
                        -- and on over open wall beyond them.
                        local off = room + nb.w
                        for r = 1, n_run do
                            local st = RUN[r]
                            np = np + 1
                            local q = partAt(np)
                            q[1], q[2], q[3], q[4] = off, off + st[1], 0, oy + stand_h - math.min(st[2], stand_h)
                            off = off + st[1]
                        end
                        if tail_w > 0 then
                            np = np + 1
                            local q = partAt(np)
                            q[1], q[2], q[3], q[4] = off, off + tail_w, 0, oy + stand_h - math.min(tail_h, stand_h)
                        end
                    end
                end
                -- raised: books lying on nothing that casts (the turned book
                -- under them): their wedge tapers to their foot, no plank part
                -- in mid air.
                M.side(bb, a, ox + edge, dir, oy + side_top, oy + floor, PARTS, c.raised and 1 or opts.wall,
                       (not nb) and room or nil, np)
            end
        end
    end
    -- contact line: under each run of touching books that stand at the same
    -- foot. Spines stand on the floor and their line covers the plank strip
    -- in front of them (below); a face-out stands pushed back by its foot,
    -- and its line runs from the cover's foot over that push, up to where
    -- the spines stand -- the band FaceOutFeet paints without the masks.
    local i = 1
    while i <= n do
        local c = cols[i]
        local foot = c.foot or 0
        local j = i
        while j < n and (cols[j + 1].foot or 0) == foot and not cols[j + 1].raised == not c.raised
                and cols[j + 1].x <= cols[j].x + cols[j].w do
            j = j + 1
        end
        local rows = (foot > 0) and foot or below
        -- Nothing under raised books: no contact line.
        if rows > 0 and not c.raised then
            local x0, x1 = c.x, cols[j].x + cols[j].w
            local lroom = (i > 1) and (x0 - (cols[i - 1].x + cols[i - 1].w)) or x0
            local rroom = (j < n) and (cols[j + 1].x - x1) or (width - x1)
            M.foot(bb, a, ox + x0, ox + x1, oy + stand_h - foot, rows,
                   math.max(0, lroom), math.max(0, rroom))
        end
        i = j + 1
    end
    return true
end

return M
