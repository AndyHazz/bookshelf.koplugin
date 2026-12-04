--[[
bookshelf_mangadex_style.lua -- the MangaDex modules' shared look: a little
manga print styling (an ink caption tab, screentone, chapter numbers set like
a chapter heading, a burst badge, a speech bubble), generic, with no logo,
mark or brand colour of any product.

Everything is drawn in the card's own colours, taken when each widget is
built (inside the module's render, as text takes its fgcolor): the ink is
Kit.COLOR_PRIMARY and the paper is Kit.CARD_BG. The host sets those per card
before it renders: a card's own Style colours, the night slot, and the
pre-inverted values for a theme the frame will flip (a Light shelf in device
night mode), so every card style and night mode carry over, as for the
stock modules. Never read at paint time: the host has put the shared look
back by then. A caller of paintTone from its own paint passes colours it
took at render. Tones are halftone dots in the ink, never flat greys: dots
of full ink stay crisp on a 16-grey e-ink panel and dither as print does,
and they keep the ink's colour on a colour screen.

Cheap to paint. Every shape and tone is a coverage mask (white = ink) built
on the first paint at a size and kept in a small cache (screentone from a
one-period tile, shapes by scanline); every later paint is one C blit of
the mask in the ink (Color.blendInk), with no pixel loop.

Design system. The five MangaDex cards are built with Style.layout, so they
read as a family side by side:

  Frame. The card is a comic panel. The header band runs across its top:
  the angular caption block (ink, the words in paper, capitals) at the top
  left, then the screentone running from it to the right edge, fading. The
  one primary action is a speech bubble pinned to the bottom right corner,
  its tail toward the content. Nothing else floats.
  Grid. Under the header (gap m): the cover column at the left, as tall as
  the body, 2:3, at most half the width (a card may allow more), and the
  text column beside it (gutter m). No room for a cover worth seeing (under
  44 px): no cover. A strip (2.4 times wider than tall) with no cover puts
  its list in a column of its own at the right (gutter l). In the text
  column: parts from the top (gap s, xs between a line and its own note),
  the foot pinned to its bottom, the fill (a list, a description) in the
  room between.
  Spacing. xs 4, s 8, m 12, l 16 px at 100% (Style.space).
  Type (Style.TYPE, at 100%). caption 12 condensed bold, capitals; title
  18 condensed bold; number 24 heavy with its unit at 43% in capitals
  beside it on one baseline (Style.figure); body 14; meta 12 muted; action
  13 condensed bold. Every card uses these and no other sizes.
  Screentone. The header band only. Bars are solid ink on a hairline track.
  Lists. Style.list rows: label (body) and its meta under it, the value at
  the right as a small figure, a hairline between rows; covers in the rows
  when each can be 60 px or more.
  Scale. The cards size themselves (self_sized): Style.cardScale reads the
  cell, so two cards of one size show one type size.
  Fitting. Too little room: the parts marked drop go first (highest first),
  then the header, then the cover, then the bubble.

API (sizes at 100%, scaled by `scale`):

  The card system
  Style.layout(ctx, spec) -> widget, regions     a whole card (see below)
  Style.cardScale(ctx) -> scale                  the card's scale for a cell
  Style.space(scale) -> { xs, s, m, l }
  Style.TYPE, Style.face(role, scale), Style.text{ role, text, width, lines?, muted?, scale }
  Style.figure{ value, unit?, before?, note?, scale, size? }
  Style.figureParts(o, tw) -> layout parts: the figure and its note
  Style.header{ text, width, scale }             the header band
  Style.list{ items, width, room?, scale, thumbs?, max?, more? } -> widget, regions, shown
  Style.row{ label, value?, unit?, meta?, bar?, cover?, width, height?, scale }
  Style.rule{ width, scale }                     a hairline
  Style.action(texts, max_width, scale)          the bubble, longest text that fits
  Style.placeholder{ width, height, text, scale } a blank cover ("?")
  Style.canvas(w, h, { { widget, x, y } ... })

  Pieces
  Style.headFace(size, scale) -> face, bold    bold condensed caption face
  Style.numFace(size, scale)  -> face, bold    heavy face for chapter numbers
  Style.upper(s)              -> s in capitals (any script utf8proc knows)
  Style.chapterTag(kind, num) -> "CH. 12" | "VOL. 3" | nil
  Style.tab{ text, scale, size?, max_width? }
        the ink caption block with a slanted end, the text in the paper colour
  Style.chapterHead{ kind, num, title, scale, max_width, size?, title_size? }
        kind = "chapter" (default) | "volume". The tag small ("CH." /
        "VOL.", split from the translated "CH. %1" / "VOL. %1" so its order
        holds), the number large, the chapter title after it on the same
        baseline; no number: the title alone
  Style.toneBar{ width, height, fraction, scale }
        a progress bar: solid ink fill on a hairline track with an end tick
  Style.bubble{ text, scale, max_width, size? }
        an outlined speech bubble with a tail on the left, the text inside
  Style.chip{ text, scale, max_width?, size? }
        a small label in a thin rounded ink outline (a genre tag), the
        text in the caption face as given
  Style.tone{ width, height, density?, fade?, scale }
        a widget of screentone (paintTone over its box)
  Style.paintTone(bb, x, y, w, h, ink, opts?)
        screentone over a rect: opts.density (0..1, default 0.25),
        opts.fade = "right" | "left" (density falls to nothing that way),
        opts.cell (dot pitch in px; default 5 px scaled by opts.scale, at
        least 4), opts.scale (the module's ctx.scale, for that default)

  Outside the card system (kept for other callers; the five cards do not
  use them, as each puts screentone or a badge where the system has none)
  Style.burst{ text, scale, size? }            a starburst badge
  Style.panel{ width, height, child, scale, density? }
  Style.backdropExtra(child_w, scale), Style.backdrop{ child, scale }

Each widget returns a plain Widget (getSize, paintTo, free), so it goes in
a VerticalGroup or HorizontalGroup like any other; free() frees the text it
holds, for one built only to be measured.

Case. Capitals belong to labels: the caption tab, and the short unit set
beside a big number (CH., VOL., BOOKS, TITLES, the burst's NEW), which
reads as part of the number. Everything a card says in words (bubbles,
headlines, chips, rows) is sentence case, or as the source writes it (a
title, a genre). tab and burst capitalise for you; nothing else does.
]]

local Style = {}

local function Kit() return require("lib/bookshelf_module_kit") end
local function _(s) return require("lib/bookshelf_i18n").gettext(s) end
local function T(s, ...)
    local ok, util = pcall(require, "ffi/util")
    if ok and util.template then return util.template(s, ...) end
    local args = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
end

-- ── Pure parts (tested) ───────────────────────────────────────────────────

-- _dotRadius(cell, density) -> the dot radius that covers `density` of the
-- area on the 45 degree lattice _toneAlpha uses (one dot per cell * cell / 2).
function Style._dotRadius(cell, density)
    density = math.max(0, math.min(1, density or 0))
    return cell * math.sqrt(density / (2 * math.pi))
end

-- _toneAlpha(x, y, cell, density) -> 0..255, the screentone's coverage at
-- pixel (x, y): dots on a 45 degree lattice (rows cell / 2 apart, every other
-- row offset by half a cell), antialiased over one pixel. Density above about
-- 0.6 merges the dots into ink with paper holes, as a dark tone does.
function Style._toneAlpha(x, y, cell, density)
    if density <= 0 then return 0 end
    local r = Style._dotRadius(cell, density)
    local half = cell / 2
    local px, py = x + 0.5, y + 0.5
    local j0 = math.floor(py / half + 0.5)
    local best = math.huge
    for j = j0 - 1, j0 + 1 do
        local off = (j % 2) * half
        local i = math.floor((px - off) / cell + 0.5)
        for ii = i - 1, i + 1 do
            local dx, dy = px - (ii * cell + off), py - j * half
            local d = dx * dx + dy * dy
            if d < best then best = d end
        end
    end
    local cov = r - math.sqrt(best) + 0.5
    if cov <= 0 then return 0 end
    if cov >= 1 then return 255 end
    return math.floor(cov * 255 + 0.5)
end

-- _toneTile(cell, density) -> the screentone's one period, cell x cell
-- alphas row by row (the lattice repeats every cell px both ways), density
-- rounded to 1/64. Kept per (cell, density): a mask then costs a lookup per
-- pixel, not a dot search.
local _tiles = {}
function Style._toneTile(cell, density)
    local q = math.floor(math.max(0, math.min(1, density)) * 64 + 0.5)
    local key = cell * 100 + q
    local t = _tiles[key]
    if t then return t end
    t = {}
    for y = 0, cell - 1 do
        for x = 0, cell - 1 do
            t[#t + 1] = Style._toneAlpha(x, y, cell, q / 64)
        end
    end
    _tiles[key] = t
    return t
end

-- _inPoly(x, y, pts) -> true when (x, y) is inside the polygon pts
-- ({ x1, y1, x2, y2, ... }), even-odd rule.
function Style._inPoly(x, y, pts)
    local n = #pts / 2
    local inside = false
    local jx, jy = pts[2 * n - 1], pts[2 * n]
    for i = 1, n do
        local ix, iy = pts[2 * i - 1], pts[2 * i]
        if (iy > y) ~= (jy > y) and x < (jx - ix) * (y - iy) / (jy - iy) + ix then
            inside = not inside
        end
        jx, jy = ix, iy
    end
    return inside
end

-- _polyAlpha(x, y, pts) -> 0..255, the polygon's coverage of pixel (x, y),
-- from a 3 x 3 sample.
function Style._polyAlpha(x, y, pts)
    local hit = 0
    for sy = 1, 3 do
        for sx = 1, 3 do
            if Style._inPoly(x + (sx - 0.5) / 3, y + (sy - 0.5) / 3, pts) then hit = hit + 1 end
        end
    end
    return math.floor(hit * 255 / 9 + 0.5)
end

-- _polyCoverage(pts, w, h) -> a flat list (row by row) of the polygon's
-- coverage, 0..255, of each pixel of a w x h box: the same 3 x 3 sampling as
-- _polyAlpha, by scanline (each sample row's edge crossings found once), so
-- it costs about w * h, not w * h * edges.
function Style._polyCoverage(pts, w, h)
    local n = #pts / 2
    local out = {}
    for i = 1, w * h do out[i] = 0 end
    for y = 0, h - 1 do
        for sy = 1, 3 do
            local yy = y + (sy - 0.5) / 3
            local xs = {}
            local jx, jy = pts[2 * n - 1], pts[2 * n]
            for i = 1, n do
                local ix, iy = pts[2 * i - 1], pts[2 * i]
                if (iy > yy) ~= (jy > yy) then
                    xs[#xs + 1] = (jx - ix) * (yy - iy) / (jy - iy) + ix
                end
                jx, jy = ix, iy
            end
            table.sort(xs)
            for k = 1, #xs - 1, 2 do
                local a, b = xs[k], xs[k + 1]
                local x0 = math.max(0, math.floor(a))
                local x1 = math.min(w - 1, math.floor(b))
                for x = x0, x1 do
                    for sx = 1, 3 do
                        local xx = x + (sx - 0.5) / 3
                        if xx > a and xx < b then
                            local idx = y * w + x + 1
                            out[idx] = out[idx] + 1
                        end
                    end
                end
            end
        end
    end
    for i = 1, w * h do out[i] = math.floor(out[i] * 255 / 9 + 0.5) end
    return out
end

-- _burstPoints(w, h, spikes, depth, inset) -> the starburst's outline, a
-- polygon of 2 * spikes points inside a w x h box less `inset`; `depth` is
-- how far in the valleys go (0..1 of the radius).
function Style._burstPoints(w, h, spikes, depth, inset)
    inset = inset or 0
    local cx, cy = w / 2, h / 2
    local rx, ry = w / 2 - inset, h / 2 - inset
    local pts = {}
    for k = 0, 2 * spikes - 1 do
        local a = math.pi * k / spikes - math.pi / 2
        -- Alternate spikes a little longer and shorter, so it reads drawn.
        local f = (k % 2 == 0) and ((k % 4 == 0) and 1 or 0.9) or (1 - depth)
        pts[#pts + 1] = cx + math.cos(a) * rx * f
        pts[#pts + 1] = cy + math.sin(a) * ry * f
    end
    return pts
end

-- chapterTag(kind, num) -> "CH. 12" or "VOL. 3", nil without a number.
function Style.chapterTag(kind, num)
    if num == nil or num == "" then return nil end
    if kind == "volume" then return T(_("VOL. %1"), tostring(num)) end
    return T(_("CH. %1"), tostring(num))
end

-- _tagParts(kind) -> prefix, suffix: the translated "CH. %1" / "VOL. %1"
-- split around its number and trimmed ("CH.", ""), so chapterHead keeps a
-- translation's order. No %1 in a translation: all of it before.
function Style._tagParts(kind)
    local s = (kind == "volume") and _("VOL. %1") or _("CH. %1")
    local pre, post = s:match("^(.-)%%1(.*)$")
    if not pre then pre, post = s, "" end
    local function trim(x) return (x:gsub("^%s+", ""):gsub("%s+$", "")) end
    return trim(pre), trim(post)
end

-- upper(s) -> s in capitals. utf8proc where KOReader has it (any script);
-- else ASCII letters only, which leaves others as they are rather than
-- breaking them.
function Style.upper(s)
    s = tostring(s or "")
    local ok, U = pcall(require, "ffi/utf8proc")
    if ok and type(U) == "table" and U.uppercase then
        local ok2, out = pcall(U.uppercase, s)
        if ok2 and type(out) == "string" then return out end
    end
    return (s:gsub("%l", string.upper))
end

-- ── Mask cache ────────────────────────────────────────────────────────────
-- Coverage masks by a key of their shape and size. Two generations: a mask
-- used again moves to the new one; when the new one fills, the old one is
-- freed and the new one becomes old. So the shapes in use stay, and the sizes
-- left behind by a resize or a scale change go within a round or two.

local GEN_MAX = 24
local _new, _old, _count = {}, {}, 0

local function freeAll(t)
    for _k, m in pairs(t) do pcall(function() m:free() end) end
end

local function newBB8(w, h)
    local Blitbuffer = require("ffi/blitbuffer")
    local m = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    m:fill(Blitbuffer.Color8(0))
    return m
end

-- _writeRuns(m, cov, w, h) -- write a coverage list (row by row, 0..255)
-- into the mask m: each run of one value as a single row fill, so a shape's
-- solid inside costs a call per row, not per pixel.
function Style._writeRuns(m, cov, w, h)
    local Blitbuffer = require("ffi/blitbuffer")
    for y = 0, h - 1 do
        local row = y * w
        local x = 0
        while x < w do
            local v = cov[row + x + 1]
            local e = x + 1
            while e < w and cov[row + e + 1] == v do e = e + 1 end
            if v > 0 then
                if e - x == 1 then m:setPixel(x, y, Blitbuffer.Color8(v))
                else m:paintRect(x, y, e - x, 1, Blitbuffer.Color8(v)) end
            end
            x = e
        end
    end
end

-- _maskWith(key, w, h, build) -> a w x h BB8 mask, all clear, that
-- build(mask) draws on, once per key.
function Style._maskWith(key, w, h, build)
    local m = _new[key]
    if m then return m end
    m = _old[key]
    if m then
        _old[key] = nil
    else
        m = newBB8(w, h)
        build(m)
    end
    if _count >= GEN_MAX then
        freeAll(_old)
        _old, _new, _count = _new, {}, 0
    end
    _new[key], _count = m, _count + 1
    return m
end

-- _mask(key, w, h, alpha) -> the same, from alpha(x, y) -> 0..255 per pixel.
-- For small shapes; the tone and the polygons use their own builders.
function Style._mask(key, w, h, alpha)
    return Style._maskWith(key, w, h, function(m)
        local cov = {}
        for y = 0, h - 1 do
            for x = 0, w - 1 do cov[y * w + x + 1] = alpha(x, y) end
        end
        Style._writeRuns(m, cov, w, h)
    end)
end

-- _polyMask(key, w, h, pts) -> the polygon's mask (scanline coverage,
-- written in runs).
function Style._polyMask(key, w, h, pts)
    return Style._maskWith(key, w, h, function(m)
        Style._writeRuns(m, Style._polyCoverage(pts, w, h), w, h)
    end)
end

-- _toneTileBB(cell, density) -> the tone's one period as a cell x cell BB8,
-- kept per (cell, density); masks are tiled from it with blits.
local _tile_bbs = {}
function Style._toneTileBB(cell, density)
    local t = Style._toneTile(cell, density)
    local bbt = _tile_bbs[t]
    if bbt then return bbt end
    bbt = newBB8(cell, cell)
    Style._writeRuns(bbt, t, cell, cell)
    _tile_bbs[t] = bbt
    return bbt
end

-- _toneMask(key, w, h, cell, densityAt) -> a w x h tone mask. densityAt(x)
-- gives the density at column x (a fade); it is taken once per cell-wide
-- band. One strip cell px tall is tiled across, band by band, then copied
-- down the mask: about w / cell + h / cell blits, no pixel loop.
function Style._toneMask(key, w, h, cell, densityAt)
    return Style._maskWith(key, w, h, function(m)
        local sh = math.min(cell, h)
        local strip = newBB8(w, sh)
        for x = 0, w - 1, cell do
            local bw = math.min(cell, w - x)
            local d = densityAt(math.min(w - 1, x + bw / 2))
            if d > 0 then strip:blitFrom(Style._toneTileBB(cell, d), x, 0, 0, 0, bw, sh) end
        end
        for y = 0, h - 1, cell do
            m:blitFrom(strip, 0, y, 0, 0, w, math.min(sh, h - y))
        end
        pcall(function() strip:free() end)
    end)
end

-- _cacheSize() -> masks held (both generations), for tests.
function Style._cacheSize()
    local n = 0
    for _k in pairs(_new) do n = n + 1 end
    for _k in pairs(_old) do n = n + 1 end
    return n
end
function Style._clearCache()
    freeAll(_new); freeAll(_old)
    _new, _old, _count = {}, {}, 0
    freeAll(_tile_bbs)
    _tile_bbs = {}
end

local function blend(bb, mask, x, y, ink)
    require("lib/bookshelf_color").blendInk(bb, mask, x, y, mask:getWidth(), mask:getHeight(), ink)
end

-- The card's colours, as the widget being painted was built with them.
-- Taken when a widget is made (inside the module's render, when the host has
-- set this card's look: its own Style colours, the night slot or the theme
-- flip), never when it is painted: by then the host has put the shared look
-- back, and a repaint after a night toggle would mix the old text with new
-- strokes. widget() sets these around its paint.
local _paint_ink, _paint_paper
local function ink()
    if type(_paint_ink) ~= "nil" then return _paint_ink end
    return Kit().COLOR_PRIMARY
end
local function paper()
    if type(_paint_paper) ~= "nil" then return _paint_paper end
    return Kit().CARD_BG
end

local function rect(bb, x, y, w, h, c)
    if w > 0 and h > 0 then require("lib/bookshelf_color").paintRect(bb, x, y, w, h, c) end
end

-- ── Fonts ─────────────────────────────────────────────────────────────────

-- bundled(file, size, scale) -> face, bold through Bookshelf's font layer
-- (lib/bookshelf_fonts), as other modules take a bundled face: the file
-- when KOReader's font follows, the reader's chosen Bookshelf UI font (its
-- bold) when one is set. A file that will not load gives the UI font in
-- bold instead, and is not asked for again (a miss logs an error per call).
local _missing = {}
function Style._bundled(file, size, scale)
    if not _missing[file] then
        local ok, BFont = pcall(require, "lib/bookshelf_fonts")
        if ok and type(BFont) == "table" and BFont.getFace then
            local follow = not BFont.isFollow or BFont.isFollow()
            -- Bold for a chosen UI font (its bold file); not for the bundled
            -- file, which is already heavy and would be emboldened again.
            local ok2, f, b = pcall(BFont.getFace, BFont, file, Kit().sc(scale)(size),
                { bold = not follow })
            if ok2 and f then return f, b end
        end
        _missing[file] = true
    end
    return Kit().face(size, scale, { bold = true })
end
function Style._resetFonts() _missing = {} end

-- headFace(size, scale) -> the bold condensed face the captions use
-- (Roboto Condensed Bold, bundled), else the UI font in bold.
function Style.headFace(size, scale)
    return Style._bundled("RobotoCondensed-Bold.ttf", size, scale)
end

-- numFace(size, scale) -> the heavy face for chapter numbers (Inter
-- ExtraBold, bundled), else the UI font in bold.
function Style.numFace(size, scale)
    return Style._bundled("Inter-ExtraBold.ttf", size, scale)
end

-- ── Widgets ───────────────────────────────────────────────────────────────

-- widget(w, h, paint[, parts]) -> a Widget of w x h that paint draws;
-- free() frees the widgets in parts (its text).
local function widget(w, h, paint, parts)
    local Widget = require("ui/widget/widget")
    local Geom = require("ui/geometry")
    local W = Widget:extend{}
    -- This card's ink and paper, now, while the host has its look set.
    local K = Kit()
    local c_ink, c_paper = K.COLOR_PRIMARY, K.CARD_BG
    function W:getSize() return Geom:new{ w = w, h = h } end
    function W:paintTo(bb, x, y)
        self.dimen = Geom:new{ x = x, y = y, w = w, h = h }
        local si, sp = _paint_ink, _paint_paper
        _paint_ink, _paint_paper = c_ink, c_paper
        local ok, err = pcall(paint, bb, x, y)
        _paint_ink, _paint_paper = si, sp
        if not ok then error(err, 0) end
    end
    function W:free()
        for _i, p in ipairs(parts or {}) do
            if type(p) == "table" and p.free then pcall(p.free, p) end
        end
    end
    local o = W:new{}
    o.dimen = require("ui/geometry"):new{ w = w, h = h }
    return o
end

-- paintTone(bb, x, y, w, h, ink, opts) -- see the header.
function Style.paintTone(bb, x, y, w, h, c, opts)
    if w <= 0 or h <= 0 then return end
    opts = opts or {}
    local density = opts.density or 0.25
    local cell = math.max(2, math.floor(opts.cell or math.max(4, Kit().sc(opts.scale)(5))))
    local fade = opts.fade
    local key = table.concat({ "tone", w, h, density, cell, fade or "" }, ":")
    local mask = Style._toneMask(key, w, h, cell, function(px)
        if fade == "right" then return density * (1 - px / w) ^ 1.3 end
        if fade == "left" then return density * (px / w) ^ 1.3 end
        return density
    end)
    blend(bb, mask, x, y, c or ink())
end

-- tone{ width, height, density, fade, scale } -- see the header.
function Style.tone(o)
    local w, h = math.max(1, o.width), math.max(1, o.height)
    return widget(w, h, function(bb, x, y)
        Style.paintTone(bb, x, y, w, h, ink(), { density = o.density, fade = o.fade, scale = o.scale })
    end)
end

-- tab{ text, scale, size, max_width } -- see the header.
function Style.tab(o)
    local TextWidget = require("lib/bookshelf_colour_text")
    local sc = Kit().sc(o.scale)
    local f, b = Style.headFace(o.size or 12, o.scale)
    local padx, pady = sc(6), sc(1)
    local tw = TextWidget:new{ text = Style.upper(o.text), face = f, bold = b,
        fgcolor = paper(),
        max_width = o.max_width and math.max(sc(20), o.max_width - 2 * padx - sc(10)) or nil }
    local ts = tw:getSize()
    local h = ts.h + 2 * pady
    local slant = math.floor(h * 0.4 + 0.5)
    local w = ts.w + 2 * padx + slant
    local key = table.concat({ "tab", w, h, slant }, ":")
    return widget(w, h, function(bb, x, y)
        local mask = Style._maskWith(key, w, h, function(m)
            -- A box whose right edge leans: x < w - slant * (py / h). Each
            -- row is one fill and an antialiased edge pixel.
            local Blitbuffer = require("ffi/blitbuffer")
            for py = 0, h - 1 do
                local edge = w - slant * ((py + 0.5) / h)
                local full = math.floor(edge)
                if full > 0 then m:paintRect(0, py, full, 1, Blitbuffer.Color8(255)) end
                local frac = edge - full
                if frac > 0 and full < w then
                    m:setPixel(full, py, Blitbuffer.Color8(math.floor(frac * 255 + 0.5)))
                end
            end
        end)
        blend(bb, mask, x, y, ink())
        tw:paintTo(bb, x + padx, y + pady)
    end, { tw })
end

-- chapterHead{ kind, num, title, scale, max_width, size } -- see the header.
function Style.chapterHead(o)
    local TextWidget = require("lib/bookshelf_colour_text")
    local K = Kit()
    local sc = K.sc(o.scale)
    local size = o.size or 24
    local mw = math.max(sc(40), o.max_width or sc(300))
    local parts = {}
    if o.num ~= nil and o.num ~= "" then
        -- The translated tag around its number, in the translation's order.
        local pre, post = Style._tagParts(o.kind)
        local fh, bh = Style.headFace(math.floor(size * 0.5 + 0.5), o.scale)
        local function small(text)
            parts[#parts + 1] = TextWidget:new{ text = text, face = fh, bold = bh,
                fgcolor = K.COLOR_PRIMARY }
        end
        if pre ~= "" then small(pre) parts[#parts + 1] = sc(3) end
        local fn, bn = Style.numFace(size, o.scale)
        parts[#parts + 1] = TextWidget:new{ text = tostring(o.num), face = fn, bold = bn,
            fgcolor = K.COLOR_PRIMARY }
        if post ~= "" then parts[#parts + 1] = sc(3) small(post) end
        parts[#parts + 1] = sc(8)
    end
    if o.title and o.title ~= "" then
        local used = 0
        for _i, p in ipairs(parts) do used = used + (type(p) == "number" and p or p:getSize().w) end
        local room = mw - used
        if room >= sc(24) then
            parts[#parts + 1] = TextWidget:new{ text = o.title,
                face = K.face(o.title_size or math.floor(size * 0.6 + 0.5), o.scale),
                fgcolor = K.COLOR_PRIMARY, max_width = room }
        end
    end
    -- Share one baseline.
    local base, below, w = 0, 0, 0
    for _i, p in ipairs(parts) do
        if type(p) == "number" then w = w + p
        else
            local s, bl = p:getSize(), p:getBaseline()
            base = math.max(base, bl)
            below = math.max(below, s.h - bl)
            w = w + s.w
        end
    end
    w = math.min(w, mw)
    local h = base + below
    return widget(w, h, function(bb, x, y)
        local cx = x
        for _i, p in ipairs(parts) do
            if type(p) == "number" then cx = cx + p
            else
                p:paintTo(bb, cx, y + base - p:getBaseline())
                cx = cx + p:getSize().w
            end
        end
    end, parts)
end

-- toneBar{ width, height, fraction, scale } -- see the header.
function Style.toneBar(o)
    local w, h = math.max(4, o.width), math.max(3, o.height)
    local sc = Kit().sc(o.scale)
    local frac = math.max(0, math.min(1, o.fraction or 0))
    local muted = Kit().COLOR_MUTED
    return widget(w, h, function(bb, x, y)
        local c = ink()
        local fill = math.floor(w * frac + 0.5)
        -- The track a hairline through the middle, closed by a short tick at
        -- the end; the fill solid ink, full height. No screentone: that is
        -- the header band's alone.
        local t = math.max(1, sc(1))
        rect(bb, x, y + math.floor((h - t) / 2), w, t, muted)
        rect(bb, x + w - t, y, t, h, muted)
        rect(bb, x, y, fill, h, c)
    end)
end

-- bubble{ text, scale, max_width, size } -- see the header.
function Style.bubble(o)
    local TextWidget = require("lib/bookshelf_colour_text")
    local K = Kit()
    local sc = K.sc(o.scale)
    local tail = sc(8)
    local bw = math.max(1, sc(2))
    local padx, pady = sc(8), sc(2)
    local mw = o.max_width or sc(300)
    local f, b = Style.headFace(o.size or 13, o.scale)
    local tw = TextWidget:new{ text = o.text, face = f, bold = b, fgcolor = K.COLOR_PRIMARY,
        max_width = math.max(sc(20), mw - tail - 2 * padx - 2 * bw) }
    local ts = tw:getSize()
    local bh = ts.h + 2 * pady + 2 * bw
    local w, h = ts.w + 2 * padx + 2 * bw + tail, bh
    local r = math.floor(bh / 2)
    -- The tail: a wedge from the bubble's left edge out to the left, its tip
    -- low, ink outline over paper.
    local key = table.concat({ "btail", tail + bw * 2, bh, bw }, ":")
    local tw_, th = tail + bw * 2, bh
    local outer = { 0, th * 0.82, tw_, th * 0.38, tw_, th * 0.72 }
    local inner = { bw * 1.8, th * 0.82 - bw * 0.9, tw_, th * 0.38 + bw * 1.2, tw_, th * 0.72 - bw * 1.2 }
    return widget(w, h, function(bb, x, y)
        local Color = require("lib/bookshelf_color")
        local c, p = ink(), paper()
        local bx = x + tail
        Color.paintRoundedRect(bb, bx, y, w - tail, h, p, r)
        Color.paintBorder(bb, bx, y, w - tail, h, bw, c, r, true)
        local om = Style._polyMask(key .. ":o", tw_, th, outer)
        local im = Style._polyMask(key .. ":i", tw_, th, inner)
        blend(bb, om, x, y, c)
        blend(bb, im, x, y, p)
        tw:paintTo(bb, bx + bw + padx, y + bw + pady)
    end, { tw })
end

-- burst{ text, scale, size } -- see the header.
function Style.burst(o)
    local TextWidget = require("lib/bookshelf_colour_text")
    local K = Kit()
    local sc = K.sc(o.scale)
    local f, b = Style.headFace(o.size or 13, o.scale)
    local tw = TextWidget:new{ text = Style.upper(o.text), face = f, bold = b, fgcolor = K.COLOR_PRIMARY }
    local ts = tw:getSize()
    -- The text sits in the burst's inner ellipse: about 1.5x its box.
    local w = math.floor(ts.w * 1.45 + sc(14))
    local h = math.floor(ts.h * 1.6 + sc(12))
    w = math.max(w, math.floor(h * 1.15))
    local bw = math.max(1, sc(2))
    local spikes = math.max(10, math.min(18, math.floor(w / sc(9))))
    local outer = Style._burstPoints(w, h, spikes, 0.22, 0)
    local inner = Style._burstPoints(w, h, spikes, 0.22, bw * 2.4)
    local key = table.concat({ "burst", w, h, spikes, bw }, ":")
    return widget(w, h, function(bb, x, y)
        local om = Style._polyMask(key .. ":o", w, h, outer)
        local im = Style._polyMask(key .. ":i", w, h, inner)
        blend(bb, om, x, y, ink())
        blend(bb, im, x, y, paper())
        tw:paintTo(bb, x + math.floor((w - ts.w) / 2), y + math.floor((h - ts.h) / 2))
    end, { tw })
end

-- chip{ text, scale, max_width, size } -- see the header.
function Style.chip(o)
    local TextWidget = require("lib/bookshelf_colour_text")
    local K = Kit()
    local sc = K.sc(o.scale)
    local f, b = Style.headFace(o.size or 11, o.scale)
    local bw = math.max(1, sc(1))
    local padx, pady = sc(5), sc(1)
    local tw = TextWidget:new{ text = tostring(o.text or ""), face = f, bold = b,
        fgcolor = K.COLOR_PRIMARY,
        max_width = o.max_width and math.max(sc(20), o.max_width - 2 * (padx + bw)) or nil }
    local ts = tw:getSize()
    local w, h = ts.w + 2 * (padx + bw), ts.h + 2 * (pady + bw)
    return widget(w, h, function(bb, x, y)
        require("lib/bookshelf_color").paintBorder(bb, x, y, w, h, bw, ink(), sc(3), true)
        tw:paintTo(bb, x + bw + padx, y + bw + pady)
    end, { tw })
end

-- panel{ width, height, child, scale, density? } -- see the header.
function Style.panel(o)
    local K = Kit()
    local sc = K.sc(o.scale)
    local w, h = math.max(1, o.width), math.max(1, o.height)
    local cs = o.child:getSize()
    local bw = math.max(1, sc(2))
    local padx, pady = sc(14), sc(10)
    local boxw = math.min(w - 2 * bw, cs.w + 2 * (padx + bw))
    local boxh = math.min(h - 2 * bw, cs.h + 2 * (pady + bw))
    return widget(w, h, function(bb, x, y)
        local c, p = ink(), paper()
        local Color = require("lib/bookshelf_color")
        Style.paintTone(bb, x + bw, y + bw, w - 2 * bw, h - 2 * bw, c,
            { density = o.density or 0.22, cell = math.max(4, sc(5)) })
        Color.paintBorder(bb, x, y, w, h, bw, c)
        -- The caption box: paper, outlined, the child in its middle.
        local bx, by = x + math.floor((w - boxw) / 2), y + math.floor((h - boxh) / 2)
        rect(bb, bx, by, boxw, boxh, p)
        Color.paintBorder(bb, bx, by, boxw, boxh, bw, c)
        o.child:paintTo(bb, bx + math.floor((boxw - cs.w) / 2), by + math.floor((boxh - cs.h) / 2))
    end, { o.child })
end

-- backdropExtra(child_w, scale) -> how much the backdrop adds to the child's
-- width and height, so a caller can size the child to leave room for it.
function Style.backdropExtra(cw, scale)
    return math.max(3, math.min(Kit().sc(scale)(10), math.floor((cw or 0) * 0.12)))
end

-- backdrop{ child, scale } -- see the header.
function Style.backdrop(o)
    local K = Kit()
    local sc = K.sc(o.scale)
    local cs = o.child:getSize()
    local off = Style.backdropExtra(cs.w, o.scale)
    local w, h = cs.w + off, cs.h + off
    local bw = math.max(1, sc(2))
    return widget(w, h, function(bb, x, y)
        local c = ink()
        local Color = require("lib/bookshelf_color")
        -- The panel: up and to the right of the child, behind it.
        local px, py, pw, ph = x + off, y, cs.w, cs.h
        Style.paintTone(bb, px + bw, py + bw, pw - 2 * bw, ph - 2 * bw, c,
            { density = 0.32, cell = math.max(4, sc(4)) })
        Color.paintBorder(bb, px, py, pw, ph, bw, c)
        o.child:paintTo(bb, x, y + off)
    end, { o.child })
end

-- ── The card system ───────────────────────────────────────────────────────
-- See "Design system" in the header. Everything below is built from it, so
-- the five cards share one grid, one type scale and one frame.

-- Type roles at 100%: { face, size }. "head" is the bold condensed face,
-- "num" the heavy one, "ui" the reader's UI font.
Style.TYPE = {
    caption = { "head", 12 },   -- the caption block (capitals)
    title   = { "head", 18 },   -- a title, a headline
    number  = { "num",  24 },   -- the big figure: a chapter, a count
    unit    = { "head", 12 },   -- the short unit beside it: CH., BOOKS (capitals)
    body    = { "ui",   14 },   -- a sentence, a list row's label
    meta    = { "ui",   12 },   -- a time, a size, an author (muted)
    action  = { "head", 13 },   -- the bubble's words
}

-- space(scale) -> { xs, s, m, l }: the spacing scale, 4, 8, 12, 16 px at 100%.
function Style.space(scale)
    local sc = Kit().sc(scale)
    return { xs = sc(4), s = sc(8), m = sc(12), l = sc(16) }
end

-- cardScale(ctx) -> the scale a card is drawn at. The cards size themselves
-- (self_sized), so the five show the same type size at the same cell size:
-- the cell against a reference card (500 x 300 at 100%), held to 65..150%,
-- times the reader's module text size. The start menu (no cell): by width.
function Style.cardScale(ctx)
    local w, h = ctx.width or 500, ctx.height
    local f
    if h and h > 0 then
        f = math.min(w / 500, h / 300)
        f = math.max(0.65, math.min(1.5, f))
    else
        f = math.max(0.8, math.min(1.1, w / 560))
    end
    local mult = 100
    if h and h > 0 then
        local ok, v = pcall(function()
            return require("lib/bookshelf_settings_store").read("hero_module_font_scale", 100)
        end)
        if ok and tonumber(v) then mult = tonumber(v) end
    end
    return math.floor((ctx.scale or 100) * f * mult / 100 + 0.5)
end

-- face(role, scale) -> face, bold for a type role.
function Style.face(role, scale)
    local t = Style.TYPE[role] or Style.TYPE.body
    if t[1] == "head" then return Style.headFace(t[2], scale) end
    if t[1] == "num" then return Style.numFace(t[2], scale) end
    return Kit().face(t[2], scale)
end

-- text{ role, text, width, scale, lines?, muted? } -> a text widget in a
-- type role: one line cut to width, or up to `lines` lines (ellipsised).
function Style.text(o)
    local K = Kit()
    local f, b = Style.face(o.role, o.scale)
    local color = (o.muted or o.role == "meta") and K.COLOR_MUTED or K.COLOR_PRIMARY
    local text = tostring(o.text or "")
    if o.role == "caption" or o.role == "unit" then text = Style.upper(text) end
    if o.lines and o.lines > 1 and o.width then
        local TextBoxWidget = require("ui/widget/textboxwidget")
        local args = { text = text, face = f, bold = b, width = math.max(1, o.width),
            fgcolor = color, bgcolor = K.CARD_BG, alignment = "left", height_adjust = true }
        local tb = TextBoxWidget:new(args)
        local lh = tb.line_height_px
        if lh and tb:getSize().h > lh * o.lines + 1 then
            if tb.free then tb:free() end
            args.height = lh * o.lines
            args.height_overflow_show_ellipsis = true
            tb = TextBoxWidget:new(args)
        end
        return tb
    end
    local TextWidget = require("lib/bookshelf_colour_text")
    return TextWidget:new{ text = text, face = f, bold = b, fgcolor = color, max_width = o.width }
end

-- _numberParts(template, n) -> before, number, after: a translated "%1 new"
-- split around its number, trimmed, so a figure and its unit can be set apart
-- in the translation's order.
function Style._numberParts(template, n)
    local pre, post = tostring(template):match("^(.-)%%1(.*)$")
    if not pre then pre, post = tostring(template), "" end
    local function trim(x) return (x:gsub("^%s+", ""):gsub("%s+$", "")) end
    return trim(pre), tostring(n), trim(post)
end

-- figure{ value, unit?, before?, note?, scale, size? } -> the big number
-- with its unit (capitals) on one baseline: "12 BOOKS", "CH. 13"; note (meta,
-- muted) after them on the same baseline.
function Style.figure(o)
    local TextWidget = require("lib/bookshelf_colour_text")
    local K = Kit()
    local sc = K.sc(o.scale)
    local size = o.size or Style.TYPE.number[2]
    local fn, bn = Style.numFace(size, o.scale)
    local fu, bu = Style.headFace(math.floor(size * 0.43 + 0.5), o.scale)
    local parts = {}
    local function unit(t)
        if t and t ~= "" then
            parts[#parts + 1] = TextWidget:new{ text = Style.upper(t), face = fu, bold = bu,
                fgcolor = K.COLOR_PRIMARY }
        end
    end
    unit(o.before)
    if #parts > 0 then parts[#parts + 1] = sc(3) end
    parts[#parts + 1] = TextWidget:new{ text = tostring(o.value), face = fn, bold = bn,
        fgcolor = K.COLOR_PRIMARY }
    if o.unit and o.unit ~= "" then parts[#parts + 1] = sc(4) unit(o.unit) end
    if o.note and o.note ~= "" then
        parts[#parts + 1] = sc(12)
        local fm, bm = Style.face("meta", o.scale)
        parts[#parts + 1] = TextWidget:new{ text = o.note, face = fm, bold = bm, fgcolor = K.COLOR_MUTED }
    end
    local base, below, w = 0, 0, 0
    for _i, p in ipairs(parts) do
        if type(p) == "number" then w = w + p
        else
            local s, bl = p:getSize(), p:getBaseline()
            base = math.max(base, bl)
            below = math.max(below, s.h - bl)
            w = w + s.w
        end
    end
    local h = base + below
    local W = widget(w, h, function(bb, x, y)
        local cx = x
        for _i, p in ipairs(parts) do
            if type(p) == "number" then cx = cx + p
            else
                p:paintTo(bb, cx, y + base - p:getBaseline())
                cx = cx + p:getSize().w
            end
        end
    end, parts)
    W.baseline = base
    return W
end

-- figureParts(o, tw) -> parts for Style.layout: the figure with its note on
-- one line when that fits tw, else the figure and the note under it.
function Style.figureParts(o, tw)
    if o.note and o.note ~= "" then
        local f = Style.figure(o)
        if f:getSize().w <= tw then return { { w = f } } end
        f:free()
    end
    local c = {}
    for k, v in pairs(o) do c[k] = v end
    local note = c.note
    c.note = nil
    local list = { { w = Style.figure(c) } }
    if note and note ~= "" then
        list[#list + 1] = { gap = Style.space(o.scale).xs, w = Style.text{ role = "meta", text = note,
            width = tw, scale = o.scale } }
    end
    return list
end

-- header{ text, width, scale } -> the header band: the screentone across
-- the whole width, fading out to the right, with the caption block laid
-- over its left end, so the block and the tone read as one band. The
-- cards' one screentone.
function Style.header(o)
    local tab = Style.tab{ text = o.text, scale = o.scale, max_width = o.width,
        size = Style.TYPE.caption[2] }
    local ts = tab:getSize()
    local tone = Style.tone{ width = o.width, height = ts.h, density = 0.5,
        fade = "right", scale = o.scale }
    return widget(o.width, ts.h, function(bb, x, y)
        tone:paintTo(bb, x, y)
        tab:paintTo(bb, x, y)
    end, { tab, tone })
end

-- rule{ width, scale } -> a hairline in the muted ink, between list rows.
function Style.rule(o)
    local h = math.max(1, Kit().sc(o.scale)(1))
    local c = Kit().COLOR_MUTED
    return widget(o.width, h, function(bb, x, y) rect(bb, x, y, o.width, h, c) end)
end

-- row{ label, value?, unit?, meta?, bar?, cover?, width, height?, scale }
-- -> a list row: the label (body), the meta under it (muted), the value and
-- its unit at the right (a small figure), a bar of `bar` (0..1) under the
-- label, and the cover (a book record) at the left when height is given.
function Style.row(o)
    local K = Kit()
    local sc = K.sc(o.scale)
    local sp = Style.space(o.scale)
    local w = o.width
    local fig = o.value ~= nil and Style.figure{ value = o.value, unit = o.unit, scale = o.scale,
        size = o.big and 22 or 16 } or nil
    local fw = fig and (fig:getSize().w + sp.s) or 0
    local cover, cw = nil, 0
    if o.cover and o.height then
        local ch = o.height
        cw = math.floor(ch * 2 / 3)
        cover = require("lib/bookshelf_spine_widget"):new{ book = o.cover, width = cw, height = ch,
            show_status = false }
        cw = cw + sp.m
    end
    local tw = math.max(sc(20), w - cw - fw)
    local label = Style.text{ role = o.big and "title" or "body", text = o.label, width = tw,
        scale = o.scale }
    local meta = (o.meta and o.meta ~= "") and Style.text{ role = "meta", text = o.meta, width = tw,
        scale = o.scale } or nil
    local bar = o.bar and Style.toneBar{ width = tw, height = math.max(3, sc(5)),
        fraction = o.bar, scale = o.scale } or nil
    local lh = label:getSize().h
    local col_h = lh + (meta and meta:getSize().h or 0) + (bar and (sp.xs + bar:getSize().h) or 0)
    local h = math.max(o.height or 0, col_h, fig and fig:getSize().h or 0)
    if meta and o.height and col_h > o.height then
        meta:free(); meta = nil
        col_h = lh + (bar and (sp.xs + bar:getSize().h) or 0)
    end
    local ty = math.floor((h - col_h) / 2)
    return widget(w, h, function(bb, x, y)
        if cover then cover:paintTo(bb, x, y) end
        local cy = y + ty
        label:paintTo(bb, x + cw, cy)
        cy = cy + lh
        if meta then meta:paintTo(bb, x + cw, cy) cy = cy + meta:getSize().h end
        if bar then bar:paintTo(bb, x + cw, cy + sp.xs) end
        if fig then
            local fs = fig:getSize()
            -- The figure on the label's baseline when they share a line.
            local fy = y + ty + label:getBaseline() - fig.baseline
            if meta or bar then fy = y + math.floor((h - fs.h) / 2) end
            fig:paintTo(bb, x + w - fs.w, fy)
        end
    end, { cover, label, meta, bar, fig })
end

-- list{ items, width, room?, scale, thumbs?, max?, more? } -> widget,
-- regions, shown: list rows (Style.row) top down, a hairline between, as
-- many as fit room (all without one, up to max). items: { label, meta,
-- value, unit, bar, cover, id }. thumbs: rows show their covers when each
-- can be at least 52 px (at 100%) tall. more(n) -> words for the last place
-- when n rows are left out ("+2 more"). nil when not even one row fits.
function Style.list(o)
    local K = Kit()
    local sc = K.sc(o.scale)
    local sp = Style.space(o.scale)
    local w = o.width
    local items = o.items or {}
    local n = #items
    if o.max then n = math.min(n, o.max) end
    if n == 0 then return nil, {}, 0 end
    local gap = sp.s            -- a row, the hairline in the middle of the gap, a row
    local function make(it, h, big)
        return Style.row{ label = it.label, meta = it.meta, value = it.value, unit = it.unit,
            bar = it.bar, cover = h and it.cover or nil, width = w, height = h, big = big,
            scale = o.scale }
    end
    -- A plain row's height, measured on the first.
    local probe = make(items[1])
    local ph = probe:getSize().h
    probe:free()
    local room = o.room
    local fit = n
    if room then fit = math.min(n, math.floor((room + gap) / (ph + gap))) end
    if fit < 1 then return nil, {}, 0 end
    -- Covers: when the rows shown can each be a cover tall enough to read.
    local rh, big
    if o.thumbs and room then
        local tmin, tmax = sc(60), sc(110)
        local k = math.min(n, math.floor((room + gap) / (tmin + gap)))
        -- Covers only when they do not cost rows: as many as plain rows show,
        -- or three at least.
        if k >= 1 and k >= math.min(fit, 3) then
            fit = k
            rh = math.min(tmax, math.floor((room - (k - 1) * gap) / k))
            big = rh >= sc(84)
        end
    end
    local rows, regions, y, shown, more
    -- Lay out `fit` rows; rows taller than planned (a title on two lines)
    -- can overrun the room, then one fewer.
    local function lay()
    shown = fit
    more = (o.more and shown < #items and shown >= 2) and (#items - shown + 1) or nil
    rows, regions, y = {}, {}, 0
    for i = 1, shown do
        local wd
        if more and i == shown then
            wd = Style.text{ role = "meta", text = o.more(more), width = w, scale = o.scale }
        else
            wd = make(items[i], rh, big)
        end
        if i > 1 then
            local r = Style.rule{ width = w, scale = o.scale }
            rows[#rows + 1] = { r, 0, y + math.floor((gap - r:getSize().h) / 2) }
            y = y + gap
        end
        rows[#rows + 1] = { wd, 0, y }
        local h = wd:getSize().h
        if items[i].id and not (more and i == shown) then
            regions[#regions + 1] = { id = items[i].id, x = 0, y = math.max(0, y - math.floor(gap / 2)),
                w = w, h = h + gap }
        end
        y = y + h
    end
    end
    lay()
    while room and y > room and fit > 1 do
        for _i, r in ipairs(rows) do r[1]:free() end
        fit = fit - 1
        lay()
    end
    if room and y > room then
        for _i, r in ipairs(rows) do r[1]:free() end
        return nil, {}, 0
    end
    return Style.canvas(w, y, rows), regions, more and (shown - 1) or shown
end

-- placeholder{ width, height, text, scale } -> a blank cover: an ink outline
-- with the text (a "?") large in its middle.
function Style.placeholder(o)
    local K = Kit()
    local sc = K.sc(o.scale)
    local w, h = o.width, o.height
    local size = math.max(12, math.floor(h * 0.45 * 100 / (o.scale or 100)))
    local fn, bn = Style.numFace(size, o.scale)
    local q = require("lib/bookshelf_colour_text"):new{ text = o.text or "?", face = fn, bold = bn,
        fgcolor = K.COLOR_PRIMARY }
    local bw = math.max(1, sc(2))
    return widget(w, h, function(bb, x, y)
        require("lib/bookshelf_color").paintBorder(bb, x, y, w, h, bw, ink())
        local qs = q:getSize()
        q:paintTo(bb, x + math.floor((w - qs.w) / 2), y + math.floor((h - qs.h) / 2))
    end, { q })
end

-- action(texts, max_width, scale) -> the speech bubble with the longest of
-- texts (a list, longest first, or one string) that fits max_width.
function Style.action(texts, max_width, scale)
    if type(texts) ~= "table" then texts = { texts } end
    for i, t in ipairs(texts) do
        local b = Style.bubble{ text = t, scale = scale, max_width = 10 * max_width,
            size = Style.TYPE.action[2] }
        if b:getSize().w <= max_width or i == #texts then
            if b:getSize().w <= max_width then return b end
            b:free()
            return Style.bubble{ text = t, scale = scale, max_width = max_width, size = Style.TYPE.action[2] }
        end
        b:free()
    end
end

-- canvas(w, h, items) -> widgets placed at { widget, x, y } in a w x h box.
function Style.canvas(w, h, items)
    local list = {}
    for _i, it in ipairs(items) do list[#list + 1] = it[1] end
    return widget(w, h, function(bb, x, y)
        for _i, it in ipairs(items) do it[1]:paintTo(bb, x + it[2], y + it[3]) end
    end, list)
end

local function sumH(parts, sp)
    local h = 0
    for i, p in ipairs(parts) do
        h = h + p.w:getSize().h + (i > 1 and (p.gap or sp.s) or 0)
    end
    return h
end

-- layout(ctx, spec) -> widget, regions: a whole card in the system.
--   spec.caption  the header band's words
--   spec.cover    { record = book } or { widget = fn(w, h) }, id = region id,
--                 share = most of the width it takes (default 0.5); the left
--                 column, as tall as the body, 2:3; no room, none
--   spec.parts    fn(tw, scale) -> { { w = widget, id?, gap?, drop? } ... }:
--                 the text column, top down. drop = n: left out (highest n
--                 first) when the column is too short
--   spec.foot     fn(tw, scale) -> the same, set at the foot of the column;
--                 under a cover that ends well short of the card, across it
--   spec.fill     fn(tw, room, scale, below) -> widget, regions | nil: what fills
--                 the room left between the parts and the foot (a list, a
--                 description); its regions are its own (0, 0 at its corner);
--                 below: spec.below has room under the cover this time
--   spec.below    fn(width, room, scale) -> widget | nil: under a cover that
--                 ends before the card does, across the whole width
--   spec.action   { texts = { long, short... }, id }: the speech bubble, at
--                 the bottom right
--   spec.body_id  a region over the text column (not the bubble)
--   spec.fill_needed  the fill is the point of the card: when it gets no
--                 room, the droppable parts go to make some
-- Drawn at Style.cardScale(ctx). Without a cell (the start menu) the card is
-- as tall as it needs, at most ctx.max_height.
function Style.layout(ctx, spec)
    local K = Kit()
    local scale = Style.cardScale(ctx)
    local sc = K.sc(scale)
    local sp = Style.space(scale)
    local W = math.max(sc(60), ctx.width or 300)
    local H = (ctx.height and ctx.height > 0) and ctx.height or nil
    local cap = H or ctx.max_height
    local function free(x) if x and x.free then pcall(x.free, x) end end

    local function build(o)
        local items, regions = {}, {}
        local top = 0
        if spec.caption and not o.no_header then
            local hdr = Style.header{ text = spec.caption, width = W, scale = scale }
            items[#items + 1] = { hdr, 0, 0 }
            top = hdr:getSize().h + sp.m
        end
        -- The cover column.
        local cw, ch = 0, 0
        local function coverSize(body_h)
            if not spec.cover or o.no_cover then return 0, 0 end
            local h = body_h
            local w = math.floor(h * 2 / 3)
            w = math.min(w, math.floor(W * (spec.cover.share or 0.5)), W - sc(180) - sp.m)
            if w < sc(44) then return 0, 0 end
            return w, math.min(h, math.floor(w * 3 / 2))
        end
        local body_h = H and (H - top) or nil
        local tx, tw
        -- A strip (much wider than tall) with no cover: the fill gets a
        -- column of its own at the right, beside the parts.
        local strip, fx, fw_ = false, nil, nil
        local function columns(bh)
            cw, ch = coverSize(bh)
            tx = cw > 0 and (cw + sp.m) or 0
            tw = W - tx
            strip = H and cw == 0 and spec.fill and W >= H * 2.4 and not o.no_strip or false
            if strip then
                local pw = math.floor(W * 0.4)
                fx, fw_ = pw + sp.l, W - pw - sp.l
                tw = pw
            end
        end
        local parts, foot, bub, bh
        -- wide_foot: a cover that ends well before the card does (a tall
        -- cell) has the foot under it, across the card.
        local wide_foot = false
        local function makeText()
            parts = spec.parts and spec.parts(tw, scale) or {}
            if o.lean then
                local kept = {}
                for _i, p in ipairs(parts) do
                    if p.drop then free(p.w) else kept[#kept + 1] = p end
                end
                parts = kept
            end
            if spec.action and not o.no_action then
                -- At most 60% of the card: the action, not a headline.
                bub = Style.action(spec.action.texts, math.min(tw, math.floor(W * 0.6)), scale)
                bh = bub:getSize().h
            else
                bub, bh = nil, 0
            end
            wide_foot = spec.foot and cw > 0 and body_h
                and (ch + sp.m + sc(40)) <= (body_h - (bub and (bh + sp.s) or 0)) or false
            foot = spec.foot and spec.foot(wide_foot and W or tw, scale) or {}
        end
        if body_h then
            columns(body_h)
            makeText()
        else
            -- No cell: the column at a guessed width, its natural height
            -- sets the cover's.
            columns(sc(200))
            makeText()
            local need = sumH(parts, sp) + (#foot > 0 and (sp.s + sumH(foot, sp)) or 0)
                + (bub and (sp.s + bh) or 0)
            for _i, p in ipairs(parts) do free(p.w) end
            for _i, p in ipairs(foot) do free(p.w) end
            free(bub)
            local want = math.max(need, sc(150))
            if cap then want = math.min(want, cap - top) end
            columns(want)
            makeText()
        end
        -- The text column's height: to the bubble, or (no cell) natural.
        local col_h = body_h and (body_h - (bub and (bh + sp.s) or 0)) or nil
        -- Room under a cover that ends before the column does: spec.below
        -- takes it, across the card (fill is told, so it can leave its piece
        -- for there).
        local has_below = spec.below and cw > 0 and col_h
            and (top + col_h) - (top + ch + sp.m) >= sc(48) or false
        -- Too much for the column: drop parts, highest drop first.
        local function need()
            return sumH(parts, sp) + ((#foot > 0 and not wide_foot) and (sp.m + sumH(foot, sp)) or 0)
        end
        if col_h then
            while need() > col_h do
                local hi, at = nil, nil
                for i, p in ipairs(parts) do
                    if p.drop and (not hi or p.drop > hi) then hi, at = p.drop, i end
                end
                for i, p in ipairs(foot) do
                    if p.drop and (not hi or p.drop > hi) then hi, at = p.drop, -i end
                end
                if not at then break end
                if at > 0 then free(parts[at].w); table.remove(parts, at)
                else free(foot[-at].w); table.remove(foot, -at) end
            end
        end
        -- Place the parts.
        local y = top
        local text_bottom = top
        for i, p in ipairs(parts) do
            if i > 1 then y = y + (p.gap or sp.s) end
            items[#items + 1] = { p.w, tx, y }
            local ps = p.w:getSize()
            if p.id then regions[#regions + 1] = { id = p.id, x = tx, y = y, w = tw, h = ps.h } end
            y = y + ps.h
        end
        text_bottom = y
        local foot_h = #foot > 0 and sumH(foot, sp) or 0
        local col_end = col_h and (top + col_h) or nil
        local foot_y = col_end and (col_end - foot_h) or (y + (#parts > 0 and sp.m or 0))
        if #foot > 0 and not wide_foot then foot_y = math.max(foot_y, y + (#parts > 0 and sp.s or 0)) end
        local filled = false
        -- A strip: the fill in its own column, from the top to the bubble.
        if strip then
            local room = col_h
            local fwid, fregs = spec.fill(fw_, room, scale, false)
            if fwid then
                filled = true
                items[#items + 1] = { fwid, fx, top }
                for _i, r in ipairs(fregs or {}) do
                    local c = {}
                    for k, v in pairs(r) do c[k] = v end
                    c.x, c.y = r.x + fx, r.y + top
                    regions[#regions + 1] = c
                end
            end
        end
        -- The fill, in the room between.
        if spec.fill and not strip then
            local fy = y + (#parts > 0 and sp.m or 0)
            local room = col_end and (foot_y - (#foot > 0 and sp.m or 0) - fy) or nil
            if not col_end and cap then
                room = cap - fy - (foot_h > 0 and (foot_h + sp.m) or 0) - (bub and (bh + sp.s) or 0)
            end
            if not room or room > 0 then
                local fw, fregs = spec.fill(tw, room, scale, has_below)
                if fw then
                    filled = true
                    items[#items + 1] = { fw, tx, fy }
                    for _i, r in ipairs(fregs or {}) do
                        local c = {}
                        for k, v in pairs(r) do c[k] = v end
                        c.x, c.y = r.x + tx, r.y + fy
                        regions[#regions + 1] = c
                    end
                    y = fy + fw:getSize().h
                    text_bottom = y
                    if not col_end then foot_y = y + (#foot > 0 and sp.m or 0) end
                end
            end
        end
        local fy2 = foot_y
        local footx, footw = wide_foot and 0 or tx, wide_foot and W or tw
        for i, p in ipairs(foot) do
            if i > 1 then fy2 = fy2 + (p.gap or sp.s) end
            items[#items + 1] = { p.w, footx, fy2 }
            local ps = p.w:getSize()
            if p.id then regions[#regions + 1] = { id = p.id, x = footx, y = fy2, w = footw, h = ps.h } end
            fy2 = fy2 + ps.h
            text_bottom = math.max(text_bottom, fy2)
        end
        -- The bubble, bottom right.
        local total
        if body_h then
            total = H
        else
            total = math.max(top + ch, text_bottom + (bub and (sp.s + bh) or 0))
        end
        if bub then
            local bs = bub:getSize()
            local bx, by = W - bs.w, total - bs.h
            items[#items + 1] = { bub, bx, by }
            regions[#regions + 1] = { id = spec.action.id, x = bx - sp.xs, y = by - sp.xs,
                w = bs.w + sp.xs, h = bs.h + 2 * sp.xs }
        end
        if spec.body_id then
            table.insert(regions, 1, { id = spec.body_id, x = tx, y = 0, w = tw,
                h = math.max(1, (bub and (total - bh - sp.xs) or total)) })
        end
        -- The cover, and what goes under it.
        if cw > 0 then
            local cov
            if spec.cover.record then
                cov = require("lib/bookshelf_spine_widget"):new{ book = spec.cover.record,
                    width = cw, height = ch, show_status = false }
            else
                cov = spec.cover.widget(cw, ch)
            end
            items[#items + 1] = { cov, 0, top }
            if spec.cover.id then
                table.insert(regions, 1, { id = spec.cover.id, x = 0, y = top, w = cw, h = ch })
            end
            local under = math.max(top + ch, text_bottom) + sp.m
            local stop = (bub and (total - bh - sp.s) or total)
            if has_below and stop - under >= sc(40) then
                local bw_ = spec.below(W, stop - under, scale)
                if bw_ then items[#items + 1] = { bw_, 0, under } end
            end
        end
        -- Overflow, for the caller to try a smaller cut.
        local over = (cap and total > cap) or (col_end and text_bottom > col_end + 1)
            or (spec.fill_needed and not filled and not has_below) or false
        return items, regions, total, over
    end

    local items, regions, total, over = build({})
    -- The host cuts what spills: the header, then the cover, then the bubble
    -- go before anything spills.
    local cuts = { { no_header = true }, { no_header = true, no_cover = true },
        { no_header = true, no_cover = true, no_action = true } }
    if spec.fill_needed then
        -- What fills comes before the droppable parts: lean them out first.
        cuts = { { lean = true }, { no_header = true, lean = true },
            { no_header = true, no_cover = true, lean = true },
            { no_header = true, no_cover = true, no_action = true, lean = true } }
    end
    for _i, o in ipairs(cuts) do
        if not over then break end
        for _j, it in ipairs(items) do free(it[1]) end
        items, regions, total, over = build(o)
    end
    if cap then total = math.min(total, cap) end
    return Style.canvas(W, total, items), require("lib/bookshelf_mangadex_modules").clampRegions(regions, W, total)
end

return Style
