-- bookshelf_spine_shelf.lua
-- The "spines" shelf style: books stood edge-on along a shelf line, the way
-- a real bookcase presents them. Width from page count, height from the
-- cover's true aspect, colour from the cover's average tone, the title
-- running up the spine, the series number printed level at the foot the way
-- an encyclopedia set numbers its volumes. Favourites can face outwards
-- (front cover shown), bookstore style.
--
-- NOT lib/bookshelf_spine_widget.lua: that file, despite its name, is the
-- COVER TILE of the cover-grid shelf and predates this view. The pure
-- geometry for this view lives in lib/bookshelf_spine_layout.lua.
--
-- ── Night mode ──────────────────────────────────────────────────────────────
-- Night mode inverts the framebuffer at refresh, so every colour derived
-- from a cover is painted PRE-INVERTED (fill and text together) to display
-- as itself -- the same constantInNight treatment stack_display's ribbon
-- uses. The shelf line is UI chrome and inverts with the rest of the UI.

local BookshelfSettings = require("lib/bookshelf_settings_store")
local Blitbuffer     = require("ffi/blitbuffer")
local Device         = require("device")
local Screen         = Device.screen
local Space          = require("lib/bookshelf_space")
local Geom           = require("ui/geometry")
local GestureRange   = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget     = require("lib/bookshelf_colour_text")
local Widget         = require("ui/widget/widget")
local logger         = require("logger")
local BFont          = require("lib/bookshelf_fonts")
local CoverProgress  = require("lib/bookshelf_cover_progress")
local DownloadedMark = require("lib/bookshelf_downloaded_mark")
local Marks = require("lib/bookshelf_cover_marks")
local SpineLayout    = require("lib/bookshelf_spine_layout")
local BookBinding    = require("lib/bookshelf_book_binding")
local RoundCorner    = require("lib/bookshelf_round_corner")

local SpineShelf = {}

-- The shared wall clock. This file had its own, trying KOReader's old TimeVal
-- first: gone, so it fell back to os.clock, CPU time, which leaves out the
-- waits a cover decode spends reading its data (a page's covers reported at
-- 158 ms that took 557 ms on a PW5).
local _gettime = require("lib/bookshelf_gettime")

-- Gap between neighbouring spines, dp. Books on a real shelf TOUCH, and now
-- so do these: at 2dp a strip of wallpaper showed between every pair and the
-- row read as a rank of separate objects rather than a packed shelf
-- (maintainer). The hair of daylight was there to stop the hairline borders
-- doubling up; at zero they meet instead, and two adjacent board edges are
-- exactly what the join between two real books looks like.
SpineShelf.BOOK_GAP_DP = 0
-- Gap either side of a flattened group's run of spines, dp -- the visual
-- seam that keeps a series reading as a series once its stack is flattened.
SpineShelf.GROUP_GAP_DP = 12
-- ── The opening tilt's 2.5D model ───────────────────────────────────────────
-- One pair of angles drives every scale, so the face and the top move like
-- one rigid book instead of two tuned constants (user report: the fudged
-- 0.80 squash + arbitrary top growth didn't convince). Orthographic camera
-- pitched down by ALPHA (the same slightly-above viewpoint the standing
-- shelf implies: a spine of thickness D shows a top edge of D*sin(ALPHA),
-- which matches the standing page blocks at ALPHA ~= 12 deg). The book tips
-- forward by THETA about its bottom-front edge, so:
--   face height  scales by cos(ALPHA+THETA)/cos(ALPHA)
--   top depth    scales by sin(ALPHA+THETA)/sin(ALPHA)
--   and the tipped top edge is directly D*sin(ALPHA+THETA), where D is the
--   book's on-screen thickness -- the spine's WIDTH -- so fat books tip to
--   show broad tops and novellas barely any, with no separate rule.
-- ALPHA = 12 deg, THETA = 26 deg (face scale ~0.81, close to the 0.80 the
-- user calibrated by eye):
SpineShelf.TILT_FACE_SCALE = 0.806   -- cos(38 deg) / cos(12 deg)
SpineShelf.TILT_TOP_SCALE  = 2.96    -- sin(38 deg) / sin(12 deg)
SpineShelf.TILT_TOP_SIN    = 0.616   -- sin(38 deg): tipped top = thickness * this
-- The STANDING books' visible tops, from the same camera: a horizontal depth
-- d projects to d * sin(ALPHA) of screen height. What that depth IS differs
-- by how the book stands (user ruling): a face-out shows its THICKNESS above
-- the cover (page count), a spine-out shows its COVER WIDTH above the spine
-- (the book is turned 90 degrees, so its depth into the shelf is the cover).
-- Before this the face-out used an arbitrary 0.3 x thickness and the spine a
-- flat 5% of its height, so face-outs read as thick as spines were wide.
-- Single-sourced in lib/bookshelf_spine_layout.lua so the planner (which
-- sizes a face-out) and the painter (which carves a spine's top edge) cannot
-- drift apart. Kept as a field here because callers already read it.
SpineShelf.VIEW_SIN        = SpineLayout.VIEW_SIN   -- sin(12 deg)

-- The gap a FACE-OUT needs against anything it isn't serially attached to:
-- covers standing 2dp apart read as one slab (obvious once "All books"
-- face out). Between the book gap and the group gap on purpose -- group
-- boundaries must still read as the wider break. A face-out followed by
-- its own series' SPINES keeps the tight book gap: that adjacency is what
-- shows the run belongs to it (user ruling).
SpineShelf.FACE_GAP_DP = 12

-- The shelf recess (see rowWidget): how far up the books' stand height the
-- darkening reaches, how many bands it is built from, and how dark it gets at
-- the feet. Subtle on purpose -- this is meant to read as depth, not as a grey
-- stripe behind the books.
-- SpineShelf.fillLiftGap(bb, x, y, w, h) -- fill the space a lifted book
-- leaves on the shelf, by stretching the one-pixel column just LEFT of it
-- across the whole gap (the maintainer's design).
--
-- It replaced two looks. Over a wallpaper a solid black box: a translucent
-- ramp whose alpha the device's BB8A slot buffer dropped, kept because it
-- read clearly, and reported as "a thick black bar" (#446). On a plain page a
-- banded reproduction of the plank with full-strength strips down each side,
-- which never matched the plank around it. Whatever the shelf paints beside
-- the book -- recess, plank bands, front face -- now carries straight through
-- the gap row by row, so it is continuous with its surroundings by
-- construction. Night mode needs nothing of its own: the pixels copied are
-- already the right way round.
--
-- The column has to be read off the DESTINATION, after the row and every
-- book to the left have painted. A slot's cached render is a buffer of its
-- own (empty over a wallpaper, page ground otherwise) with nothing to the
-- left in it to copy -- so the render leaves the gap alone and says where it
-- is, and each path that draws a lifted book calls this after its blit.
--
-- WHERE the column comes from is the caller's to say (from_x), because "just
-- left of the gap" is only shelf for a FACE-OUT, which has face_gap either
-- side. Spines in a run stand flush -- the plan leaves them no gap -- so the
-- pixel left of a lifted spine is the next book, and stretching it paints a
-- band of that book (maintainer, on seeing it). A spine passes the column just
-- left of its whole flush block instead (flush_dx, from rowWidget; drawn
-- mirrored, right of it: SpineBookSlot:_liftFrom). Omitted, it is x-1.
--
-- A column that is off the buffer, or would be inside the gap itself, falls
-- back to the one just right of the gap. Clipped to the buffer; a gap with no
-- shelf on either side is left as it is.
function SpineShelf.fillLiftGap(bb, x, y, w, h, from_x)
    if not bb or not w or not h or w <= 0 or h <= 0 then return end
    local bw, bh = bb:getWidth(), bb:getHeight()
    if y < 0 then h = h + y; y = 0 end
    if y + h > bh then h = bh - y end
    if h <= 0 then return end
    local want = from_x or (x - 1)
    local from
    if want >= 0 and want < bw and (want < x or want >= x + w) then
        from = want
    elseif x + w >= 0 and x + w < bw then
        from = x + w
    end
    if not from then return end
    for xx = math.max(0, x), math.min(bw, x + w) - 1 do
        bb:blitFrom(bb, xx, y, from, y, 1, h)
    end
end

-- SpineShelf.nickFromBelow(bb, x, foot, w, n) -- the foot nick: each n x n
-- bottom corner of a book takes the shelf row directly BELOW its foot.
--
-- The maintainer's rule: "Spines should have a nick the same colour as the
-- shelf below, with or without the shadow on the shelf. This gives the foot a
-- softer very slightly rounded look that feels more like a real book." A copy
-- rather than a colour, so it is right whatever the shelf is there --
-- shadowed or lit, over a picture or not, day or night -- with nothing to
-- compute and nothing to keep in step. It replaced a painted CONTACT shade
-- (48 on the PW5, beside a border of 50: invisible, and the foot read as
-- square) for a standing book, and page white for a lifted one.
--
-- `foot` is one past the book's last row, so row `foot` is the shelf.
-- Between the corners the book's own foot stays; a spine too narrow for two
-- corners keeps its foot whole; a foot on the buffer's last row has no shelf
-- below it and is left. Uses nothing but the buffer, so it runs anywhere.
function SpineShelf.nickFromBelow(bb, x, foot, w, n)
    if not bb or not n or n <= 0 or not w or w <= 2 * n then return end
    local bw, bh = bb:getWidth(), bb:getHeight()
    if foot < 0 or foot >= bh then return end
    local function corner(cx)
        if cx < 0 or cx + n > bw then return end
        for dy = 1, n do
            local yy = foot - dy
            if yy >= 0 then bb:blitFrom(bb, cx, yy, cx, foot, n, 1) end
        end
    end
    corner(x)
    corner(x + w - n)
end

-- SpineShelf.finishSlot(bb, ox, oy, rec, from_x) -- what a spine slot paints
-- after its render lands, from the record the render made (_paint_after, at
-- slot origin ox, oy): a lifted book's gap, filled from from_x, and then the
-- foot nick. In that order, because a lifted book's foot is nicked from its
-- gap -- the shelf below it is the fill.
--
-- Not gated on the shadows setting. The shadows-off performance tweak skips
-- the recess painter, a band per column per slot; this pass measured 0.33ms
-- for forty spines' nicks and 0.044ms for a lifted gap on the PW5, about a
-- fifth of one full-page blit, and with shadows off the shelf it copies is
-- simply plain plank, which is still right.
function SpineShelf.finishSlot(bb, ox, oy, rec, from_x)
    if not rec then return end
    local g = rec.gap
    if g then
        SpineShelf.fillLiftGap(bb, ox + g.dx, oy + g.dy, g.w, g.h, from_x)
    end
    local f = rec.feet
    if f then
        SpineShelf.nickFromBelow(bb, ox + f.dx, oy + f.dy, f.w, f.n)
    end
end

-- The shelf recess: the shadow the books cast on the backboard behind them.
--
-- Runs from the plank's BACK EDGE -- where it starts at roughly the tone the
-- plank itself has there, so the two join rather than meeting at a step -- up
-- behind the books and a little past their tops. Only that little bit past
-- shows on a packed shelf; the rest is behind the books, and that is the
-- point: the shadow is continuous with the shelf, not a band floating above
-- the spines.
--
-- The top and side reaches are SEPARATE. A shadow that clears the spines by as
-- much above as beside them reads as a band floating over the shelf; what looks
-- like a book sitting in its own shadow is a tight top and a wider spill to the
-- sides, where the light rakes past the ends of the run.
--
-- Five bands to match plankBandT's own quantisation, so the shadow steps on
-- the same boundaries the plank surface does.
local RECESS_BANDS      = 5
local RECESS_MAX        = 0.46
-- What is left of the shadow at the TOP of its run. Not zero: the top is the
-- only part a packed shelf shows, and a gradient that reaches nothing there
-- is a shadow nobody can see. The plank end stays at full strength, so the
-- join is still seamless -- this only sets how far it has faded by the time
-- it clears the spines.
local RECESS_TOP_FRAC   = 0.50
local RECESS_HALO_DP    = 6      -- above the spines: tight
local RECESS_SIDE_DP    = 14     -- past the ends of the run: wider
-- Columns the end wedge is sliced into. Its top edge steps down across these
-- to meet the plank -- a raked shadow rather than a block bolted to the last
-- spine. On a 16-grey panel a stepped diagonal reads as a diagonal.
local RECESS_WEDGE_SLICES = 7
-- How much of the wedge's strength is lost by its far edge. 1.0 would fade it
-- to nothing exactly at the tip.
local RECESS_WEDGE_FADE   = 0.85
-- Banded on the halo's own height, so its fade is smooth over those few
-- pixels instead of one flat step.
-- How finely a raked span is sliced, and the height difference below which a
-- span is not worth slicing at all. A shelf of similar spines has a flat
-- horizon and must keep painting one strip per column, or this costs blends
-- for nothing.
local RECESS_RAKE_SLICES = 7
-- Ceiling on the slices one span may cost. Each strip is up to eleven blends,
-- so an unbounded "one slice per pixel" rake is a real bill on a busy row.
local RECESS_RAKE_MAX_SLICES = 16
local RECESS_RAKE_MIN_DP = 2

-- recessHorizon(cols, px) -> how tall the shadow stands at px, in the same
-- units as a column's h (px above the plank's back edge).
--
-- THE 45-DEGREE RULE, applied between books as well as past the ends of a
-- run. A book's shadow does not stop at its own edge and it does not extend
-- sideways at full height either: it leans over whatever is next to it and
-- falls away one pixel per pixel travelled. So the horizon at any point is
-- the tallest of (each book's height minus the distance to it).
--
-- A flat neighbour-max was tried here once and rejected -- the painter's own
-- comment records why: a short spine took a face-out's FULL shadow height
-- and the cover's outline stopped reading. This is not that. The tall book's
-- influence is gone again within its own height, so the outline survives and
-- the square step between the two does not.
--
-- Distance is measured to the first clear pixel on the right and to the
-- book's own first pixel on the left, so the two sides differ by one pixel
-- at the boundary. That is deliberate rather than worth a branch: one pixel
-- at the foot of a rake nobody can point at.
-- `field` picks what is being raked: "h" (default) is the shadow's TOP, the
-- shoulder it stands at; "foot" is its BASE on the plank. A face-out stands
-- one inset further back than the spines beside it, so its foot sits higher
-- up the board, and the gap between them used to drop square to the spines'
-- foot line hard against the cover. Same rule, same 45 degrees, other edge.
-- `reach` caps how far sideways a book's shadow is allowed to carry. Without
-- it a 250px spine ramps for 250px, which is both further than a shadow goes
-- and far too long to draw: the slices that have to render the diagonal get
-- spread over the whole run and come out as steps you can count -- most
-- obvious across a gap holding an ornament, which is the widest gap a row has
-- (maintainer). Same reach the end-of-run wedge uses, so a shadow travels the
-- same distance whether it leaves the run sideways or past its end.
function SpineShelf.recessHorizon(cols, px, field, reach)
    px = tonumber(px)
    if type(cols) ~= "table" or not px then return 0 end
    field = field or "h"
    reach = tonumber(reach)
    local best = 0
    for i = 1, #cols do
        local c = cols[i]
        if type(c) == "table" then
            local cx = tonumber(c.x) or 0
            local cw = tonumber(c.w) or 0
            local ch = tonumber(c[field]) or 0
            local d
            if px < cx then d = cx - px
            elseif px >= cx + cw then d = px - (cx + cw)
            else d = 0 end
            if not reach or d <= reach then
                local v = ch - d
                if v > best then best = v end
            end
        end
    end
    return best
end

local RECESS_HALO_BANDS = 6
-- Exponent on the halo's ramp. Above 1 it hugs zero for most of the run and
-- only lifts close to the spine, so the outer edge of the shadow disappears
-- into the wallpaper instead of starting at a visible step.
local RECESS_HALO_EASE  = 2.2

-- Rotation for the title run, and the reader's choice of it.
--
-- 270 = reads TOP-TO-BOTTOM, which is how a British or American book is
-- printed: stand one on a shelf and you tilt your head to the right to read
-- it. 90 = bottom-to-top, which is what Continental European printing uses.
-- A convention rather than a fact, and the shelf should match the shelf its
-- reader is looking at, so it is a setting (issue 410) with the British and
-- American form as the default.
--
-- Anything unrecognised comes back as the default rather than reaching
-- rotatedCopy, which takes 90/180/270 and would otherwise fail at paint time,
-- a long way from the setting that caused it.
--
-- THE GRADIENT BAND MOVES WITH THIS, and is derived from it at the one place
-- both are used rather than kept as a second constant that merely agrees.
-- Rotation maps scratch rows to screen columns, so reversing the rotation
-- reverses which end of the ramp the title band carries; leave the flip alone
-- and the band sits mirrored against the spine body it is painted on.
SpineShelf.TEXT_DIR_SETTING = "spine_text_direction"

function SpineShelf.titleRotation()
    local v = BookshelfSettings.read(SpineShelf.TEXT_DIR_SETTING, "top_down")
    if v == "bottom_up" then return 90 end
    return 270
end

-- White text needs to stay legible on the cover-derived fill, so the fill's
-- Rec.601 luminance is capped here; anything brighter is scaled down
-- preserving hue. 110/255 keeps roughly a 4.5:1 contrast against white.
local MAX_FILL_LUMA = 110

local SAMPLE_STEPS = 8

-- ── Night helpers ───────────────────────────────────────────────────────────

local function _nightMode()
    local ok, night = pcall(function()
        return require("lib/bookshelf_night_mode_sync").active()
    end)
    return ok and night or false
end

-- ── Book look: colour + aspect, cached per filepath ─────────────────────────

local _look_cache, _look_count = {}, 0
local LOOK_CACHE_MAX = 600

-- Hydrated stub answers (title / series number / pages / author), session
-- lifetime, keyed by filepath: group-member stubs are rebuilt on every
-- fetch, so per-record flags cannot carry this across page turns.
local _hydrate_cache = {}

-- Rendered-slot pixel cache, MODULE level: every page turn builds fresh
-- slot widgets, so a per-instance cache re-rendered the whole page (a
-- rotated-title TextWidget per book) on every turn. Keyed by book +
-- geometry + state; FIFO-evicted at ~3 pages' worth. The cache owns the
-- buffers; slots look up per paint and never free them.
local _render_cache, _render_order = {}, {}
-- What each cached render leaves for paint time (slot-relative): its feet,
-- and a lifted book's gap (see SpineShelf.finishSlot). A cache hit does not
-- run the render, so it cannot say. Dropped in _renderCacheDrop, the one
-- place every eviction goes through.
local _render_after = {}
local _render_bytes = 0
-- Leaned renders (_leanedRender) by key, and their bytes: each is kept
-- beside its book's upright render, so without an allowance of their own
-- leaning would push the uprights of the pages a turn comes back to out of
-- the cache. They get up to a quarter of the cap on top of it, so the
-- uprights keep the share they have with leaning off. Leaning off, the
-- tally stays 0 and costs a compare.
local _render_lean, _render_lean_bytes = {}, 0
-- Byte budget, not a count: a count cap that fits a greyscale device
-- would balloon 4x on an RGB32 screen. ~5MB holds roughly three pages of
-- slots on a PW5.
local RENDER_CACHE_MAX_BYTES = 5 * 1024 * 1024

local function _bbBytes(bbuf)
    local ok, n = pcall(function()
        local bpp = 1
        local t = bbuf.getType and bbuf:getType()
        if t == Blitbuffer.TYPE_BBRGB32 then bpp = 4
        elseif t == Blitbuffer.TYPE_BBRGB24 then bpp = 3
        elseif t == Blitbuffer.TYPE_BBRGB16 or t == Blitbuffer.TYPE_BB8A then bpp = 2
        end
        return bbuf:getWidth() * bbuf:getHeight() * bpp
    end)
    return ok and n or 0
end

local function _renderCacheDrop(key)
    _render_after[key] = nil
    local old_bb = _render_cache[key]
    if not old_bb then return end
    _render_cache[key] = nil
    local n = _bbBytes(old_bb)
    _render_bytes = _render_bytes - n
    if _render_lean_bytes > 0 and _render_lean[key] then
        _render_lean[key] = nil
        _render_lean_bytes = _render_lean_bytes - n
    end
    pcall(function() old_bb:free() end)
end

-- _renderCachePut(key, bbuf, leaned): leaned, it counts toward the leaned
-- renders' allowance too.
local function _renderCachePut(key, bbuf, leaned)
    if _render_cache[key] then
        -- Put again: one place in the order, the newest. Its old place
        -- left behind would be taken for the oldest render and drop this
        -- one early.
        _renderCacheDrop(key)
        for i = #_render_order, 1, -1 do
            if _render_order[i] == key then
                table.remove(_render_order, i)
                break
            end
        end
    end
    _render_order[#_render_order + 1] = key
    _render_cache[key] = bbuf
    local n = _bbBytes(bbuf)
    _render_bytes = _render_bytes + n
    if leaned then
        _render_lean[key] = true
        _render_lean_bytes = _render_lean_bytes + n
    end
    -- Over a wallpaper the slot buffers are BB8A, two bytes a pixel, so the
    -- same byte cap holds half as many slots and a page turn misses twice as
    -- often. The cap grows with them, within what a 512MB device can spare.
    local cap = SpineShelf.has_wallpaper and RENDER_CACHE_MAX_BYTES * 7 / 5
                or RENDER_CACHE_MAX_BYTES
    if _render_lean_bytes > 0 then cap = cap + math.min(_render_lean_bytes, cap / 4) end
    while _render_bytes > cap and #_render_order > 1 do
        local old_key = table.remove(_render_order, 1)
        _renderCacheDrop(old_key)
    end
end

-- invalidateRender(fp) — drop every cached render of one book (record
-- refresh, cover landing). fp is embedded at the front of each key.
function SpineShelf.invalidateRender(fp)
    if not fp then return end
    -- A stack's mapped top faces of this book (its cover changed), if
    -- stacks were ever drawn.
    local FSW = package.loaded["lib/bookshelf_flat_stack_widget"]
    if type(FSW) == "table" and FSW.dropFaces then pcall(FSW.dropFaces, fp) end
    local prefix = fp .. "|"
    for i = #_render_order, 1, -1 do
        local key = _render_order[i]
        if key:sub(1, #prefix) == prefix then
            table.remove(_render_order, i)
            _renderCacheDrop(key)
        end
    end
end

-- Sampled looks, scanned page counts and cached read status persist across
-- launches in lib/bookshelf_book_facts_db (SQLite). They used to be one Lua
-- table in the settings file, rewritten in full on every flush -- see that
-- module's header for the measurements, and for why the 1200-book cap that
-- lived here had to go rather than be raised.
local PERSIST_KEY = "spine_looks"   -- the legacy settings key, migrated once
local FactsDB, _migrated

-- _facts() -> the store, or nil when it will not open (a shelf must still
-- paint without it; everything here degrades to "we know nothing yet").
local function _facts()
    if FactsDB == nil then
        local ok, m = pcall(require, "lib/bookshelf_book_facts_db")
        FactsDB = (ok and m) or false
    end
    if FactsDB and not _migrated then
        _migrated = true
        -- Lift whatever the settings file still holds, ONCE. The new store is
        -- written and committed before the old key is dropped, so a migration
        -- interrupted half way costs nothing and simply runs again next
        -- launch -- the worst case is doing it twice, which is idempotent.
        pcall(function()
            local BookshelfSettings = require("lib/bookshelf_settings_store")
            local legacy = BookshelfSettings.read(PERSIST_KEY)
            if type(legacy) ~= "table" or next(legacy) == nil then return end
            local n = FactsDB.migrateFrom(legacy)
            FactsDB.flush()
            BookshelfSettings.save(PERSIST_KEY, nil)
            if BookshelfSettings.flush then BookshelfSettings.flush() end
            logger.dbg(string.format(
                "[bookshelf] migrated %d books of shelf facts out of the settings file", n))
        end)
    end
    return FactsDB or nil
end

local function _flushLooks()
    local F = _facts()
    if F then F.flush() end
end

-- Public flush for bulk writers (the page-count scanner persists hundreds of
-- entries in one pass and must not lose them to a mid-scan crash). One
-- transaction, not one commit per book.
function SpineShelf.flushPersist()
    _flushLooks()
end

-- prefetchFacts(fps) -- one read for a whole page of books, so the per-book
-- lookups below are table hits. The plan calls this before it walks its
-- entries.
function SpineShelf.prefetchFacts(fps)
    local F = _facts()
    if F then pcall(F.prefetch, fps) end
end


-- cachedProgress / persistProgress: page count and read status ride the
-- same persisted table as the looks, so a page of spines costs its sidecar
-- reads ONCE ever rather than once per page turn (DocSettings:open is a
-- flash read + parse per book on device). sk marks 'status known', so a
-- never-opened book (status legitimately nil) doesn't re-read its sidecar
-- forever. Invalidation: dropLook (book closed / record refreshed) clears
-- the whole entry, so the next plan re-reads once and re-persists.
-- The persisted status is only as good as the sidecar it came from, and
-- sidecars change behind our back: an edit made before the invalidation
-- hook existed, or a sidecar synced in from another device. Each book's
-- entry stores the sidecar's mtime and is validated against it once per
-- session; a mismatch clears the entry so the next plan re-reads the truth.
local _progress_validated = {}
-- Opened books whose sidecar has been checked for its own page numbers this
-- session (see the spine plan's thickness block).
local _stable_checked = {}

local function _sidecarMtime(fp)
    local ok, m = pcall(function()
        local DocSettings = require("docsettings")
        local sf = DocSettings:findSidecarFile(fp)
        if not sf then return 0 end
        local lfs = require("libs/libkoreader-lfs")
        return lfs.attributes(sf, "modification") or 0
    end)
    return ok and (m or 0) or 0
end

-- _remote(fp): a record of a source that is not a file on the device (an
-- OPDS entry, a path under a source's remote_prefix). It has no sidecar to
-- read and nothing of it is kept in the facts store: a 15,000-book source
-- shown as spines looked for 15,000 sidecars and wrote a row for each
-- (issue 658). The registry is only asked once it is loaded, which is the
-- only way a remote source can exist.
local function _remote(fp)
    if type(fp) ~= "string" then return false end
    if fp:find("^OPDS://") then return true end
    local Sources = package.loaded["lib/bookshelf_sources"]
    return type(Sources) == "table" and Sources.isRemotePath(fp) or false
end

-- sidecarMtime(fp) -> the book's sidecar's mtime, or 0 for none.
SpineShelf.sidecarMtime = function(fp) return _sidecarMtime(fp) end

function SpineShelf.cachedProgress(fp)
    -- Known, and nothing to know: the record carries what its source said.
    if _remote(fp) then return nil, nil, true end
    local F = fp and _facts()
    local e = F and F.get(fp)
    if not e then return nil, nil, false end
    if e.sk and not _progress_validated[fp] then
        _progress_validated[fp] = true
        if _sidecarMtime(fp) ~= (e.m or 0) then
            -- The sidecar moved under us: forget what we cached about its
            -- READ STATE. The scanned page count is not the sidecar's to
            -- invalidate, so it stays.
            F.put(fp, { s = false, sk = false, m = false })
            -- A count the sidecar gave (KOReader's own, or its stable page
            -- numbers) goes with it, to be read again. A scanned one comes
            -- back: returning nothing made the page-count scan take a
            -- counted book for an uncounted one (573).
            if e.psrc == "render" or e.psrc == "stable" then return nil, nil, false end
            return e.p, nil, false, e.psrc, false
        end
    end
    -- psrc: where the count came from (see persistProgress). opened: a
    -- sidecar existed when it was stored -- the one fact that tells an
    -- untagged count from before the tags (a scan's, or a rendered echo)
    -- apart.
    return e.p, e.s, e.sk == true, e.psrc, (tonumber(e.m) or 0) > 0
end

-- persistProgress(fp, pages, status, src)
--
-- src says where `pages` came from, and the spine's THICKNESS reads it
-- (issue 387, see thicknessPages):
--   "print"   the page-count scan's publisher page list or Hardcover edition:
--             the printed book's pages
--   "calibre" the page-count scan's copy of a Calibre custom column (issue
--             405), such as the Count Pages plugin's #pages
--   "filename" the page-count scan's copy of a p(N) marker in the file name,
--             when the reader kept file names among its sources
--   "user"    the page-count scan's headless render at the reader's own
--             global layout (lib/bookshelf_reader_layout): close to the count
--             the reader will show, so it is shown
--   "layout"  an older scan's render at crengine's built-in font, margins
--             and full screen: 3-4x short of the reader's count, and not
--             print scale either. Spine widths only, never SHOWN
--   "scan"    any of the scan's counts, stored before they were told apart
--   "stable"  the sidecar's stable page numbers, or a p(N) filename marker
--   "render"  the sidecar's stats.pages: KOReader's count at the reader's
--             OWN font and margins, which is why the same book changed width
--             once it had been opened
-- A rendered count never overwrites a scanned one: the plan persists what
-- readProgress answers for every book it shows, and that used to replace the
-- scan's layout-free count with the font-dependent one on first sight.
local SCAN_TAGS  = { print = true, user = true, calibre = true, filename = true,
                     layout = true, scan = true }
local SHOWN_TAGS = { print = true, user = true, calibre = true, filename = true,
                     stable = true, render = true }
SpineShelf.SCAN_TAGS = SCAN_TAGS

function SpineShelf.persistProgress(fp, pages, status, src)
    if not fp or _remote(fp) then return end
    local F = _facts()
    if not F then return end
    local e = F.get(fp)
    -- ...except by the book's own page numbers ("stable"): layout-free, so
    -- better than any scan, and the count the book shows everywhere. Kept
    -- behind a scan's count, a book showing its 406 printed pages stood on
    -- the shelf at the width of its 1272-page render.
    local keep_scan = e and SCAN_TAGS[e.psrc] and e.p and not SCAN_TAGS[src]
                      and src ~= "stable"
    F.put(fp, {
        p    = (not keep_scan) and pages or nil,
        psrc = (not keep_scan) and pages and src or nil,
        s    = status or false,
        sk   = true,
        m    = _sidecarMtime(fp),
    })
    _progress_validated[fp] = true
end

-- persistPages(fp, pages, src) -- a page-count scan's answer, and nothing else.
-- persistProgress also records the book's read status, which the scan had to
-- open every book's sidecar to learn: seconds of main-process work over a
-- library, while the shelf waited. The status is the plan's to record when it
-- shows the book; the scan only knows a count.
function SpineShelf.persistPages(fp, pages, src)
    if not fp or not pages then return end
    local F = _facts()
    if not F then return end
    F.put(fp, { p = pages, psrc = src })
end

-- shownPages(fp) -> the stored count, when it is one to show as the book's
-- page count; nil otherwise.
-- Reddit report: "page counts extracted by Bookshelf are way off, like a
-- factor of 4". They were renders at crengine's defaults ("layout"), served
-- everywhere a page count is read (%page_count, badges, sort) as though they
-- were the book's. A legacy "scan" could be one, and an untagged count from
-- before the tags could be anything, so none of those is shown; the next
-- scan counts those books again.
function SpineShelf.shownPages(fp)
    local pp, _s, _k, psrc = SpineShelf.cachedProgress(fp)
    if pp and SHOWN_TAGS[psrc] then return pp end
    return nil
end

-- thicknessPages(c) -> the page count a spine's WIDTH is drawn from.
--
-- Issue 387: "same length books look thicker when it's already read". The
-- width took whatever count the shelf had, and once a book is opened that is
-- KOReader's own rendered count -- at the reader's font size and margins, so
-- a book read in a large font grew and one read small shrank. Thickness is a
-- property of the book, so it prefers counts that do not depend on how it is
-- read, and uses the rendered one only when there is nothing else:
--
--   c.filename  a p(N) marker the reader put there on purpose
--   c.stable    stable page numbers (publisher page list / pagemap)
--   c.scan      the page-count scan's default-layout count
--   c.bim       a fixed-layout document's own page count (PDF, CBZ)
--   c.rendered  the rendered count, last
--
-- The %pages token and the hero keep the reading count: that is the number
-- of pages the reader actually turns. This is only the spine's width.
function SpineShelf.thicknessPages(c)
    return c.stable or c.scan or c.filename or c.bim or c.rendered
end

-- bookShape(look, pages, same_size) -> aspect, look, pages, height_aspect
--
-- The shape the planner sizes a book from, and the shape whose height it
-- stands at. A shelf's Book sizes is Varied by default: height from the
-- cover's shape, thickness from the page count. Equal height ("height")
-- keeps the cover's shape and the page count, so a face-out is as wide as
-- its cover and a spine as thick as its book, but stands every book at the
-- default height: a landscape strip collection as tall as the novels beside
-- it, and wide. Same stands every book at the default shape and thickness
-- (the shelf's Thickness % still applies on top), face-outs included.
--
-- Both give back the look as a COPY with the default aspect: the painter
-- reads a spine's top edge from it (the cover's width seen from above), and
-- the front face is what is left below that, so the default's edge is what
-- gives every book one front height. The cached look is shared with every
-- other view, so it is never changed.
function SpineShelf.bookShape(look, pages, same_size)
    if not same_size then return look.aspect, look, pages, look.aspect end
    local copy = {}
    for k, v in pairs(look) do copy[k] = v end
    copy.aspect = SpineLayout.DEFAULT_ASPECT
    if same_size == "height" then return look.aspect, copy, pages, copy.aspect end
    return copy.aspect, copy, nil, copy.aspect
end

-- sizePct(sizes, src) / bookScale(sizes, src): a book's Size, from Arrange
-- (lib/bookshelf_book_size), by its pose key. bookScale is nil for the
-- book's usual size.
function SpineShelf.sizePct(sizes, src)
    return require("lib/bookshelf_book_size").pct(sizes, SpineShelf.poseKey(src))
end
function SpineShelf.bookScale(sizes, src)
    return require("lib/bookshelf_book_size").scale(sizes, SpineShelf.poseKey(src))
end

-- faceOutCover(row_h, aspect, height_aspect) -> face_h, w: a face-out's
-- cover, px. Its height is the book's front face, the height its spine would
-- show turned the other way: the book's height on this row less the top edge
-- a spine-out carves (SpineLayout.topEdgeHeight). NOT the book's height less
-- its page block: that stood a face-out a whole top edge taller than its
-- neighbours, a book's thickness being far less than its cover width. Its
-- width from that height, so the cover stays true to its shape. plan() sizes
-- face-outs with it, and the warm-up of the covers ahead (faceOutSlot), so a
-- cover is warmed at the size it will be drawn.
function SpineShelf.faceOutCover(row_h, aspect, height_aspect)
    local h = SpineLayout.spineHeight(row_h, height_aspect)
    local face_h = h - SpineLayout.topEdgeHeight(h, height_aspect, Screen:scaleBySize(5))
    if face_h < Screen:scaleBySize(24) then face_h = Screen:scaleBySize(24) end
    return face_h, SpineLayout.faceOutWidth(face_h, aspect)
end

-- faceOutSlot(book, row_h, same_size) -> face_h, w: the cover the book would
-- stand face out with on this row, from the shape remembered for it
-- (knownLook: no decode) and the shelf's Book sizes (bookShape), as plan()
-- comes to it.
function SpineShelf.faceOutSlot(book, row_h, same_size)
    local aspect, _look, _pages, height_aspect = SpineShelf.bookShape(
        SpineShelf.knownLook(book) or {}, nil, same_size)
    return SpineShelf.faceOutCover(row_h, aspect, height_aspect)
end

local function _sampleAverage(bb)
    local n, r, g, b = 0, 0, 0, 0
    local w, h = bb:getWidth(), bb:getHeight()
    if not (w and h and w > 1 and h > 1) then return nil end
    for sy = 0, SAMPLE_STEPS - 1 do
        for sx = 0, SAMPLE_STEPS - 1 do
            local px = math.floor((sx + 0.5) * w / SAMPLE_STEPS)
            local py = math.floor((sy + 0.5) * h / SAMPLE_STEPS)
            local p = bb:getPixel(px, py)
            local c = p and p.getColorRGB32 and p:getColorRGB32() or nil
            if c then
                n = n + 1
                r = r + c.r; g = g + c.g; b = b + c.b
            end
        end
    end
    if n == 0 then return nil end
    return r / n, g / n, b / n
end

local function _contrastClamp(r, g, b)
    local luma = 0.299 * r + 0.587 * g + 0.114 * b
    if luma > MAX_FILL_LUMA and luma > 0 then
        local f = MAX_FILL_LUMA / luma
        r, g, b = r * f, g * f, b * f
    end
    return math.floor(r + 0.5), math.floor(g + 0.5), math.floor(b + 0.5)
end

-- A coverless book still gets a stable, slightly varied cloth-binding tone
-- (hash of its label) rather than one uniform slab of grey.
local function _fallbackLook(label)
    local h = 5381
    for i = 1, #label do h = (h * 33 + label:byte(i)) % 16777213 end
    local base = 58 + (h % 40)
    local r = base + (h % 23)
    local g = base + (math.floor(h / 23) % 23)
    local b = base + (math.floor(h / 529) % 23)
    return { r = r, g = g, b = b, aspect = nil, sampled = false }
end

local function _aspectFromSizetag(tag)
    if type(tag) ~= "string" then return nil end
    local w, h = tag:match("^(%d+)x(%d+)$")
    w, h = tonumber(w), tonumber(h)
    if w and h and w > 0 then return h / w end
    return nil
end

-- shownLook(book) -> bookLook(book) with Image contrast's boost: what a
-- spine paints. bookLook stays the sampled colour (it is what the facts DB
-- keeps); the boost is a view of it, so a change of strength needs nothing
-- re-sampled.
function SpineShelf.shownLook(book)
    return require("lib/bookshelf_image_contrast").spineLook(SpineShelf.bookLook(book), MAX_FILL_LUMA)
end

-- seriesLook(key, i) -> the look the i-th book of a series takes when it has
-- no picture of its own (a server's books, which share their title's one
-- cover or have none yet): one hue for the series, from its name (key), and
-- a step lighter or darker for each book, never the same as the one beside
-- it, so a box of them reads as a run of volumes rather than one slab, on a
-- greyscale panel too (16 levels of luma a step: one PW5 grey band).
-- Held dark enough for the light lettering, and shown as shownLook's are.
local _series_looks, _series_looks_n = {}, 0
function SpineShelf.seriesLook(key, i)
    key = tostring(key or "?")
    i = math.max(1, math.floor(tonumber(i) or 1))
    local ck = key .. "\0" .. i
    local raw = _series_looks[ck]
    if not raw then
        local h = 5381
        for c = 1, #key do h = (h * 33 + key:byte(c)) % 16777213 end
        -- Stirred (a few rounds of a Lehmer generator, exact in doubles):
        -- names differing in their last letter hash to neighbours.
        h = h % 2147483646 + 1
        for _r = 1, 3 do h = (h * 48271) % 2147483647 end
        h = math.floor(h / 128)
        local hue = (h % 360) / 60
        local sat = 0.30 + (math.floor(h / 360) % 16) / 100 + (((i - 1) * 2) % 3 - 1) * 0.04
        local luma = 66 + (math.floor(h / 5760) % 13) + (((i - 1) * 3) % 5 - 2) * 16
        local x = sat * (1 - math.abs(hue % 2 - 1))
        local r, g, b
        if hue < 1 then r, g, b = sat, x, 0
        elseif hue < 2 then r, g, b = x, sat, 0
        elseif hue < 3 then r, g, b = 0, sat, x
        elseif hue < 4 then r, g, b = 0, x, sat
        elseif hue < 5 then r, g, b = x, 0, sat
        else r, g, b = sat, 0, x end
        local m = 1 - sat
        r, g, b = r + m, g + m, b + m
        -- The hue at full value, scaled to the step's luma.
        local f = luma / (0.299 * r + 0.587 * g + 0.114 * b)
        raw = { r = math.floor(r * f + 0.5), g = math.floor(g * f + 0.5),
                b = math.floor(b * f + 0.5), aspect = nil, sampled = false }
        if _series_looks_n >= LOOK_CACHE_MAX then _series_looks, _series_looks_n = {}, 0 end
        _series_looks[ck], _series_looks_n = raw, _series_looks_n + 1
    end
    return require("lib/bookshelf_image_contrast").spineLook(raw, MAX_FILL_LUMA)
end

-- lookFromRegion(bb, x, y, w, h, night) -> the look a spine takes from that
-- region of a picture, as shownLook gives a book's: its average colour, held
-- dark enough for the light lettering (MAX_FILL_LUMA), with Image contrast's
-- boost; nil for an empty region. A spine-out series box gives each spine
-- the strip of the first cover it stands behind, so the band behind its
-- title matches the picture. night: the picture is stored inverted (as
-- painted in night mode), so its samples are turned back to day colours.
function SpineShelf.lookFromRegion(bb, x, y, w, h, night)
    if not (bb and w and h and w >= 1 and h >= 1) then return nil end
    local n, r, g, b = 0, 0, 0, 0
    for sy = 0, SAMPLE_STEPS - 1 do
        for sx = 0, SAMPLE_STEPS - 1 do
            local px = x + math.floor((sx + 0.5) * w / SAMPLE_STEPS)
            local py = y + math.floor((sy + 0.5) * h / SAMPLE_STEPS)
            local p = bb:getPixel(px, py)
            local c = p and p.getColorRGB32 and p:getColorRGB32() or nil
            if c then
                n = n + 1
                r = r + c.r; g = g + c.g; b = b + c.b
            end
        end
    end
    if n == 0 then return nil end
    r, g, b = r / n, g / n, b / n
    if night then r, g, b = 255 - r, 255 - g, 255 - b end
    r, g, b = _contrastClamp(r, g, b)
    return require("lib/bookshelf_image_contrast").spineLook(
        { r = r, g = g, b = b, sampled = true }, MAX_FILL_LUMA)
end

-- bookLook(book) -> { r, g, b, aspect|nil, sampled }
-- Day-mode colour values; painters apply the night pre-invert.
-- A stand-in while a source loads (book.skeleton): one plain light grey.
local SKELETON_LOOK = { r = 0xD6, g = 0xD6, b = 0xD6, aspect = nil, sampled = false }

function SpineShelf.bookLook(book)
    if book and book.skeleton then return SKELETON_LOOK end
    local fp = book and book.filepath
    local label = (book and (book.display_title or book.title)) or "?"
    if not fp then return _fallbackLook(label) end
    local hit = _look_cache[fp]
    if hit then return hit end

    -- A look sampled in a previous session skips the cover decode entirely.
    local F = _facts()
    local kept = F and F.get(fp)
    if type(kept) == "table" and kept.r then
        local look = { r = kept.r, g = kept.g, b = kept.b,
                       aspect = kept.a, sampled = true }
        look.aspect = look.aspect or _aspectFromSizetag(book.cover_sizetag)
        if _look_count >= LOOK_CACHE_MAX then
            _look_cache, _look_count = {}, 0
        end
        _look_cache[fp] = look
        _look_count = _look_count + 1
        return look
    end

    -- No cover, and KOReader has looked: the fallback is the answer, so keep
    -- it. Asking BIM again cost a cover-row query per coverless book per
    -- rebuild (69% of a shelf switch on a mostly-coverless rig library).
    -- The fallback below is NOT kept, because it usually means "not
    -- extracted yet"; this one is settled. invalidateBook drops it (a
    -- custom cover).
    if not book.cover_bb and not book.cover_image_path then
        local ok_r, Repo = pcall(require, "lib/bookshelf_book_repository")
        if ok_r and Repo and Repo.coverKnownAbsent and Repo.coverKnownAbsent(fp) then
            local look = _fallbackLook(label)
            look.aspect = _aspectFromSizetag(book.cover_sizetag)
            if _look_count >= LOOK_CACHE_MAX then
                _look_cache, _look_count = {}, 0
            end
            _look_cache[fp] = look
            _look_count = _look_count + 1
            return look
        end
    end

    local look
    -- A cover a background download already sampled (noteCoverLook): no
    -- decode here at all.
    local noted = type(book.cover_image_path) == "string" and not book.cover_bb
                  and SpineShelf._cover_looks[book.cover_image_path]
    if noted then
        local r, g, b = _contrastClamp(noted[1], noted[2], noted[3])
        look = { r = r, g = g, b = b, aspect = noted[4], sampled = true }
    end
    local ok = noted and true or pcall(function()
        local bb, owned, ext_aspect = nil, false, nil
        if book.cover_bb then
            bb = book.cover_bb
        elseif type(book.cover_image_path) == "string" and book.cover_image_path ~= "" then
            -- A cover on disk the shelf shows in place of the book's own (a
            -- source's download, issue 588; a Hardcover or picked cover): the
            -- spine takes its colour from what is shown. Decoded small, and
            -- held by ImageSource's cache, so not ours to free.
            local ok_i, ImageSource = pcall(require, "lib/bookshelf_image_source")
            if ok_i and ImageSource and ImageSource.loadImage then
                bb = ImageSource.loadImage(book.cover_image_path, 40, 60)
                -- Its shape from the file, not the small decode.
                if ImageSource.probeSize then
                    local nw, nh = ImageSource.probeSize(book.cover_image_path)
                    if nw and nh and nw > 0 then ext_aspect = nh / nw end
                end
            end
        end
        if not bb and not book.cover_bb then
            local ok_repo, Repo = pcall(require, "lib/bookshelf_book_repository")
            if ok_repo and Repo and Repo.getCoverBB then
                bb = Repo.getCoverBB(fp)
                owned = bb ~= nil
            end
        end
        if bb then
            SpineShelf._samples = (SpineShelf._samples or 0) + 1
            local r, g, b = _sampleAverage(bb)
            local aspect = ext_aspect
            local w, h = bb:getWidth(), bb:getHeight()
            if not aspect and w and h and w > 0 then aspect = h / w end
            if owned and bb.free then bb:free() end
            if r then
                r, g, b = _contrastClamp(r, g, b)
                look = { r = r, g = g, b = b, aspect = aspect, sampled = true }
            elseif aspect then
                look = _fallbackLook(label)
                look.aspect = aspect
            end
        end
    end)
    if not ok or not look then
        look = _fallbackLook(label)
    end
    look.aspect = look.aspect or _aspectFromSizetag(book.cover_sizetag)

    -- Only a real sample is worth keeping. A fallback usually means the
    -- cover just isn't EXTRACTED yet (first run, BIM still working) --
    -- caching it would pin the placeholder tone past the repaint that
    -- follows extraction.
    if look.sampled then
        if _look_count >= LOOK_CACHE_MAX then
            _look_cache, _look_count = {}, 0
        end
        _look_cache[fp] = look
        _look_count = _look_count + 1
        local F = _facts()
        if F then
            F.put(fp, { r = look.r, g = look.g, b = look.b, a = look.aspect })
        end
    end
    return look
end

-- sampleCoverFile(path) -> r, g, b, aspect | nil: a cover file's average
-- colour (before the contrast clamp) and shape, as bookLook samples a
-- cover_image_path. For a background process that has just downloaded the
-- cover (the MangaDex cover worker), so the shelf need not decode it again
-- only to colour a spine: on a PW5 a new list page of 70 titles cost the
-- rebuild about four seconds of decodes.
function SpineShelf.sampleCoverFile(path)
    local RenderImage = require("ui/renderimage")
    local bb = RenderImage:renderImageFile(path, false, 40, 60)
    if not bb then return nil end
    local r, g, b = _sampleAverage(bb)
    local aspect
    local ok_i, ImageSource = pcall(require, "lib/bookshelf_image_source")
    if ok_i and ImageSource and ImageSource.probeSize then
        local nw, nh = ImageSource.probeSize(path)
        if nw and nh and nw > 0 then aspect = nh / nw end
    end
    if not aspect then aspect = bb:getHeight() / math.max(1, bb:getWidth()) end
    bb:free()
    if not r then return nil end
    return r, g, b, aspect
end

-- noteCoverLook(path, r, g, b, aspect): a sample made elsewhere
-- (sampleCoverFile in a worker), used by bookLook for any book showing that
-- cover file. Held for the session; bookLook keeps it in the facts store
-- under the book once a shelf shows it.
SpineShelf._cover_looks = {}
function SpineShelf.noteCoverLook(path, r, g, b, aspect)
    if type(path) ~= "string" or not (tonumber(r) and tonumber(g) and tonumber(b)) then return end
    SpineShelf._cover_looks[path] = { tonumber(r), tonumber(g), tonumber(b), tonumber(aspect) }
end

-- knownLook(book) -> { aspect = h/w or nil }: the shape bookLook would give,
-- from what is already known (this session's looks, the facts store, BIM's
-- cover size tag) and never a decode. For the warm-up's sizing (faceOutSlot),
-- which runs for books ahead that may never have been sampled.
function SpineShelf.knownLook(book)
    local fp = book and book.filepath
    if not fp then return nil end
    local hit = _look_cache[fp]
    if hit then return hit end
    local F = _facts()
    local kept = F and F.get(fp)
    local a = type(kept) == "table" and kept.r and kept.a or nil
    return { aspect = a or _aspectFromSizetag(book.cover_sizetag) }
end

-- The whole-chip plan entries, kept between calls (see plan, where the cache
-- is described). Declared here, above its first user: invalidateBook below is
-- compiled before plan, and a local declared later is invisible to it -- its
-- "_plan_cache = nil" cleared a GLOBAL of that name and left the real cache
-- standing, so a book's changed status could keep its old spine until the next
-- shelf rebuild.
local _plan_cache = nil
-- A face-out book's full metadata build, per path (see the plan's
-- enrichment), so fresh light records after an expired fetch cache don't
-- rebuild it for every face-out book. Dropped by invalidateBook.
local _meta_memo = {}

-- invalidateBook(fp, cover) — one entry point for 'this book changed':
-- drops the cached status, the hydration answers and every cached render,
-- so the next plan and paint rebuild them fresh. The look (the colours and
-- shape sampled off the cover) goes only when cover is true: this runs on
-- every status or rating change, and those leave the cover as it was.
function SpineShelf.invalidateBook(fp, cover)
    _plan_cache = nil
    if not fp then return end
    _meta_memo[fp] = nil
    if cover then SpineShelf.dropLook(fp) else SpineShelf.dropStatus(fp) end
    _hydrate_cache[fp] = nil
    _progress_validated[fp] = nil
    SpineShelf.invalidateRender(fp)
end

-- dropStatus(fp): the read status cached beside the look, for a change that
-- left the cover alone.
function SpineShelf.dropStatus(fp)
    if not fp then return end
    local F = _facts()
    if F then F.put(fp, { s = false, sk = false, m = false }) end
end

function SpineShelf.dropLook(fp)
    if fp and _look_cache[fp] then
        _look_cache[fp] = nil
        _look_count = math.max(0, _look_count - 1)
    end
    -- The look and the read status cached beside it, not the whole facts
    -- row: since the facts store took the row over it also holds the book's
    -- publication date, page count, highlight count and read progress, and
    -- deleting it wiped those on every status or rating change, history
    -- removal or cover change. The others check themselves against the
    -- sidecar's mtime.
    if fp then
        local F = _facts()
        if F then
            F.put(fp, { r = false, g = false, b = false, a = false,
                        s = false, sk = false, m = false })
        end
    end
end

-- forgetLooks() -> number of saved looks cleared
-- Every spine samples its cover again: the saved colours, the session's copy
-- of them, every cached render and the plan all go. Run by Clear cover cache
-- (issue 537: spines saved grey beside colour covers, with no way to redo
-- them short of changing each book's status).
function SpineShelf.forgetLooks()
    _look_cache, _look_count = {}, 0
    local F = _facts()
    local n = F and F.clearLooks and F.clearLooks() or 0
    for i = #_render_order, 1, -1 do
        _renderCacheDrop(_render_order[i])
        _render_order[i] = nil
    end
    _plan_cache = nil
    _meta_memo = {}
    return n
end

-- ── Favourites ──────────────────────────────────────────────────────────────

local function _isFavourite(fp)
    if not fp then return false end
    local ok, rc = pcall(require, "readcollection")
    return ok and rc and rc.coll and rc.coll.favorites
           and rc.coll.favorites[fp] ~= nil or false
end

-- _inCollection(name, fp) -> the book is in the named KOReader collection.
local function _inCollection(name, fp)
    if not fp then return false end
    local ok, rc = pcall(require, "readcollection")
    if not (ok and rc and rc.coll) then return false end
    local c = rc.coll[name]
    return c ~= nil and c[fp] ~= nil
end

-- ── Paint helpers ───────────────────────────────────────────────────────────

local function _textColor(night)
    -- Painted pre-inverted in night mode so it always DISPLAYS white.
    return night and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
end

-- The spine's relief: a rounded hardback spine lit from the upper left. Each
-- column's normal turns from facing left to facing right across the spine
-- (its angle th = asin(2t - 1)), and takes the light as cos(th + LIGHT):
-- brightest a little in from the left edge, falling into shade toward the
-- right one. GRAD_D is the shade at the right edge; the highlight comes to
-- about 0.4 of it. The centre column is the base colour, so the contrast
-- clamp still holds where the text sits. A paperback takes its skin's share
-- of this (_tintColor: binding_skin.shade), so it stands nearly flat; a look
-- with flat_ramp (a lying book, which has its own relief) takes none.
-- The rotated title band's prefill must carry the same ramp. See
-- SpineShelf.titleRotation: the flip is computed from the rotation where both
-- are used, so the two cannot disagree.
local GRAD_D = 0.30
local GRAD_LIGHT = math.pi / 4
local _ramps = {}   -- [w] = { [col] = f }: one profile per spine width

local function _rampF(col, w, look)
    if look and look.flat_ramp then return 1 end
    if not (w and w > 1) then return 1 end
    local prof = _ramps[w]
    if not prof then
        prof = {}
        local c = math.cos(GRAD_LIGHT)
        for i = 0, w - 1 do
            local th = math.asin(2 * i / (w - 1) - 1)
            local lit = math.max(0, math.cos(th + GRAD_LIGHT))
            prof[i] = 1 + GRAD_D * (lit - c) / c
        end
        _ramps[w] = prof
    end
    if col < 0 then col = 0 elseif col > w - 1 then col = w - 1 end
    return prof[math.floor(col)] or 1
end
SpineShelf._rampF = _rampF

-- The plank's base colour: the user's "Shelf plank" pick from the Colors
-- menu, light oak when unset -- a shelf should look like wood (user ruling;
-- on a grey panel this oak lands at about the same mid grey the old default
-- painted, so nothing changes there). Returned as plain rgb so the shading
-- tints can be computed from it. Used by the plank AND by the slots' foot
-- chamfers, which reveal the plank surface behind the book.
local function _plankRGB()
    local r, g, b = 0xB0, 0x80, 0x50
    pcall(function()
        local c = CoverProgress.resolvedColors().plank
        local rgb = c and c.getColorRGB32 and c:getColorRGB32()
        if rgb then r, g, b = rgb.r, rgb.g, rgb.b end
    end)
    return r, g, b
end

-- How many bands the plank's top surface is drawn in. The board fills each
-- band with the colour of its own TOP row, so it is not a smooth gradient --
-- it is five steps, which is what e-ink can actually show. Declared HERE,
-- above plankBandT, because Lua closes over the upvalue that exists at the
-- time the function body is compiled: put it below and plankBandT reads nil.
local PLANK_BANDS = 5

-- plankBandT(y_rel, surf_h) -> the lit fraction of the plank's top surface
-- at y_rel px below its far edge. ONE quantisation, shared by ShelfPlank and
-- by the slots' lift shadows, so the patch under a lifted book matches the
-- plank around it exactly.
function SpineShelf.plankBandT(y_rel, surf_h)
    local bands = PLANK_BANDS
    local i = math.floor(y_rel * bands / math.max(1, surf_h))
    if i < 0 then i = 0 elseif i > bands - 1 then i = bands - 1 end
    return i / (bands - 1)
end

-- Plank colours are computed in DISPLAY space and pre-inverted for night
-- (constantInNight): painted literally, the frame invert flipped every
-- relationship - the lift shadow displayed LIGHTER than the surface and the
-- front face glowed. The resolved night plank colour (darker by default)
-- now displays exactly as designed.
local function _plankFinish(r, g, b)
    if _nightMode() then r, g, b = 255 - r, 255 - g, 255 - b end
    return Blitbuffer.ColorRGB32(
        math.floor(r + 0.5), math.floor(g + 0.5), math.floor(b + 0.5), 0xFF)
end

local function _plankShade(f)
    local r, g, b = _plankRGB()
    return _plankFinish(r * f, g * f, b * f)
end

-- The surface palette the user picked out of dark mode and asked to keep:
-- DARK bands, darkest at the BACK and lightening toward the front edge
-- (base x0.38 far, x0.62 near), then the bright edge line and the mid-light
-- front face -- lit from the front, receding into shade. mul darkens a band
-- further for the lift shadows.
local function _plankBandColor(y_rel, surf_h, mul)
    local t = SpineShelf.plankBandT(y_rel, surf_h)
    -- x0.50 back to x0.95 front: the narrower span read flat on e-ink's 16
    -- greys (user report), so the front stretches nearly to the base tone
    -- while the back stays where it was; the bright edge line and the
    -- lit front face still top it.
    local f = (0.50 + 0.45 * t) * (mul or 1)
    return _plankShade(f)
end

-- _plankRowAt(y_rel, surf_h, mul) -> the colour the PLANK PAINTED at that row.
--
-- NOT the same as _plankBandColor(y_rel, ...). That answers "what tone belongs
-- at this depth"; the board asks it once per band, for the band's top row, and
-- fills the whole band with the answer. Ask it for a row in the middle of a
-- band and the quantisation can land a step away, so anything reproducing the
-- board -- a corner nick, a lifted book's patch, a contact shadow -- comes out
-- a shade off the pixels beside it. Everything that has to MATCH the board
-- goes through here; only the board's own loop may call _plankBandColor.
local function _plankRowAt(y_rel, surf_h, mul)
    if not surf_h or surf_h <= 0 then return _plankBandColor(0, 1, mul) end
    local i = math.floor(y_rel * PLANK_BANDS / surf_h)
    if i < 0 then i = 0 elseif i > PLANK_BANDS - 1 then i = PLANK_BANDS - 1 end
    return _plankBandColor(math.floor(surf_h * i / PLANK_BANDS), surf_h, mul)
end

local function _plankLit(t, mul)
    local r, g, b = _plankRGB()
    r = r + (255 - r) * t
    g = g + (255 - g) * t
    b = b + (255 - b) * t
    if mul then r, g, b = r * mul, g * mul, b * mul end
    return _plankFinish(r, g, b)
end

-- Boards and the spine's outer border share ONE colour: the darkest shade
-- of the sampled cover colour (user ruling -- the black border clashed with
-- the look-coloured boards). paintBorder flattens colour to luminance, so
-- borders paint as four colour-safe rects.
local BOARD_SHADE = 0.45

local function _boardColor(look, night)
    local r = look.r * BOARD_SHADE
    local g = look.g * BOARD_SHADE
    local b = look.b * BOARD_SHADE
    if night then r, g, b = 255 - r, 255 - g, 255 - b end
    return Blitbuffer.ColorRGB32(
        math.floor(r + 0.5), math.floor(g + 0.5), math.floor(b + 0.5), 0xFF)
end

local function _paintBorderRGB32(bb, x, y, w, h, bw, c)
    bb:paintRectRGB32(x, y, w, bw, c)
    bb:paintRectRGB32(x, y + h - bw, w, bw, c)
    if h > 2 * bw then
        bb:paintRectRGB32(x, y + bw, bw, h - 2 * bw, c)
        bb:paintRectRGB32(x + w - bw, y + bw, bw, h - 2 * bw, c)
    end
end

-- Painting a ramp that changes along one axis only: paint one line of it,
-- then copy that line across the rest of the rect in doubling blocks (1, 2,
-- 4 ... lines), a handful of C blits instead of a fill per line. Byte for
-- byte the same as a fill per line. Only on a real blitbuffer with the whole
-- rect on it: a ClipBB stand-in (lib/bookshelf_clip_bb, a table) may clip
-- the first line away, and a line off the buffer is not there to copy.
local function _doublable(bb, x, y, w, h)
    return type(bb) == "cdata" and w >= 1 and h >= 1 and x >= 0 and y >= 0
        and x + w <= bb:getWidth() and y + h <= bb:getHeight()
end
-- Row y copied down through (x, y, w, h).
local function _fillDown(bb, x, y, w, h)
    local done = 1
    while done < h do
        local n = math.min(done, h - done)
        bb:blitFrom(bb, x, y + done, x, y, w, n)
        done = done + n
    end
end
-- Column x copied right through (x, y, w, h).
local function _fillRight(bb, x, y, w, h)
    local done = 1
    while done < w do
        local n = math.min(done, w - done)
        bb:blitFrom(bb, x + done, y, x, y, n, h)
        done = done + n
    end
end

local function _tintColor(look, f, night)
    if look.binding_skin then
        local shade = look.binding_skin.shade
        f = 1 - shade + shade * f
    end
    local r = math.floor(math.min(255, look.r * f) + 0.5)
    local g = math.floor(math.min(255, look.g * f) + 0.5)
    local b = math.floor(math.min(255, look.b * f) + 0.5)
    if night then r, g, b = 255 - r, 255 - g, 255 - b end
    return Blitbuffer.ColorRGB32(r, g, b, 0xFF)
end

-- placeholderTint(book) -> the colour a made cover wears round its panel
-- (SpineWidget.fallbackText's tint): the book's spine colour, painted
-- pre-inverted in night mode as the spine is.
function SpineShelf.placeholderTint(book)
    return _tintColor(SpineShelf.shownLook(book), 1, _nightMode())
end

-- ── Face out: which covers stand front-on ──────────────────────────────────
--
-- This was ONE exclusive choice, stored as a string (or nil/true/false). It is
-- now a SET -- favourites AND currently-reading AND the newest few -- because
-- those are reasons a book is interesting, and a book can be interesting for
-- more than one of them at once.
--
-- The old values all still mean what they meant. A stored string is not a
-- legacy shape to migrate away from: it is a set with one member, and
-- normalising rather than rewriting means a reader who never touches the new
-- menu never has their shelf change.
--
--   nil / true   -> favourites          (the long-standing default)
--   false        -> none
--   "first"      -> first in series
--   { ... }      -> the set itself
-- "first_unread" is the next one to read in a run rather than the run's head:
-- once a series is part-read its first book is the least interesting cover on
-- the shelf, and the one the reader wants shown is the one they have not got
-- to yet ("show cover only the first unread book in the series. Basically the
-- next unread in the series").
-- "standalone" and "collection" came from issue 470: every unread book that
-- is in no series, and every book in one collection the reader picks (a To
-- read list, say). The collection is the one reason that carries a value
-- other than true, its name, the way "recent" carries its count.
-- "finished" and "on_hold" (5.4.4) complete the reading states: every book
-- marked finished, so a shelf can show off what has been read, and every book
-- put on hold.
SpineShelf.FACE_REASONS = { "favorites", "first", "first_unread", "reading",
                            "finished", "on_hold", "unread", "standalone",
                            "recent", "collection", "random" }
-- Random (issue 626): about one book in this many faces out.
SpineShelf.FACE_RANDOM_DEFAULT = 8
SpineShelf.FACE_RECENT_DEFAULT = 5

-- faceOutFor(tab) -> a shelf's face-out choice AS STORED (faceOutSpec reads
-- it): its own, else the library's, else favourites. A table, a string or a
-- boolean; `false` IS a choice (none), so "is it set?" is not truthiness.
-- The main shelf and a Shelf module showing the same shelf both ask here.
function SpineShelf.faceOutFor(tab)
    local function choice()
        local modes = { none = true, all = true }
        for _i, r in ipairs(SpineShelf.FACE_REASONS or {}) do modes[r] = true end
        local function isSet(v)
            local t = type(v)
            if t == "table" or t == "boolean" then return true end
            return t == "string" and modes[v] == true
        end
        if tab and isSet(tab.spine_face_out) then return tab.spine_face_out end
        local ok, Store = pcall(require, "lib/bookshelf_settings_store")
        local g = ok and Store and Store.read("spine_face_out")
        if isSet(g) then return g end
        return "favorites"
    end
    local v = choice()
    local poses = SpineShelf.posesOf and SpineShelf.posesOf(tab)
    -- Choose for each book (6.7.0): every book out but the ones turned, so
    -- All books with those books' looks (posesOf reads its sets).
    if type(v) == "table" and v.chosen and not v.all then
        if not poses then return "all" end
        return { _base = "all", poses = poses }
    end
    if not poses then return v end
    if type(v) == "table" then
        local c = {}
        for k, x in pairs(v) do c[k] = x end
        c.poses = poses
        return c
    end
    return { _base = v, poses = poses }
end

-- leanFor(tab) -> true when a shelf's standing books lean now and then
-- (Untidy shelf: Spines or Both). Stored per shelf as tab.spine_untidy =
-- "lean", "stacks" or "both"; unset, or "stacks" only, every book stands
-- upright. The main shelf and a Shelf module showing it both ask here.
-- Under a right-to-left UI too: the plan is in shelf order either way, and
-- rowWidget turns each lean to the side its support is drawn on.
function SpineShelf.leanFor(tab)
    if type(tab) ~= "table" then return false end
    local u = tab.spine_untidy
    return u == "lean" or u == "both"
end

-- twistFor(tab) -> true when a shelf's loose stacks rest untidy, each flat
-- book a little turned and slid (Untidy shelf: Stacks or Both). Stored per
-- shelf as tab.spine_untidy = "stacks" or "both" (leanFor); unset, or "lean"
-- only, every stack lies square. Paint only: no book
-- moves along the row, so the plan never asks (rowWidget's twist_stacks).
-- The main shelf and a Shelf module showing it both ask here.
function SpineShelf.twistFor(tab)
    if type(tab) ~= "table" then return false end
    local u = tab.spine_untidy
    return u == "stacks" or u == "both"
end

-- posesOf(tab): the shelf's hand-set looks (lib/bookshelf_shelf_poses).
function SpineShelf.posesOf(tab)
    return require("lib/bookshelf_shelf_poses").posesOf(tab)
end


-- withPoses(spec, poses) -> spec with the hand-set looks (posesOf) over it:
-- flat books for the planner's stacks, and, on a Choose for each book shelf,
-- its spine-out set. New tables: the stored ones are not this spec's to
-- change.
function SpineShelf.withPoses(spec, poses)
    spec.poses = poses
    local flat = {}
    for fp, on in pairs(spec.flat or {}) do flat[fp] = on end
    local spine
    if spec.chosen then
        spine = {}
        for fp, on in pairs(spec.spine or {}) do spine[fp] = on end
    end
    for fp, p in pairs(poses) do
        if p == "flat" then flat[fp] = true
        elseif p == "spine" and spine then spine[fp] = true end
    end
    spec.flat = flat
    if spine then spec.spine = spine end
    return spec
end

-- faceOutSpec(v) -> { favorites=, first=, reading=, all=, recent=N|nil }
-- or { chosen = true, spine = { [fp] = true }, flat = { [fp] = true } }
-- (Choose for each book); with poses = { [fp] = "out"|"spine"|"flat" } and
-- flat when the shelf has hand-set looks.
function SpineShelf.faceOutSpec(v)
    -- A shelf's choice carrying its hand-set looks (faceOutFor): the
    -- choice's own spec, with the looks over it (withPoses).
    if type(v) == "table" and (v._base ~= nil or type(v.poses) == "table") then
        local base = v._base
        if base == nil then
            base = {}
            for k, x in pairs(v) do if k ~= "poses" then base[k] = x end end
        end
        return SpineShelf.withPoses(SpineShelf.faceOutSpec(base), v.poses)
    end
    if v == false then return {} end
    if v == nil or v == true then return { favorites = true } end
    if type(v) == "string" then
        if v == "none" then return {} end
        if v == "all"  then return { all = true } end
        -- Random carries a rate: on its own as a name, the default one.
        if v == "random" then return { random = SpineShelf.FACE_RANDOM_DEFAULT, random_seed = 0 } end
        return { [v] = true }
    end
    if type(v) ~= "table" then return { favorites = true } end
    local out = {}
    if v.all then return { all = true } end
    -- Choose for each book (a hand-ordered shelf): every book faces out but
    -- the ones the reader turned spine out, kept by path beside the choice.
    -- It stands alone: a reason overruling the reader's own toggle would
    -- read as the toggle not working. A book is out, spine out or lying
    -- flat; flat is always a table so callers can index it.
    if v.chosen then
        return { chosen = true,
                 spine = type(v.spine) == "table" and v.spine or {},
                 flat  = type(v.flat) == "table" and v.flat or {} }
    end
    for _i, k in ipairs(SpineShelf.FACE_REASONS) do
        if k == "recent" then
            local n = tonumber(v.recent)
            if n and n > 0 then out.recent = math.floor(n) end
        elseif k == "collection" then
            if type(v.collection) == "string" and v.collection ~= "" then
                out.collection = v.collection
            end
        elseif k == "random" then
            local n = tonumber(v.random)
            if n and n >= 1 then
                out.random = math.floor(n)
                out.random_seed = math.floor(tonumber(v.random_seed) or 0)
            end
        elseif v[k] then
            out[k] = true
        end
    end
    return out
end

-- faceOutEmpty(spec) -> true when nothing would face out.
function SpineShelf.faceOutEmpty(spec)
    if spec.all or spec.chosen then return false end
    for _fp, p in pairs(spec.poses or {}) do
        if p == "out" then return false end
    end
    for _i, k in ipairs(SpineShelf.FACE_REASONS) do
        if spec[k] then return false end
    end
    return true
end

-- recentSetForItems(items, n) -> the same set, from a chip's WHOLE item list.
--
-- recentSet answers about the entries it is HANDED, and plan() is handed one
-- screen in the render pass -- so computing it in there put N face-outs on
-- every screen instead of N across the shelf, which is not what "Recently
-- added 5" says. The caller works it out once from the full list and passes
-- it to plan() as data; see the face_recent_set option.
--
-- Flattened first, because a group item carries its books rather than being
-- one: on a spine shelf the members stand individually, so the newest N has
-- to be chosen from the books, not from the groups they arrive in.
function SpineShelf.recentSetForItems(items, n)
    if not n or n <= 0 then return nil end
    return SpineShelf.recentSet(SpineShelf._flattenItems(items or {}), n)
end

-- isFirstInSeries(src) -> true when the book is book ONE of a named series.
--
-- The "first in series" reason is answered by the shelf's own run heads
-- wherever the shelf HAS runs: a series group's first member, a folder
-- section's first book. A plain shelf has none -- every book is its own item
-- and its own run -- so nothing faced out at all, which is what issue 425
-- reported from a Home shelf with the reason switched on. There the only
-- thing that can answer is the book's own place in its series.
--
-- Both halves are required. The number alone would face out every book that
-- happens to carry an index of 1 with no series to be first of, which an
-- embedded "#1" with no name gives you (see the issue 127 guard in the
-- repository). series_num is a STRING on these records and can be "1", "1.0"
-- or "01", so it is compared as a number.
-- shownTitle(title, series) -> the title a spine shows. A title that starts
-- with the book's own series name and ", " ("The Eminence in Shadow, Volume
-- 1", a downloaded manga volume) shows only the rest: the run or box it
-- stands in already names the series. The top panel, book details and
-- KOReader keep the whole title.
-- Only where the series is already named around the spine
-- (seriesNamedAround): elsewhere three manga would all read "Volume 1".
function SpineShelf.shownTitle(title, series)
    -- The shape is MangaDex's joinTitle/splitTitle (a pure module, no
    -- network): one owner for writing it and taking it apart.
    return require("lib/bookshelf_mangadex_api").splitTitle(title, series) or title
end

-- seriesNamedAround(opts, f, series) is true when the spine for flat entry
-- f stands where its series is already named: a series drill-down, a
-- single-series shelf or a box set opened (opts.in_series), or a run of the
-- group of that very series on a shelf grouped by series. A Home or Recently
-- added shelf, an author or genre run, a folder section: false, and the
-- spine keeps its whole title. (A series box's own member spines are always
-- inside their box: lib/bookshelf_series_box_widget.)
function SpineShelf.seriesNamedAround(opts, f, series)
    if type(series) ~= "string" or series == "" then return false end
    if opts and opts.in_series then return true end
    local it = f and f.item
    if not it or it == f.book or not it.books then return false end
    if it.kind ~= nil and it.kind ~= "series" and not it.source_series then return false end
    return (it.series_name or it.series) == series
end

function SpineShelf.isFirstInSeries(src)
    if not src then return false end
    local name = src.series_name
    if type(name) ~= "string" or name == "" then return false end
    return tonumber(src.series_num) == 1
end

-- markSeriesHeads(f, src, st) -- answers both series reasons for one book.
--
-- Sets f.series_first ("First in series") and f.series_next ("First unread in
-- series") on the flattened entry, true or nil. Called in shelf order, so
-- "first" means first to come up; st carries what earlier books claimed.
--
-- Three shelves, three answers:
--
--  * A book on its own (a plain shelf, where every book is its own run): its
--    own series answers. First is book ONE of it (isFirstInSeries); next is
--    the first unread of that series to come up (issue 425).
--  * A book in a run whose members carry a series: again its SERIES answers,
--    within that run. An author shelf is one run per author, and each of the
--    author's series gets its own first and next (issue 444: it used to be
--    one of each per author, whatever series they were in). A series shelf is
--    unchanged by this, since there each run IS a series. Books in such a run
--    with no series of their own are not a series, and stay spines.
--  * A run with no series names at all (a folder section of loose files):
--    the run stands for the series, as before. Its head is first; its first
--    unread is next.
--
-- Every mark is written, true or nil, so an entry planned again after a book
-- is finished does not keep the mark it earned last time.
--
-- st = { run_has_series = {}, run_next = {}, series_first = {}, series_next = {} }
function SpineShelf.markSeriesHeads(f, src, st)
    local sname = src and src.series_name
    if type(sname) ~= "string" or sname == "" then sname = nil end
    local unread = SpineShelf.isUnread(src)
    local first, nxt = false, false
    if f.in_group and not st.run_has_series[f.run_idx] then
        first = f.first_of_group == true
        if unread and not st.run_next[f.run_idx] then
            st.run_next[f.run_idx] = true
            nxt = true
        end
    elseif sname then
        -- Keyed by run as well inside one, so a series two authors share is
        -- answered under each of them.
        local key = f.in_group and (tostring(f.run_idx) .. "\0" .. sname) or sname
        if f.in_group then
            if not st.series_first[key] then
                st.series_first[key] = true
                first = true
            end
        else
            first = SpineShelf.isFirstInSeries(src)
        end
        if unread and not st.series_next[key] then
            st.series_next[key] = true
            nxt = true
        end
    end
    f.series_first = first or nil
    f.series_next  = nxt or nil
end

-- statusUnread(src) -> true when a book has never been started, resolving its
-- status the way plan() does when nothing has yet: the record, then the
-- progress store, then the sidecar. For books OFF the screen being planned.
function SpineShelf.statusUnread(src)
    if type(src) ~= "table" or not src.filepath then return false end
    local st = SpineShelf.resolvedStatus(src)
    return st == nil or st == "new" or st == "unread"
end

-- resolvedStatus(src) -> the book's reading status (nil: never opened), as
-- plan() comes to it: the record once the plan has checked it, else the
-- record, the progress store, then the sidecar. Reads only; for books off the
-- screen being planned (statusUnread, faceOutPaths).
function SpineShelf.resolvedStatus(src)
    if src._spine_status_checked then return src.status end
    local st = src.status
    if st == nil and src.filepath then
        local _p, ps, known = SpineShelf.cachedProgress(src.filepath)
        st = ps
        if st == nil and not known then
            local ok_repo, Repo = pcall(require, "lib/bookshelf_book_repository")
            if ok_repo and Repo and Repo.readProgress then
                pcall(function() st = select(2, Repo.readProgress(src.filepath)) end)
            end
        end
    end
    return st
end

-- liesFlat(face_spec, src) -> true when the reader laid this book flat.
function SpineShelf.liesFlat(face_spec, src)
    return face_spec ~= nil and src ~= nil
        and type(face_spec.flat) == "table" and face_spec.flat[SpineShelf.poseKey(src)] == true
end

-- poseKey(src) -> what a book's hand-set look (lib/bookshelf_shelf_looks) is kept under:
-- the key its source gives it when its path changes under it (pose_key: a
-- MangaDex chapter's mangadex:// path stays its key once it is a file on the
-- device), else its path.
function SpineShelf.poseKey(src)
    return src and (src.pose_key or src.filepath) or nil
end

-- randomPick(fp, one_in, seed) -> true for about one book in one_in, the
-- same books every time for the same seed (issue 626): a hash of the book's
-- path, not a dice roll, so a face-out stays where it is from page to page
-- and across restarts, and only Shuffle (a new seed) picks again. Kept below
-- 2^53 at every step, so LuaJIT's doubles and Lua 5.3's integers agree.
function SpineShelf.randomPick(fp, one_in, seed)
    one_in = tonumber(one_in)
    if type(fp) ~= "string" or not one_in or one_in < 1 then return false end
    if one_in == 1 then return true end
    local M = 2147483647
    local h = (tonumber(seed) or 0) % M + 1
    for i = 1, #fp do h = (h * 131 + fp:byte(i)) % M end
    -- A few rounds of Park-Miller so paths that differ only at the end
    -- spread across the buckets.
    for _i = 1, 3 do h = (h * 48271) % M end
    return h % one_in == 0
end

-- facesOut(face_spec, f, src, fav, face_recent) -> true when the book stands
-- cover-forward. THE decision: plan() asks it for each book it lays out, and
-- faceOutPaths for the books ahead whose covers are warmed before their turn,
-- so the two cannot disagree. f: the flattened entry, its series marks set
-- (markSeriesHeads); src: the record, its status resolved; fav: a favourite;
-- face_recent: the shelf's newest N ({ [filepath] = true } or nil). ANY
-- reason is enough; they are not ranked.
function SpineShelf.facesOut(face_spec, f, src, fav, face_recent)
    if not src.filepath then return false end
    -- Set by hand from Arrange (posesOf): over every reason, All included.
    local key = SpineShelf.poseKey(src)
    local pose = face_spec.poses and face_spec.poses[key]
    if pose == "out" then return true end
    if pose == "spine" or pose == "flat" then return false end
    if face_spec.flat and face_spec.flat[key] then return false end
    if face_spec.all then return true end
    if face_spec.chosen then
        return not ((face_spec.spine and face_spec.spine[key])
            or (face_spec.flat and face_spec.flat[key]))
    end
    return (face_spec.favorites and fav)
        -- Series, run or book alone: see markSeriesHeads.
        or (face_spec.first and f.series_first == true)
        or (face_spec.first_unread and f.series_next == true)
        or (face_spec.reading and src.status == "reading")
        -- The repository files KOReader's "complete" as
        -- "finished" and "abandoned" as "on_hold"
        -- (Repo.readProgress); both spellings are taken.
        or (face_spec.finished and (src.status == "finished" or src.status == "complete"))
        or (face_spec.on_hold and (src.status == "on_hold" or src.status == "abandoned"))
        or (face_spec.unread and SpineShelf.isUnread(src))
        or (face_spec.standalone and SpineShelf.isUnreadStandalone(src))
        or (face_spec.collection and _inCollection(face_spec.collection, src.filepath))
        or (face_recent ~= nil and face_recent[src.filepath] == true)
        or (face_spec.random ~= nil and SpineShelf.randomPick(src.filepath, face_spec.random, face_spec.random_seed))
        or false
end

-- seriesClaimedBefore(all_items, first_idx, window_items) -> { [series] = true }
--
-- For issue 458: the series whose "first unread" has already come up BEFORE
-- the screen being planned, for books standing on their own (a group's
-- members are all planned together, whole, so a group needs none of this).
-- Only series that appear in the window are looked for, and only the books
-- before it carrying one of those names have their status resolved, so a
-- screen deep into a big shelf pays for a handful of books, not the shelf.
function SpineShelf.seriesClaimedBefore(all_items, first_idx, window_items)
    if type(all_items) ~= "table" or not first_idx or first_idx <= 1 then return nil end
    local function name(it)
        if type(it) ~= "table" or it.books or not it.filepath then return nil end
        local n = it.series_name
        return (type(n) == "string" and n ~= "") and n or nil
    end
    local wanted, any = {}, false
    for _i, it in ipairs(window_items or {}) do
        local n = name(it)
        if n then wanted[n] = true; any = true end
    end
    if not any then return nil end
    local claimed = {}
    for i = 1, math.min(first_idx - 1, #all_items) do
        local it = all_items[i]
        local n = name(it)
        if n and wanted[n] and not claimed[n] and SpineShelf.statusUnread(it) then
            claimed[n] = true
        end
    end
    return next(claimed) and claimed or nil
end

-- recentSet(flat, n) -> { [filepath] = true } for the n most recently ADDED.
--
-- Over the shelf's whole item list, not the visible page: a new book should
-- face out wherever it lands, not only when it happens to fall on page one.
--
-- Ties and missing dates sort last rather than being dropped -- a library that
-- has never recorded date_added would otherwise face out nothing at all, with
-- no way for the reader to tell why.
function SpineShelf.recentSet(flat, n)
    if not n or n <= 0 then return nil end
    local pool = {}
    for _i, f in ipairs(flat or {}) do
        local src = f.book or f.item
        local fp  = src and src.filepath
        if fp then
            pool[#pool + 1] = { fp = fp, at = tonumber(src.date_added) or 0 }
        end
    end
    if #pool == 0 then return nil end
    table.sort(pool, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.fp < b.fp          -- stable, so the set does not shuffle
    end)
    local set = {}
    for i = 1, math.min(n, #pool) do set[pool[i].fp] = true end
    return set
end

-- isUnread(src) -> the book has never been read. (#403: a shelf of spines for
-- what you have read and covers for what you have not.)
--
-- THE FLAG IS NOT OPTIONAL. The planner's status ladder fills src.status and
-- only then sets _spine_status_checked, so a checked record with no status is
-- a book that has genuinely never been opened -- the same predicate the spine
-- status glyph uses. A record that has NOT been through the ladder also has no
-- status, for a reason we know nothing about, and reading that as "unread"
-- would stand the entire shelf face out. Absent evidence is not evidence.
--
-- Three spellings reach records in the wild. Nil is the common one; "new" and
-- "unread" come from records built by the Kindle and Kobo sources, and the
-- sort engine already treats all three alike (STATUS_RANK's zero bucket), so
-- this agrees with the ordering a reader sees rather than inventing a fourth
-- opinion about what counts as started.
function SpineShelf.isUnread(src)
    if type(src) ~= "table" or src._spine_status_checked ~= true then
        return false
    end
    local st = src.status
    return st == nil or st == "new" or st == "unread"
end

-- isUnreadStandalone(src) -> unread, and in no series (issue 470).
function SpineShelf.isUnreadStandalone(src)
    if not SpineShelf.isUnread(src) then return false end
    local sname = src.series_name
    return type(sname) ~= "string" or sname == ""
end

-- ── Vertical CJK title ─────────────────────────────────────────────────────
-- A 90°-rotated string is unreadable for CJK (Chinese/Japanese/Korean) text
-- when the device is held normally. For CJK-dominant titles we instead paint
-- each glyph upright in a vertical column ("tategaki"). The helpers below do
-- the language detection, the per-glyph layout, and an adaptive font-size
-- solver that keeps the whole title on the spine (long titles shrink, short
-- titles fill the spine).

-- Split a UTF-8 string into a list of codepoint strings. Hand-rolled on
-- purpose: we avoid the `utf8` library, whose availability varies across
-- KOReader builds.
local function _splitChars(text)
    if not text or text == "" then return {} end
    local chars = {}
    local i, n = 1, #text
    while i <= n do
        local b = text:byte(i)
        local len
        if b < 0x80 then len = 1
        elseif b < 0xE0 then len = 2
        elseif b < 0xF0 then len = 3
        elseif b < 0xF8 then len = 4
        else len = 1 end
        if i + len - 1 > n then len = 1 end
        chars[#chars + 1] = text:sub(i, i + len - 1)
        i = i + len
    end
    return chars
end

-- True for a single CJK (or CJK-compatible) codepoint.
local function _isCJKChar(c)
    if not c or c == "" then return false end
    local b = c:byte(1)
    if not b then return false end
    local cp
    if b < 0x80 then
        cp = b
    elseif b < 0xE0 and #c >= 2 then
        cp = ((b - 0xC0) * 64) + (c:byte(2) - 0x80)
    elseif b < 0xF0 and #c >= 3 then
        cp = ((b - 0xE0) * 4096)
           + ((c:byte(2) - 0x80) * 64)
           + (c:byte(3) - 0x80)
    elseif b < 0xF8 and #c >= 4 then
        -- Four-byte: CJK Extension B and beyond (U+20000–U+3FFFF). The
        -- original detection returned false here, so obscure book titles
        -- were mis-classified as non-CJK and fell back to rotation.
        cp = ((b - 0xF0) * 262144)
           + ((c:byte(2) - 0x80) * 4096)
           + ((c:byte(3) - 0x80) * 64)
           + (c:byte(4) - 0x80)
        return (cp >= 0x20000 and cp <= 0x3FFFF)
    else
        return false
    end
    return (cp >= 0x3000 and cp <= 0x303F)   -- CJK punctuation
        or (cp >= 0x3040 and cp <= 0x30FF)   -- Japanese hiragana / katakana
        or (cp >= 0x3100 and cp <= 0x312F)   -- Bopomofo
        or (cp >= 0x31F0 and cp <= 0x31FF)   -- katakana phonetic extensions
        or (cp >= 0x3400 and cp <= 0x4DBF)   -- CJK Extension A
        or (cp >= 0x4E00 and cp <= 0x9FFF)   -- CJK Unified Ideographs
        or (cp >= 0xAC00 and cp <= 0xD7AF)   -- Hangul syllables
        or (cp >= 0x3130 and cp <= 0x318F)   -- Hangul compatibility jamo
        or (cp >= 0xF900 and cp <= 0xFAFF)   -- CJK compatibility ideographs
        or (cp >= 0xFF00 and cp <= 0xFFEF)   -- fullwidth forms
end

-- True when the text is CJK-dominant. Zero-width characters (U+200B/C/D,
-- U+FEFF) are invisible but count as a character, so a name like
-- "Legado​书目" (a zero-width space sneaked in by Calibre/Legado exports)
-- would otherwise drop below the CJK threshold and get rotated. Strip them
-- first. We also use a weighted width ratio (fullwidth CJK = 2, halfwidth
-- Latin = 1) instead of a raw character count: "漫威Marvel" is only 25% CJK
-- by count but ~40% by visual width, and a reader sees it as a Chinese title.
local function _isCJKText(text)
    text = text:gsub("\xE2\x80\x8B", "")
               :gsub("\xE2\x80\x8C", "")
               :gsub("\xE2\x80\x8D", "")
               :gsub("\xEF\xBB\xBF", "")
    local chars = _splitChars(text)
    if #chars == 0 then return false end
    local cjk_w, total_w = 0, 0
    for _, c in ipairs(chars) do
        if _isCJKChar(c) then
            cjk_w = cjk_w + 2
            total_w = total_w + 2
        else
            total_w = total_w + 1
        end
    end
    return total_w > 0 and (cjk_w / total_w >= 0.25)
end

-- ── Vertical layout tuning ─────────────────────────────────────────────────
-- Font size and glyph count share one budget: a short title (e.g. "三体")
-- should fill the spine at a large size, while a long title auto-shrinks but
-- still stays whole. The original code used a fixed size (borrowed from the
-- Latin path) and stepped by a text-widget line height (~1.3× size), which
-- served neither case well.
local VERT_MAX_SIZE  = 26    -- size ceiling; any larger overflows the spine
local VERT_MIN_SIZE  = 8     -- size floor; smaller is unreadable, so truncate
local VERT_TIGHTEN   = 0.86  -- step-tighten factor: a vertical glyph needs less
                             -- line gap than a horizontal line of text
local VERT_TIGHTEN_LONG = 0.80  -- tighter factor for long titles: squeeze a bit
                                -- more so the size does not drop too hard
local VERT_LONG_THRESH  = 12  -- use the tight factor once cell count reaches this
                              -- (short titles keep 0.86, visually unchanged)
local VERT_MAX_FRAC  = 0.90  -- glyph body may take up to this fraction of spine
                             -- width (a touch looser; wider spines get bigger text)
local VERT_ASCII_W   = 0.66  -- conservative Latin "width / size" estimate, for
                             -- tate-chu-yoko grouping
local VERT_MAX_GROUP = 4     -- tate-chu-yoko: merge at most this many consecutive
                             -- Latin chars into one horizontal cell ("1984")

-- Subtitle separators: when the title does not fit, keep the main title.
-- Use a plain (byte-exact) find -- CJK punctuation must NOT go into a Lua
-- character class like [^：:], because Lua 5.1 classes are byte-wise and
-- "：" = E3 80 82 would be split into three bytes, one of which (0x80) is a
-- middle byte of almost every CJK glyph, wrecking the match.
local VERT_TITLE_SEPS = { "：", ":", "·", "—", "–", "（", "(", "【", "「", "〔", "|", "｜" }

-- Return the main title: cut at the first separator.
local function _mainTitle(text)
    local cut
    for i = 1, #VERT_TITLE_SEPS do
        local p = text:find(VERT_TITLE_SEPS[i], 1, true)   -- plain = true, crucial
        if p and (not cut or p < cut) then cut = p end
    end
    if cut and cut > 1 then
        local m = text:sub(1, cut - 1):match("^(.-)%s*$")
        if #m >= 3 then return m end   -- at least one CJK glyph
    end
    return text
end

-- Group the character stream into "one cell per segment": consecutive Latin
-- chars become one horizontal cell (tate-chu-yoko, so "1984" lies across one
-- cell), everything else is one cell per glyph. Over-long Latin runs are split
-- at the cap so the group's size is not crushed.
local function _groupRuns(chars)
    local runs, i, n = {}, 1, #chars
    while i <= n do
        local b = chars[i]:byte(1) or 0
        if #chars[i] == 1 and b >= 0x21 and b <= 0x7E then
            local j = i
            while (j - i + 1) < VERT_MAX_GROUP and j + 1 <= n
                  and #chars[j + 1] == 1
                  and (chars[j + 1]:byte(1) or 0) >= 0x21
                  and (chars[j + 1]:byte(1) or 0) <= 0x7E do
                j = j + 1
            end
            runs[#runs + 1] = table.concat(chars, "", i, j)
            i = j + 1
        else
            runs[#runs + 1] = chars[i]
            i = i + 1
        end
    end
    return runs
end

-- Solve for the largest font size that fits n_cell cells inside run_len.
-- Probe the "汉" glyph height once at the max size and extrapolate linearly
-- (font metrics scale linearly with size); spinning up a TextWidget per
-- candidate size would be far too expensive on a slow device. When even the
-- minimum size does not fit, fall back to the minimum and truncate, leaving
-- one cell for an ellipsis.
local function _verticalSolve(n_cell, run_len, band_w, night)
    local hi = math.min(VERT_MAX_SIZE, math.floor(band_w * VERT_MAX_FRAC))
    local lo = VERT_MIN_SIZE
    if hi < lo then hi = lo end

    local face_name = BFont.getUIFontFace() or "cfont"
    local probe = TextWidget:new{
        text = "\xE6\xB1\x89", face = BFont:getFace(face_name, hi),
        fgcolor = _textColor(night), padding = 0,
    }
    local base_h = probe:getSize().h
    probe:free()
    if not base_h or base_h < 1 then return nil end
    -- Long titles use the tighter step to lift the size one notch; short
    -- titles keep the original factor, visually unchanged.
    local tighten = (n_cell >= VERT_LONG_THRESH) and VERT_TIGHTEN_LONG or VERT_TIGHTEN
    local step_k = (base_h / hi) * tighten

    for size = hi, lo, -1 do
        local cell = math.max(1, math.floor(size * step_k))
        if n_cell * cell <= run_len then
            return { size = size, cell = cell, n = n_cell, cut = false }
        end
    end

    local cell = math.max(1, math.floor(lo * step_k))
    local n    = math.floor(run_len / cell)
    if n < 2 then return nil end   -- not even "one glyph + ellipsis" fits
    return { size = lo, cell = cell, n = n - 1, cut = true }
end

-- Brackets in a vertical title (issue 462). Every glyph is drawn upright, so
-- "(" and "（" stood sideways to the text; Unicode's vertical presentation
-- forms are the brackets turned for vertical setting (the CJK fonts carry
-- them). Latin parentheses too: CJK metadata uses both, and left alone they
-- would be grouped into a tate-chu-yoko cell with any Latin beside them.
local VERTICAL_FORMS = {
    ["("] = "\xEF\xB8\xB5", [")"] = "\xEF\xB8\xB6",                    -- ( ) -> ︵ ︶
    ["\xEF\xBC\x88"] = "\xEF\xB8\xB5", ["\xEF\xBC\x89"] = "\xEF\xB8\xB6",  -- （ ）
    ["\xE3\x80\x90"] = "\xEF\xB8\xBB", ["\xE3\x80\x91"] = "\xEF\xB8\xBC",  -- 【】 -> ︻︼
    ["\xE3\x80\x8C"] = "\xEF\xB9\x81", ["\xE3\x80\x8D"] = "\xEF\xB9\x82",  -- 「」 -> ﹁﹂
    ["\xE3\x80\x8E"] = "\xEF\xB9\x83", ["\xE3\x80\x8F"] = "\xEF\xB9\x84",  -- 『』 -> ﹃﹄
    ["\xE3\x80\x8A"] = "\xEF\xB8\xBD", ["\xE3\x80\x8B"] = "\xEF\xB8\xBE",  -- 《》 -> ︽︾
    ["\xE3\x80\x88"] = "\xEF\xB8\xBF", ["\xE3\x80\x89"] = "\xEF\xB9\x80",  -- 〈〉 -> ︿﹀
    ["\xE3\x80\x94"] = "\xEF\xB8\xB9", ["\xE3\x80\x95"] = "\xEF\xB8\xBA",  -- 〔〕 -> ︹︺
    ["\xEF\xBC\xBB"] = "\xEF\xB9\x87", ["\xEF\xBC\xBD"] = "\xEF\xB9\x88",  -- ［］ -> ﹇﹈
    ["\xEF\xBD\x9B"] = "\xEF\xB8\xB7", ["\xEF\xBD\x9D"] = "\xEF\xB8\xB8",  -- ｛｝ -> ︷︸
}
function SpineShelf.verticalForms(chars)
    for i = 1, #chars do
        local v = VERTICAL_FORMS[chars[i]]
        if v then chars[i] = v end
    end
    return chars
end

-- Paint a CJK title vertically: glyphs upright, top to bottom, the whole run
-- centred in run_len (matching the Latin path). Returns the height used.
local function _paintVerticalCJK(bb, x, y, run_len, band_w, text, face_size, look, night)
    local chars = SpineShelf.verticalForms(_splitChars(text))
    if #chars == 0 then return 0 end

    -- Inset: leave a 1pt-scaled gap on each side, both to clear the hairline
    -- border (drawn on x and x+spine_w-1) and because a large glyph kissing
    -- the edge looks bad. All horizontal math below uses this net width.
    local inset = math.max(1, Space.px(1))
    local bw = band_w - 2 * inset
    if bw < 6 then inset, bw = 0, band_w end

    -- Group first (tate-chu-yoko): fewer cells means a larger font.
    local runs = _groupRuns(chars)
    local sol  = _verticalSolve(#runs, run_len, bw, night)
    if not sol then return 0 end

    -- Still truncated at the minimum size: retry with just the main title,
    -- preferring to keep the actual book name whole.
    if sol.cut then
        local short = SpineShelf.verticalForms(_splitChars(_mainTitle(text)))
        if #short > 0 and #short < #chars then
            local sruns = _groupRuns(short)
            local s2 = _verticalSolve(#sruns, run_len, band_w, night)
            if s2 and not s2.cut then
                runs, sol = sruns, s2
            end
        end
    end

    local face_name = BFont.getUIFontFace() or "cfont"
    local base_face = BFont:getFace(face_name, sol.size)
    local fg   = _textColor(night)
    local n    = math.min(sol.n, #runs)
    local total = (n + (sol.cut and 1 or 0)) * sol.cell
    local cy    = y + math.max(0, math.floor((run_len - total) / 2))

    local function _glyph(s)
        local cnt  = #_splitChars(s)
        local face = base_face
        -- A Latin group (tate-chu-yoko) lies across one cell; if its estimated
        -- width exceeds the net width, shrink just that group's size rather
        -- than crushing the whole title's size -- one year should not drag the
        -- rest of the title down.
        if cnt > 1 and (cnt * sol.size * VERT_ASCII_W) > bw then
            local gsize = math.max(6, math.floor(bw / (cnt * VERT_ASCII_W)))
            face = BFont:getFace(face_name, gsize)
        end
        local tw = TextWidget:new{ text = s, face = face, fgcolor = fg, padding = 0 }
        local sz = tw:getSize()
        -- A single glyph can still exceed the net width (fullwidth punctuation,
        -- metric drift). Measure the real width and re-render at a smaller size
        -- so every glyph stays inside the spine -- the last guard against
        -- "sticking out a little".
        if sz.w > bw then
            tw:free()
            local gsize = math.max(6, math.floor(sol.size * bw / sz.w))
            face = BFont:getFace(face_name, gsize)
            tw = TextWidget:new{ text = s, face = face, fgcolor = fg, padding = 0 }
            sz = tw:getSize()
        end
        if sz.w >= 1 and sz.h >= 1 then
            local ox = inset + math.max(0, math.floor((bw - sz.w) / 2))
            local oy = (cnt > 1 and sz.h < sol.cell)
                       and math.floor((sol.cell - sz.h) / 2) or 0
            tw:paintTo(bb, x + ox, cy + oy)
        end
        tw:free()
        cy = cy + sol.cell
    end

    for i = 1, n do _glyph(runs[i]) end
    if sol.cut then _glyph("\xE2\x80\xA6") end   -- … marks a truncated title
    return total
end

-- _splitTitle(text, run_len, measure) -> line1, line2 | nil
--
-- Where a title too long for one line of spine breaks into two: at a word
-- boundary, choosing the break that makes the LONGER of the two lines as short
-- as it can be, so the pair reads as a balanced block rather than a full line
-- and a stray word. The first line must fit whole; the second may still be
-- cut, but it holds what is left of a title that already had to break.
-- nil when there is no word boundary or no first line fits -- one word, or a
-- first word longer than the run -- and the caller keeps its single line.
-- measure(str) -> width in pixels, so the choice is testable without a font.
function SpineShelf._splitTitle(text, run_len, measure)
    local words = {}
    for w in tostring(text or ""):gmatch("%S+") do words[#words + 1] = w end
    if #words < 2 then return nil end
    local best_k, best_w
    for k = 1, #words - 1 do
        local a = table.concat(words, " ", 1, k)
        local wa = measure(a)
        if wa > run_len then break end
        local wb = measure(table.concat(words, " ", k + 1))
        local worst = math.max(wa, wb)
        if not best_w or worst < best_w then best_k, best_w = k, worst end
    end
    if not best_k then return nil end
    return table.concat(words, " ", 1, best_k),
           table.concat(words, " ", best_k + 1)
end

-- Rotated title: render horizontally into a scratch RGB32 buffer prefilled
-- with the spine colour (so glyph anti-aliasing blends into the right
-- ground), rotate the buffer, blit. Rotation cost is one copy of a
-- text-sized buffer.
local function _paintRotatedTitle(bb, x, y, run_len, band_w, text, face_size, look, night, author, inset)
    -- inset: the spine's border, which the title and the band of the
    -- spine's colour behind it must stay inside.
    inset = math.max(0, inset or 0)
    local inner = math.max(1, band_w - 2 * inset)
    if run_len < Screen:scaleBySize(14) or band_w < 8 then return end

    -- CJK-dominant titles: paint upright in a vertical column instead of
    -- rotating the whole string, which is unreadable when held normally.
    if _isCJKText(text) then
        local ok_cjk, err_cjk = pcall(function()
            local used = _paintVerticalCJK(bb, x, y, run_len, band_w,
                                           text, face_size, look, night)
            if author and author ~= "" and used > 0 then
                local gap = Space.px(10)
                local rem = run_len - used - gap
                if rem >= Screen:scaleBySize(20) and _isCJKText(author) then
                    local asize = math.max(6, face_size - 3)
                    _paintVerticalCJK(bb, x, y + used + gap, rem,
                                      band_w, author, asize, look, night)
                end
            end
        end)
        if not ok_cjk then
            logger.dbg("[bookshelf] spine CJK title paint failed: " .. tostring(err_cjk))
        end
        return
    end

    local ok, err = pcall(function()
        -- Shrink to fit: a narrow spine can't take the nominal size, so step
        -- the face down (never below 6dp) until the rendered line's height
        -- fits across the spine, rather than silently dropping the title.
        -- Which size is SpineShelf.titleFitSize's answer, so a series box can
        -- ask the same question of all its books before lettering any.
        local face_name = BFont.getUIFontFace() or "cfont"
        local size = SpineShelf.titleFitSize(band_w, face_size, inset)
        if not size then return end
        local tw = TextWidget:new{
            text      = text,
            face      = BFont:getFace(face_name, size),
            fgcolor   = _textColor(night),
            max_width = run_len,
            padding   = 0,
        }
        local sz = tw:getSize()
        if sz.h > inner then tw:free() return end
        local line_h = sz.h
        if sz.w < 1 or line_h < 1 then tw:free() return end
        -- A title too long for the run takes a second line where the spine
        -- is thick enough to hold two (issue 440: omnibuses, whose spines are
        -- the widest on the shelf and whose titles are the longest). Only
        -- then: a title that fits keeps its one line, whatever the width.
        -- Lines 1.05 em apart, the top panel title's own leading
        -- (hero_regions title.line_height = 0.05). A TextWidget's box is its
        -- full ascent + descent, so stacking boxes -- plus a gap -- set the
        -- two lines about half an em further apart than the title above the
        -- shelf does (maintainer). Glyph pixels may cross into the next
        -- line's box; the scratch buffer is one prefill under both.
        local face_px = tonumber(BFont:getFace(face_name, size).size) or line_h
        local pitch = math.min(line_h, math.floor(face_px * 1.05 + 0.5))
        local lines = { tw }
        if tw.isTruncated and tw:isTruncated() and pitch + line_h <= inner then
            local l1, l2 = SpineShelf._splitTitle(text, run_len, function(str)
                local m = TextWidget:new{ text = str,
                    face = BFont:getFace(face_name, size), padding = 0 }
                local w = m:getSize().w
                m:free()
                return w
            end)
            if l1 then
                tw:free()
                lines = {}
                for i, str in ipairs({ l1, l2 }) do
                    lines[i] = TextWidget:new{
                        text      = str,
                        face      = BFont:getFace(face_name, size),
                        fgcolor   = _textColor(night),
                        max_width = run_len,
                        padding   = 0,
                    }
                end
            end
        end
        local widths = {}
        for i = 1, #lines do widths[i] = math.min(lines[i]:getSize().w, run_len) end
        local last_w = widths[#lines]
        local sh = (#lines - 1) * pitch + line_h
        -- The author rides the same band in a smaller face, above the title
        -- the way a printed spine sets it -- only when the title left it a
        -- worthwhile stretch of spine to sit on. On a wrapped title, after
        -- its last line.
        local atw, asz, author_w = nil, nil, 0
        local seg_gap = Space.px(10)
        if author and author ~= "" then
            local avail = run_len - last_w - seg_gap
            if avail >= Screen:scaleBySize(28) then
                local asize = math.max(6, size - 3)
                atw = TextWidget:new{
                    text      = author,
                    face      = BFont:getFace(face_name, asize),
                    fgcolor   = _textColor(night),
                    max_width = avail,
                    padding   = 0,
                }
                asz = atw:getSize()
                if asz.w < 1 or asz.h > line_h then
                    atw:free()
                    atw = nil
                else
                    author_w = math.min(asz.w, avail)
                end
            end
        end
        -- Each line's full extent along the run; the last carries the author.
        local extent = {}
        for i = 1, #lines do extent[i] = widths[i] end
        if atw then extent[#lines] = last_w + seg_gap + author_w end
        local sw = 1
        for i = 1, #lines do sw = math.max(sw, extent[i]) end
        local scratch = Blitbuffer.new(sw, sh, Blitbuffer.TYPE_BBRGB32)
        -- NOT scratch:fill() -- fill flattens its colour argument to
        -- luminance via getColor8. Each scratch ROW becomes a screen COLUMN
        -- after rotation, so the prefill carries the body's gradient ramp
        -- row-by-row -- a flat band would sit as a stripe on the gradient.
        -- Where the block sits across the spine: centred on its LETTERS,
        -- not its box. A line's box runs from the ascender to the
        -- descender, so the letters sit nearer its top, and centring the
        -- box put them visibly off centre at larger sizes. The letters'
        -- middle is taken as halfway up a capital (0.35 em above the
        -- baseline); the block then moves by the difference, kept inside
        -- the border. "Top" is the side the letters' tops face after the
        -- rotation (scratch row 0; see below).
        local ink_shift = 0
        do
            local base = lines[1].getBaseline and lines[1]:getBaseline() or nil
            if base and #lines == 1 then
                local ink_mid = base - 0.35 * face_px
                ink_shift = math.floor(sh / 2 - ink_mid + 0.5)
            end
        end
        local slack = inner - sh
        local pos = math.floor(slack / 2)
        -- Moving the block toward its letters' BOTTOM side centres them.
        local rot_top_left = (SpineShelf.titleRotation() == 270)
        pos = pos + (rot_top_left and ink_shift or -ink_shift)
        if pos > slack then pos = slack end
        if pos < 0 then pos = 0 end
        local band_off = inset + pos
        -- Read ONCE, outside the row loop: this runs per scratch row.
        local rot_deg   = SpineShelf.titleRotation()
        local band_flip = (rot_deg == 270)
        -- One pixel per row, copied along it (_fillRight) when it can be.
        local double = _doublable(scratch, 0, 0, sw, sh)
        for ry = 0, sh - 1 do
            local jx = band_flip and (sh - 1 - ry) or ry
            scratch:paintRectRGB32(0, ry, double and 1 or sw, 1,
                _tintColor(look, _rampF(band_off + jx, band_w, look), night))
        end
        if double then _fillRight(scratch, 0, 0, sw, sh) end
        -- Line one on scratch row 0: the rotation then puts it on the side the
        -- letters' tops face, which is where a reader tilting their head
        -- starts, in either text direction. Each line centred along the run,
        -- as a printed spine sets them; one line fills sw, so it sits at 0.
        for i = 1, #lines do
            local ly = (i - 1) * pitch
            local lx = math.floor((sw - extent[i]) / 2)
            lines[i]:paintTo(scratch, lx, ly)
            lines[i]:free()
            if atw and i == #lines then
                atw:paintTo(scratch, lx + last_w + seg_gap,
                            ly + math.floor((line_h - asz.h) / 2))
                atw:free()
            end
        end
        local rot = scratch:rotatedCopy(rot_deg)
        scratch:free()
        local rw, rh = rot:getWidth(), rot:getHeight()
        -- Across the spine where band_off put it (inside the border, the
        -- letters centred); centred along the run.
        local dx = x + band_off
        local dy = y + math.floor((run_len - rh) / 2)
        bb:blitFrom(rot, dx, dy, 0, 0, rw, rh)
        rot:free()
    end)
    if not ok then
        logger.dbg("[bookshelf perf] spineshelf: title paint failed: " .. tostring(err))
    end
end

-- Level (unrotated) single line centred in the given box; returns height used.
local function _paintLevelText(bb, x, y, box_w, text, face, night)
    local used = 0
    pcall(function()
        local tw = TextWidget:new{
            text      = text,
            face      = face,
            fgcolor   = _textColor(night),
            max_width = box_w,
            padding   = 0,
        }
        local sz = tw:getSize()
        if sz.w >= 1 and sz.h >= 1 then
            tw:paintTo(bb, x + math.floor((box_w - sz.w) / 2), y)
            used = sz.h
        end
        tw:free()
    end)
    return used
end

local SeeThrough = require("lib/bookshelf_see_through")

-- spineFaded(book) -> is this book faded on a spine shelf (on hold, or
-- finished with "Fade finished books" on)? The same decision a cover takes.
function SpineShelf.spineFaded(book)
    if not book then return false end
    -- A stand-in while a source loads: the shelf shows through it.
    if book.skeleton then return true end
    if book._spine_status_checked and book.status == nil then return false end
    local d
    local ok = pcall(function() d = CoverProgress.decide(book, "spines") end)
    return ok and type(d) == "table" and d.on_hold_fade == true
end

local function _statusGlyph(book)
    -- Only on the server (a MangaDex chapter not downloaded): a cloud in the
    -- status glyph's place, unless a status says more (read on the account).
    local function cloudOr(g)
        if (g == nil or g == CoverProgress.GLYPH_BOOKMARK) and DownloadedMark.cloud(book) then
            return DownloadedMark.cloudGlyph(book)
        end
        return g
    end
    if book and book._spine_status_checked and book.status == nil then
        -- Checked at plan time and genuinely never opened: nothing for
        -- decide() to say, and its lazy fallback would re-open the sidecar.
        return cloudOr(nil)
    end
    local d
    local ok = pcall(function() d = CoverProgress.decide(book, "spines") end)
    if not ok or type(d) ~= "table" then return nil end
    if d.glyph == "in_progress" then return cloudOr(CoverProgress.GLYPH_BOOKMARK) end
    if d.glyph == "complete_bookmark" or d.glyph == "complete_tickbox" then
        return CoverProgress.GLYPH_BOOKMARK_CHECK
    end
    if d.on_hold then return CoverProgress.GLYPH_PAUSE_CIRCLE end
    return cloudOr(nil)
end

-- Status glyph and favourite star, as a fraction of the spine's DP width.
--
-- Both ratios sit above the title face's 0.5 and both floors above its 8, so
-- the mark stays bigger than the words beside it: a badge that matches the
-- title's size stops reading as a badge. The ceilings are what keep a fat
-- spine's badges from crowding the title out, which is the whole point of
-- capping them at all.
local GLYPH_STATUS = { ratio = 0.6, min_dp = 9, max_dp = 15 }
local GLYPH_FAV    = { ratio = 0.5, min_dp = 8, max_dp = 13 }

-- Size for one of those, in DP.
--
-- DP, not pixels: BFont:getFace scales whatever it is given
-- (Screen:scaleBySize), so deriving this from the spine's pixel width would
-- scale twice and make the glyph's share of the spine depend on how big the
-- screen is.
--
-- Capped the way the title face is: at what an AVERAGE book on this shelf
-- earns (ref_w_dp), so a 1000-page spine does not wear badges that tower over
-- its neighbours'. Below that cap each spine still scales with its own width.
local function _glyphSizeDp(w_dp, ref_w_dp, spec)
    local cap = math.max(spec.min_dp, math.min(spec.max_dp,
                    math.floor((ref_w_dp or 22) * spec.ratio)))
    return math.max(spec.min_dp,
                    math.min(cap, math.floor((w_dp or 20) * spec.ratio)))
end

-- ── The slot widget ─────────────────────────────────────────────────────────
-- One book, spine-on (or face-out). Fully custom paint; the InputContainer
-- shell supplies tap/hold/double-tap over the slot's footprint.

local SpineBookSlot = InputContainer:extend{
    book       = nil,   -- the item: a book record OR a group (folder/stack)
    entry      = nil,   -- plan entry: { w, h, w_dp, look, face_out, label }
    width      = nil,   -- slot width px
    height     = nil,   -- row height px (spine stands on the bottom edge)
    callbacks  = nil,   -- the _shelfCallbacks table (on_book_tap, on_series_tap, ...)
    show_series = true,
    lift_headroom = 0, -- px of empty strip above the row a selected
                       -- book may rise into before it has to shrink
    -- Untidy shelf: Spines (set by rowWidget): lean = { deg, room }
    -- for a book the plan leans (deg as it is drawn; room the px between it
    -- and its support as laid out, see _standDx); lean_layer, the row's
    -- layer that paints it after the books beside it; leaned_on, a book
    -- something leans on (lifted, it paints after the leaning book, in
    -- front of it).
    lean       = nil,
    lean_layer = nil,
    leaned_on  = nil,
}

-- Route a gesture to the callback the item's kind wants -- the same
-- dispatch ShelfRow does across its per-kind branches, folded into one
-- lookup because every spine paints the same either way.
local function _itemCallback(cbs, item, gesture)
    if not (cbs and item) then return nil end
    -- A source's folder record (issue 588) carries a pseudo-path; it is a
    -- folder for all that, so it is asked before "has a path, so a book".
    if item.is_opds_nav or item.kind == "opds_nav" then return cbs["on_opds_nav_" .. gesture] end
    if item.filepath then return cbs["on_book_" .. gesture] end
    local kind = item.kind
    if kind == "folder"   then return cbs["on_folder_" .. gesture] end
    if kind == "author"   then return cbs["on_author_" .. gesture] end
    if kind == "genre"    then return cbs["on_genre_" .. gesture] end
    if kind == "tag"      then return cbs["on_tag_" .. gesture] end
    if kind == "language" then return cbs["on_language_" .. gesture] end
    if kind == "opds_nav" then return cbs["on_opds_nav_" .. gesture] end
    if item.books or item.first_book then return cbs["on_series_" .. gesture] end
    return nil
end

function SpineBookSlot:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = {
        Tap       = { GestureRange:new{ ges = "tap",        range = self.dimen } },
        Hold      = { GestureRange:new{ ges = "hold",       range = self.dimen } },
        DoubleTap = { GestureRange:new{ ges = "double_tap", range = self.dimen } },
    }
end

function SpineBookSlot:getSize() return self.dimen end

function SpineBookSlot:onTap(_arg, ges)
    -- The tap range is the slot's whole column, so the wall above a short
    -- book is that book's. While another book is lifted, a tap up there is
    -- empty space: it falls through and the shelf puts the lifted book back
    -- (BookshelfWidget:_dropLift). With nothing lifted the whole column still
    -- picks the book, which is kinder to short spines.
    if not self.is_selected and ges and ges.pos and self.entry and self.dimen and self.dimen.y
            and self.callbacks and self.callbacks.lift_shown and self.callbacks.lift_shown() then
        local top = self.dimen.y + self.height - math.min(self.entry.h or self.height, self.height)
        if ges.pos.y < top - Screen:scaleBySize(6) then return false end
    end
    local cb = _itemCallback(self.callbacks, self.book, "tap")
    -- Rendezvous for an opening effect drawn by the caller (a micro-module's
    -- spines: lib/bookshelf_module_open); validated by filepath, then cleared.
    if cb and self.book then SpineShelf.last_tapped_slot = self end
    if cb then cb(self.book) return true end
end

function SpineBookSlot:onHold()
    local cb = _itemCallback(self.callbacks, self.book, "hold")
    if cb then cb(self.book) return true end
end

function SpineBookSlot:onDoubleTap()
    -- Books only: double tap opens directly (#271); groups have no "open",
    -- nor has a source's folder record, path or not.
    if self.book and self.book.filepath and not self.book.is_opds_nav and self.callbacks
            and self.callbacks.on_book_open then
        SpineShelf.last_tapped_slot = self
        self.callbacks.on_book_open(self.book)
        return true
    end
end

-- paintTo blits a cached offscreen render. Every setDirty on the shelf
-- repaints the WHOLE widget tree (the refresh region only limits the e-ink
-- update), and a spine render is expensive (a rotated-title TextWidget per
-- book) -- selection taps felt slow because ~30 titles re-rendered per tap.
-- The cache re-renders only when the slot's state key changes; book/look
-- refreshes go through invalidate().
-- Is something painted behind the shelf right now?
--
-- Set by the shelf widget before it builds. A slot renders into its OWN
-- buffer and blits it, so the ground it starts from decides whether anything
-- behind the books can be seen at all: opaque page white on a plain page,
-- nothing at all when there is a wallpaper. Module-level rather than threaded
-- through every constructor because it is one answer for the whole screen and
-- a slot that disagreed with its neighbour would be a visible seam.
SpineShelf.has_wallpaper = false

-- shadowsEnabled() -> should the shelf paint its depth (the recess behind the
-- books, and the shading either side of each spine that reads as a cast
-- shadow)? On unless the reader turned it off in Advanced > Performance
-- tweaks. Read live rather than cached: it changes at most once in a session,
-- and a rebuild follows the toggle, so there is nothing to invalidate.
function SpineShelf.shadowsEnabled()
    return BookshelfSettings.read("spine_no_shadows", false) ~= true
end
-- shadowAssets() -> paint the book shadows from the image masks
-- (lib/bookshelf_shadow_assets). The default since 5.3; the banded ramps
-- stay as the fallback when the masks cannot load, and the whole depth is
-- still switched off by spine_no_shadows (Performance tweaks).
function SpineShelf.shadowAssets()
    return BookshelfSettings.read("spine_shadow_assets", true) ~= false
end
-- recessSideReach() -> px: how far a book's side shadow reaches past its
-- edge in the recess painter in use: the side mask's width with the masks
-- on (or the banded side, should the masks fail to load and that be the
-- wider), the banded side with them off; 0 with the shadows off.
function SpineShelf.recessSideReach()
    if not SpineShelf.shadowsEnabled() then return 0 end
    local dp = RECESS_SIDE_DP
    if SpineShelf.shadowAssets() then
        local ok, SA = pcall(require, "lib/bookshelf_shadow_assets")
        if ok and type(SA) == "table" and SA.DP and SA.DP.side then
            dp = math.max(dp, SA.DP.side)
        end
    end
    return math.max(1, Screen:scaleBySize(dp))
end
-- paintShadowAssets(bb, x, y, cols, opts) -> true when the masks painted
-- the row's recess; false (masks missing, or a paint error) leaves it to the
-- banded painter.
function SpineShelf.paintShadowAssets(bb, x, y, cols, opts)
    local ok, done = pcall(function()
        return require("lib/bookshelf_shadow_assets").paintRow(bb, x, y, cols, opts)
    end)
    if not ok then logger.warn("[bookshelf] shadow assets:", done) end
    return ok and done == true
end
-- shadeDesign(bb, x, y, w, h, by) -- darken (lighten, in a night frame) a
-- patch of a pack's plank design by `by`: how a shadow falls on a design,
-- where on Bookshelf's own plank it would be a computed plank colour.
function SpineShelf.shadeDesign(bb, x, y, w, h, by)
    local ok, Wallpaper = pcall(require, "lib/bookshelf_wallpaper")
    if ok and Wallpaper then Wallpaper.shadeRect(bb, x, y, w, h, by, _nightMode()) end
end

-- seeThrough() -> is there something behind the books that a slot must
-- not paint over: a wallpaper, or a pack's plank design (whose top band
-- stands behind them and whose middle is under their feet).
function SpineShelf.seeThrough()
    return SpineShelf.has_wallpaper or SpineShelf.activePlankDesign() ~= nil
end

function SpineShelf.setHasWallpaper(v)
    -- No cache flush needed: the ground is part of the render key, so a
    -- render made on the other ground simply misses and ages out of the LRU
    -- on its own. Flushing would throw away renders that are still correct
    -- for the state being returned to.
    SpineShelf.has_wallpaper = v and true or false
end

-- _themeChar(night) -> "T" (dark look) or "t", memoised on the settings
-- generation and the night flag. _renderKey runs for every visible slot on
-- every paint, only to look the cache up; it was requiring cover_progress and
-- resolving the theme each time.
local _theme_memo = nil
local function _themeChar(night)
    local gen = BookshelfSettings.generation and BookshelfSettings.generation() or 0
    local m = _theme_memo
    if m and m.gen == gen and m.night == night then return m.v end
    local v = "-"
    local ok, CP = pcall(require, "lib/bookshelf_cover_progress")
    if ok and CP and CP.theme then
        local ok_t, dark = pcall(CP.theme)
        v = (ok_t and dark) and "T" or "t"
    end
    _theme_memo = { gen = gen, night = night, v = v }
    return v
end

-- _marksChars() -> what a spine's own glyphs depend on, memoised on the
-- settings generation like _themeChar (issue 605). The status glyph, the
-- favourite heart or star and the series number are baked into a render, so
-- the favourite icon, every mark's spine switch and the styles decide() reads
-- for the status glyph all belong in the key.
local MARK_STYLE_KEYS = { "progress_badge_style", "progress_badge_enabled",
                          "on_hold_display", "on_hold_badge_enabled" }
local _marks_memo = nil
local function _marksChars()
    local gen = BookshelfSettings.generation and BookshelfSettings.generation() or 0
    local m = _marks_memo
    if m and m.gen == gen then return m.v end
    local parts = {
        CoverProgress.favoriteIcon and CoverProgress.favoriteIcon() or "-",
        Marks.signature("spines"),
    }
    for i = 1, #MARK_STYLE_KEYS do
        parts[#parts + 1] = tostring(BookshelfSettings.read(MARK_STYLE_KEYS[i]))
    end
    local v = table.concat(parts, ":")
    _marks_memo = { gen = gen, v = v }
    return v
end

function SpineBookSlot:_renderKey(night)
    local e = self.entry
    local fp = (self.book and self.book.filepath) or self.entry.label or "?"
    return table.concat({
        fp, self.width, self.height, e.w, e.h,
        self.is_selected and "s" or "-",
        self.is_bulk_selected and "B" or "-",
        night and "n" or "d",
        -- The shelf's own theme, separately from the device's night flag.
        -- A render bakes palette colours (the plank, the border, the badge),
        -- and those now follow a setting that can change while the device
        -- flag does not -- so a key that only knew the flag would serve a
        -- light-themed spine to a dark shelf.
        _themeChar(night),
        -- The glyphs at the head and foot: favourite icon, mark switches.
        _marksChars(),
        self.show_author == false and "A" or "a",
        -- The downloaded tick at the head: the same file wears it on one
        -- shelf and not on the Downloaded shelf, where all are downloads.
        DownloadedMark.wanted(self.book) and "D"
            or (DownloadedMark.cloud(self.book) and (self.book.downloading and "c" or "C") or "-"),
        -- The ground is part of the picture: a render made over page white
        -- has the page baked into every pixel the book does not cover.
        SpineShelf.seeThrough() and "W" or "-",
        -- The title run's direction is baked in too: without this the shelf
        -- keeps painting the old rotation until something else evicts it.
        SpineShelf.titleRotation(),
        e.binding or "hardcover",
        -- Text size > Spine text: the lettering is baked in.
        SpineShelf.spineTextScale(),
        -- The fill colour: Image contrast's boost changes it with nothing
        -- else about the book changing.
        e.look and string.format("%d,%d,%d", e.look.r or 0, e.look.g or 0, e.look.b or 0) or "-",
        -- A lying book's render has no rounding of its own (flat_ramp).
        e.look and e.look.flat_ramp and "F" or "-",
    }, "|")
end

-- _cachedRender(night) -> bb, key: this slot's offscreen render from the
-- module cache, rendered and cached on a miss; nil when the render failed.
-- The cache owns the buffer.
function SpineBookSlot:_cachedRender(night)
    local key = self:_renderKey(night)
    local cached = _render_cache[key]
    if cached then return cached, key end
    local _tr = _gettime()
    local ok = pcall(function()
        -- Match the screen's buffer type: greyscale devices cache at
        -- 1 byte/px and flatten colour exactly once, colour screens
        -- keep RGB32.
        local btype = (Screen.bb and Screen.bb.getType and Screen.bb:getType())
                      or Blitbuffer.TYPE_BBRGB32
        if SpineShelf.seeThrough() then
            -- An alpha-capable buffer, and NO ground painted into it.
            -- Blitbuffer.new callocs, so a fresh one is already fully
            -- transparent; the book then draws itself opaquely on top and
            -- everything it does not cover stays see-through.
            --
            -- Only TWO of the six types carry alpha: BB8A, which is grey,
            -- and RGB32. So a colour screen has to be promoted to RGB32
            -- rather than dropped to BB8A -- "not RGB32" is not the same
            -- as "not colour". RGB16 and RGB24 are colour buffers too,
            -- and on a device with one of those every spine came out a
            -- flat grey while the wallpaper behind it kept its colour,
            -- because this is the one surface that renders through a
            -- cache of its own (issue 430).
            local colour = (btype == Blitbuffer.TYPE_BBRGB16)
                        or (btype == Blitbuffer.TYPE_BBRGB24)
                        or (btype == Blitbuffer.TYPE_BBRGB32)
            btype = colour and Blitbuffer.TYPE_BBRGB32
                    or Blitbuffer.TYPE_BB8A
        end
        local c = Blitbuffer.new(self.width, self.height, btype)
        if not SpineShelf.seeThrough() then
            -- Page ground, pre-invert space (white displays black in night
            -- via the frame invert, same as the shelf's own background).
            c:paintRectRGB32(0, 0, self.width, self.height,
                             Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF))
        end
        self:_renderInto(c, night)
        _renderCachePut(key, c)
        _render_after[key] = self._paint_after
        cached = c
    end)
    if not ok or not cached then return nil, key end
    SpineShelf._renders = (SpineShelf._renders or 0) + 1
    SpineShelf._render_ms = (SpineShelf._render_ms or 0)
                            + (_gettime() - _tr) * 1000
    return cached, key
end

-- ── Leaning (Untidy shelf: Spines) ─────────────────────────────────
-- A book the plan leans is drawn as its upright render tipped about its foot
-- on the lean side (Lean.render), reaching out of its slot into the room the
-- plan left beside it. Its tap area stays its slot. A lifted book, or one
-- tipping off the shelf, stands upright to move, as any book does.

-- _leaning() -> the degrees this book is drawn leaning by now, or nil.
function SpineBookSlot:_leaning()
    local l = self.lean
    if not l or self.is_selected or self._tilt then return nil end
    return l.deg
end

-- _liftFrom(x) -> the screen column a lifted spine drawn at x fills its lift
-- gap from (SpineShelf.fillLiftGap): the shelf just past its flush block, on
-- the side the block begins: its left, or under a right-to-left UI (the row
-- drawn mirrored, flush_right) its right. Inside the block it would be the
-- next book, a band of it stretched over the gap.
function SpineBookSlot:_liftFrom(x)
    local f = self.flush_dx or 0
    if self.flush_right then return x + self.width + f end
    return x - f - 1
end

-- _standDx() -> px: where a leaning book stands while it stands upright
-- (lifted, or tipping off the shelf), from its slot: the middle of its room,
-- the slot and the lean's gap beside it (maintainer: it snapped back against
-- the book on its far side). Toward the support, by half the gap, rounded
-- down: by the deg the slot is drawn with, so a row drawn mirrored, its
-- room on the other side, mirrors this too. 0 for a book that does not lean.
-- Its tap area stays the slot, and the lean's refresh (refreshRect) already
-- takes in all of the room.
function SpineBookSlot:_standDx()
    local l = self.lean
    if not (l and l.deg and l.deg ~= 0) then return 0 end
    local half = math.floor((tonumber(l.room) or 0) / 2)
    if half <= 0 then return 0 end
    return l.deg > 0 and half or -half
end

-- _leanedRender(night, deg) -> bb, key: the leaned book from the module
-- cache, made from the upright render on a miss; nil when it cannot be.
-- Keyed by the upright render's key and the angle, so the option turned off
-- (no lean: the upright key), another angle, or anything that changes the
-- upright render (a lift, the book's look) never serves it, and
-- invalidateRender drops it with the book's other renders.
-- _render_after[key]: where it goes from the slot's top-left (dx, dy), and
-- the upright foot's nick (its pivot corner stays on the plank).
--
-- Over a wallpaper or plank design it is the leaned book alone, see-through
-- around it. Over a plain page it is that and the slot's own ground, page
-- white over the slot as above a short spine, so the corners the lean
-- uncovers in the slot read as the page the upright book would show; the
-- room beside the slot stays see-through, the recess painted there shows.
function SpineBookSlot:_leanedRender(night, deg)
    -- The leaned key first: the cache drops the oldest first, never moving
    -- a hit to the back, so the upright render made first goes before the
    -- leaned one made from it. Asked for first, a gone upright render was
    -- made again on every paint only to name a leaned render still kept.
    local ukey = self:_renderKey(night)
    local key = ukey .. "|lean" .. string.format("%.3f", deg)
    local hit = _render_cache[key]
    if hit then return hit, key end
    local up
    up, ukey = self:_cachedRender(night)
    if not up then return nil end
    key = ukey .. "|lean" .. string.format("%.3f", deg)
    local W, H = self.width, self.height
    local ok, img, dx, dy = pcall(function()
        local h = math.min(self.entry.h or H, H)
        local sp, ox, oy = require("lib/bookshelf_lean").render(up, W, h, deg)
        if not sp then return nil end
        if SpineShelf.seeThrough() then return sp, ox, oy end
        local sw, sh = sp:getWidth(), sp:getHeight()
        local x0, y0 = math.min(0, ox), math.min(0, oy)
        local u = Blitbuffer.new(math.max(W, ox + sw) - x0, math.max(H, oy + sh) - y0, sp:getType())
        u:paintRectRGB32(-x0, -y0, W, H, Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF))
        -- In the slot, the book over its ground. Out of it, the book's own
        -- pixels copied, alpha and all: an alpha blit keeps the target's
        -- alpha, and there the target is see-through, so the book would be.
        local ix0, iy0 = math.max(0, ox), math.max(0, oy)
        local ix1, iy1 = math.min(W, ox + sw), math.min(H, oy + sh)
        if ix1 > ix0 and iy1 > iy0 then
            u:alphablitFrom(sp, ix0 - x0, iy0 - y0, ix0 - ox, iy0 - oy, ix1 - ix0, iy1 - iy0)
        end
        local function copy(ax0, ay0, ax1, ay1)
            if ax1 > ax0 and ay1 > ay0 then
                u:blitFrom(sp, ax0 - x0, ay0 - y0, ax0 - ox, ay0 - oy, ax1 - ax0, ay1 - ay0)
            end
        end
        copy(ox, oy, math.min(0, ox + sw), oy + sh)      -- left of the slot
        copy(math.max(W, ox), oy, ox + sw, oy + sh)      -- right of it
        copy(ix0, oy, ix1, math.min(0, oy + sh))         -- above it
        sp:free()
        return u, x0, y0
    end)
    if not ok then logger.dbg("[bookshelf] leaned spine render failed:", img) end
    if not ok or not img then return nil end
    local rec = _render_after[ukey]
    _renderCachePut(key, img, true)
    _render_after[key] = { feet = rec and rec.feet, dx = dx, dy = dy }
    return img, key
end

-- _paintLeaned(bb, x, y, night, deg) -> true when the leaned book painted.
function SpineBookSlot:_paintLeaned(bb, x, y, night, deg)
    -- The key the deferred paint just looked up (paintTo), when it was for
    -- this target, night state and angle and the render is still cached:
    -- one lookup a paint, not two. Otherwise (a paint not deferred, another
    -- target or state, an eviction since) the whole lookup.
    local key = (self._lean_key_bb == bb and self._lean_key_night == night
                 and self._lean_key_deg == deg) and self._lean_key or nil
    self._lean_key, self._lean_key_bb = nil, nil
    self._lean_key_night, self._lean_key_deg = nil, nil
    local img = key and _render_cache[key]
    if not img then img, key = self:_leanedRender(night, deg) end
    if not img then return false end
    local rec = _render_after[key]
    local ix, iy = x + rec.dx, y + rec.dy
    local iw, ih = img:getWidth(), img:getHeight()
    self:_keepUnder(bb, math.min(x, ix), math.min(y, iy),
                    math.max(x + self.width, ix + iw), math.max(y + self.height, iy + ih))
    local see = nil
    if self._faded and not self.is_bulk_selected then
        see = SeeThrough.take(bb, ix, iy, iw, ih)
    end
    bb:alphablitFrom(img, ix, iy, 0, 0, iw, ih)
    if see then SeeThrough.put(see, bb, CoverProgress.FADE_STRENGTH) end
    SpineShelf.finishSlot(bb, x, y, rec, self:_liftFrom(x))
    return true
end

-- _keepUnder(bb, x0, y0, x1, y1): what the leaned book is about to cover
-- (its slot and the room it reaches into) is kept: the opening tilt stands
-- the book upright and puts it back first (paintOpeningTilt). Kept from
-- whatever it paints into, as the slot's dimen is: its last paint is the one
-- on screen, painted there or into a page painted ahead and shown as it is
-- (a page turned to from its kept pixels paints no book). A paint clipped
-- to a few rects (the selection repaint) has fresh pixels only inside them,
-- the screen elsewhere still holding the book as it was last painted: it
-- refreshes those parts of what was kept, or, with nothing whole kept there
-- yet, keeps nothing. A rect that takes in all of it has repainted all of
-- it, as a whole paint has, and it is kept whole: the selection repaint that
-- sets a lifted leaning book down is one (its refreshRect and the pad above
-- take in the slot and all the lean reaches), and lifted, the book stood
-- upright with nothing kept, so its opening tilt would have nothing to put
-- back, leaving the leaned book's overhang on screen beside the tilt.
function SpineBookSlot:_keepUnder(bb, x0, y0, x1, y1)
    local real = require("lib/bookshelf_clip_bb").real(bb)
    pcall(function()
        local w, h = x1 - x0, y1 - y0
        local g, at = self._under, self._under_at
        local same = g and at and at.x == x0 and at.y == y0 and at.w == w and at.h == h
        -- A real blitbuffer is an ffi cdata, not a table: rawget on it
        -- throws (ClipBB.real's own guard).
        local rects = type(bb) == "table" and rawget(bb, "_is_clip") and rawget(bb, "_rects")
        if rects then
            for _i, c in ipairs(rects) do
                if c.x <= x0 and c.y <= y0 and c.x + c.w >= x1 and c.y + c.h >= y1 then
                    rects = nil
                    break
                end
            end
        end
        if not rects then
            if not (g and g:getWidth() == w and g:getHeight() == h) then
                if g then g:free() end
                g = Blitbuffer.new(w, h, real:getType())
                self._under = g
            end
            g:blitFrom(real, 0, 0, x0, y0, w, h)
            self._under_at = { x = x0, y = y0, w = w, h = h }
        elseif same then
            for _i, c in ipairs(rects) do
                local cx0, cy0 = math.max(c.x, x0), math.max(c.y, y0)
                local cx1, cy1 = math.min(c.x + c.w, x1), math.min(c.y + c.h, y1)
                if cx1 > cx0 and cy1 > cy0 then
                    g:blitFrom(real, cx0 - x0, cy0 - y0, cx0, cy0, cx1 - cx0, cy1 - cy0)
                end
            end
        else
            self._under_at = nil
        end
    end)
end

-- refreshRect() -> the screen rect a change of this book's state reaches:
-- its slot, and for a leaning book the leaned book's reach out of it and
-- the recess shadow that changes with it. Lifted or set down, the book
-- stands upright or leans again, and its side wedges move between its
-- upright and its slanted edges, reaching over the books either side of it
-- (and theirs over it): so the rect takes in the side reach
-- (recessSideReach) either way past the leaned book. Above, the selection
-- repaint's upward pad covers the halo. The slot's dimen when it does not
-- lean or has not painted yet.
function SpineBookSlot:refreshRect()
    local d = self.dimen
    local l = self.lean
    if not (l and d and d.x) then return d end
    local h = math.min(self.entry.h or self.height, self.height)
    local k = require("lib/bookshelf_lean").corners(self.width, h, l.deg)
    local top = self.height - h
    local x0, x1, y0 = 0, self.width, 0
    for _i, c in ipairs({ k.foot, k.far_top, k.near_top }) do
        x0 = math.min(x0, math.floor(c.x) - 1)
        x1 = math.max(x1, math.ceil(c.x) + 1)
        y0 = math.min(y0, top + math.floor(c.y) - 1)
    end
    local side = SpineShelf.recessSideReach()
    x0, x1 = x0 - side, x1 + side
    return Geom:new{ x = d.x + x0, y = d.y + y0, w = x1 - x0, h = d.h - y0 }
end

function SpineBookSlot:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    -- A leaning book paints after the books of its row (the row's lean
    -- layer), or the one it rests on would paint over its top; and a lifted
    -- book something leans on after that, standing in front of it.
    local layer = self.lean_layer
    if layer and not self._from_layer
            and (self:_leaning() or (self.is_selected and self.leaned_on)) then
        -- Its leaned render made now all the same: painted alone (the build
        -- ahead warms a page's books one at a time) it reaches no layer, and
        -- the row's whole paint, meant to find it cached, would make it.
        -- Its key kept, with the target it was for, for the layer's paint
        -- of it in the same pass (_paintLeaned).
        local deg = self:_leaning()
        if deg then
            local night = _nightMode()
            local _img, key = self:_leanedRender(night, deg)
            self._lean_key, self._lean_key_bb = key, bb
            self._lean_key_night, self._lean_key_deg = night, deg
        end
        layer:defer(self, bb, x, y)
        return
    end
    if self.keep_ground then
        -- What is behind this spine before it paints (a micro-module's
        -- tinted ground): the opening tilt puts it back where the spine
        -- leaves, as the shelf's own ground can be rebuilt but this can't.
        pcall(function()
            local g = self._ground
            if not (g and g:getWidth() == self.width and g:getHeight() == self.height) then
                if g then g:free() end
                g = Blitbuffer.new(self.width, self.height, bb:getType())
                self._ground = g
            end
            g:blitFrom(require("lib/bookshelf_clip_bb").real(bb), 0, 0, x, y, self.width, self.height)
        end)
    end
    -- A faded book is faded spine out too: what is behind the spine is
    -- copied now and mixed back over it once it has painted. Decided once a
    -- slot (invalidate() forgets it), not once a paint.
    if self._faded == nil then
        self._faded = SpineShelf.spineFaded(self.book) and true or false
    end
    local night = _nightMode()
    local deg = self:_leaning()
    if deg and self:_paintLeaned(bb, x, y, night, deg) then return end
    -- Upright now: nothing of a lean left on screen for the tilt to put back.
    self._under_at = nil
    -- A leaning book stands upright in the middle of its room (_standDx);
    -- the shelf it leaves in its slot shows, as in any gap. The lift gap is
    -- still filled from past its flush block (_liftFrom): for a book whose
    -- room starts its own block, that column is under the moved book, and
    -- fillLiftGap takes the one right of it instead, the strip it left
    -- (a left lean; drawn mirrored, a right one, the room on its right).
    -- Only lifted or tipping: a resting leaner whose leaned render failed
    -- is drawn upright in its slot, where its shadow column still is.
    local from_x = self:_liftFrom(x)
    if self.is_selected or self._tilt then x = x + self:_standDx() end
    local see = nil
    if self._faded and not self.is_bulk_selected then
        see = SeeThrough.take(bb, x, y, self.width, self.height)
    end
    local cached, key = self:_cachedRender(night)
    if not cached then
        -- Render straight to the target rather than showing nothing.
        self:_renderIntoAt(bb, x, y, night)
        if see then SeeThrough.put(see, bb, CoverProgress.FADE_STRENGTH) end
        SpineShelf.finishSlot(bb, x, y, self._paint_after, from_x)
        return
    end
    -- alphablit only when there is something to blend with: it is markedly
    -- dearer than a straight copy, and on a plain page the slot is opaque
    -- anyway so the two would give the same pixels.
    if SpineShelf.seeThrough() then
        bb:alphablitFrom(cached, x, y, 0, 0, self.width, self.height)
    else
        bb:blitFrom(cached, x, y, 0, 0, self.width, self.height)
    end
    if see then SeeThrough.put(see, bb, CoverProgress.FADE_STRENGTH) end
    SpineShelf.finishSlot(bb, x, y, _render_after[key], from_x)
end

function SpineBookSlot:invalidate()
    self._faded = nil
    -- The pixel cache is module-level and keyed by book; drop every render
    -- of this one (state variants included).
    SpineShelf.invalidateRender(self.book and self.book.filepath)
end

-- The per-instance buffers free() lets go of. One list for every slot: a
-- page turn frees a page of slots, and a table built per call was garbage
-- for each of them, leaning or not.
local SLOT_OWN_BUFFERS = { "_under", "_ground" }

function SpineBookSlot:free()
    -- Renders belong to the module cache and outlive the widget precisely
    -- so page turns can reuse them. What is owned per instance is what a
    -- leaning book keeps under it for its opening tilt (_keepUnder) and a
    -- spine's kept ground (keep_ground): both go with the widget.
    for _i, f in ipairs(SLOT_OWN_BUFFERS) do
        local g = rawget(self, f)
        if g then pcall(function() g:free() end) end
        self[f] = nil
    end
    self._under_at = nil
    self._lean_key, self._lean_key_bb = nil, nil
    self._lean_key_night, self._lean_key_deg = nil, nil
end

function SpineBookSlot:_renderInto(bb, night)
    self:_renderIntoAt(bb, 0, 0, night)
end

-- carvedTopEdge(h, aspect, no_top_edge) -> px: the page block a standing
-- spine of height h carves out of its top (0 for a tiny spine, or one whose
-- box lid is its depth). The one rule the painter, renderSpineFace and a
-- stack's lying books share.
function SpineShelf.carvedTopEdge(h, aspect, no_top_edge)
    if no_top_edge or not h or h < Screen:scaleBySize(60) then return 0 end
    return SpineLayout.topEdgeHeight(h, aspect or SpineLayout.DEFAULT_ASPECT,
                                     Screen:scaleBySize(5))
end

-- stackRoom(opts, i, side, cursor, lead, lead_pl, lead_pad, w) -> px: the
-- empty row beside entry i (a stack) on side "left" or "right", as rowWidget
-- lays it out: the gap to the next entry, less the ornament standing in its
-- middle (half the rest either side of it); at the row's start or end, the
-- margin there, or the pad beside a row-end piece. A turned book in the
-- stack reaches no further (lib/bookshelf_flat_stack's fitPose).
function SpineShelf.stackRoom(opts, i, side, cursor, lead, lead_pl, lead_pad, w)
    local entries, row = opts.plan.entries, opts.row
    local rowo = row and row.ornament
    local pad_o = math.max(opts.gap or 0, SpineShelf.plankUnit(opts.height))
    local function inGap(e)
        local g = e.gap_before or opts.gap or 0
        if e.ornament then return math.max(0, math.floor((g - e.ornament.w) / 2)) end
        return g
    end
    if side == "left" then
        if i > row.first then return inGap(entries[i]) end
        if lead_pl then return SpineShelf.ornPad(lead_pad, lead_pl) end
        if rowo and rowo.side == "left" then return SpineShelf.ornPad(pad_o, rowo) end
        return math.max(0, lead or 0)
    end
    if i < row.last and entries[i + 1] then return inGap(entries[i + 1]) end
    if rowo and rowo.side ~= "left" then return SpineShelf.ornPad(pad_o, rowo) end
    return math.max(0, (opts.width or 0) - (cursor + (w or 0)))
end

-- twistRoom(opts, i, side, room) -> px: the part of room (stackRoom's for
-- entry i, a stack, on side "left" or "right") its books may rest twisted in
-- (Untidy shelf: Stacks). Half of it, rounded down, where the
-- neighbour across that gap in the same row is a loose stack, which twists
-- into the gap from its side too, and no ornament stands in it: the two
-- shares never sum past the gap. Otherwise all of it: at a row's end there
-- is no neighbour, a spine or a box set laid flat does not twist, and with
-- an ornament in the gap stackRoom has split it already. The sides and the
-- gap's entry are stackRoom's (entries[i] on the left, entries[i + 1] on the
-- right), so the two can never disagree on which gap is which: a change to
-- stackRoom's frame carries this one with it.
function SpineShelf.twistRoom(opts, i, side, room)
    local entries, row = opts.plan.entries, opts.row
    local gap_e, nb
    if side == "left" then
        if i > row.first then gap_e, nb = entries[i], entries[i - 1] end
    elseif i < row.last then
        gap_e, nb = entries[i + 1], entries[i + 1]
    end
    -- A loose stack's pile is its .stack; a box set laid flat keeps its
    -- own in series_box and lies square.
    if gap_e and nb and nb.stack and not gap_e.ornament then
        return math.floor(room / 2)
    end
    return room
end

-- renderSpineTop(entry, night, opts) -> bb, owned | nil: the page block a
-- standing spine shows on top (carvedTopEdge rows: the boards' lip either
-- side, the paper's stripes between), from the same render renderSpineFace
-- cuts its face from. A stack's turned book shows it as its end (lib/
-- bookshelf_flat_stack_widget). Not owned, as renderSpineFace's view: good
-- until the next render. nil for a spine with no page block.
function SpineShelf.renderSpineTop(entry, night, opts)
    if not (entry and entry.w and entry.h and entry.w >= 1 and entry.h >= 1) then return nil end
    local edge = SpineShelf.carvedTopEdge(entry.h, entry.look and entry.look.aspect,
                                          entry.no_top_edge)
    if edge < 1 then return nil end
    local slot = SpineBookSlot:new{
        book = entry.book, entry = entry, width = entry.w, height = entry.h,
        show_author = opts and opts.show_author,
        is_bulk_selected = opts and opts.is_bulk_selected or nil,
    }
    local full = slot:_cachedRender(night)
    if not full then return nil end
    return full:viewport(0, 0, entry.w, edge), false
end

-- renderSpineFace(entry, night, opts) -> bb, owned: a book's standing spine
-- rendered at entry.w x entry.h as a SpineBookSlot paints it (same painter,
-- same render cache), cut to its front face, the rows below the page block
-- (SpineLayout.topEdgeHeight). A stack lays these down (lib/
-- bookshelf_flat_stack_widget). Not owned: a view into the cached render,
-- good until the next render; owned: the caller frees it. nil when it could
-- not render. opts.show_author as the row's; opts.is_bulk_selected puts the
-- bulk selection's mark on it.
function SpineShelf.renderSpineFace(entry, night, opts)
    if not (entry and entry.w and entry.h and entry.w >= 1 and entry.h >= 1) then return nil end
    local slot = SpineBookSlot:new{
        book = entry.book, entry = entry, width = entry.w, height = entry.h,
        show_author = opts and opts.show_author,
        is_bulk_selected = opts and opts.is_bulk_selected or nil,
    }
    -- The page block's height, as _renderIntoAt carves it.
    local edge = SpineShelf.carvedTopEdge(entry.h, entry.look and entry.look.aspect,
                                          entry.no_top_edge)
    local face_h = entry.h - edge
    if face_h < 1 then return nil end
    local full = slot:_cachedRender(night)
    if full then return full:viewport(0, edge, entry.w, face_h), false end
    -- No cache (a failed allocation there): render on its own and copy.
    local out
    pcall(function()
        local c = Blitbuffer.new(entry.w, entry.h, Blitbuffer.TYPE_BBRGB32)
        if not SpineShelf.seeThrough() then
            c:paintRectRGB32(0, 0, entry.w, entry.h, Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF))
        end
        slot:_renderInto(c, night)
        out = Blitbuffer.new(entry.w, face_h, c:getType())
        out:blitFrom(c, 0, 0, 0, edge, entry.w, face_h)
        c:free()
    end)
    if out then return out, true end
    return nil
end

function SpineBookSlot:_renderIntoAt(bb, x, y, night)
    local e = self.entry
    local spine_w = e.w
    local spine_h = math.min(e.h, self.height)
    -- Opening tilt (paintOpeningTilt's one-shot render, never cached): the
    -- book tips forward off the shelf. Face and top edge scale together
    -- from the module's one 2.5D model (see TILT_FACE_SCALE) -- the face
    -- foreshortens while the top edge opens up to thickness * sin of the
    -- tipped angle, its breadth coming from the spine's own width.
    local tilt = self._tilt
    local tilt_edge
    if tilt then
        local e0 = 0
        if spine_h >= Screen:scaleBySize(60) then
            e0 = math.floor(spine_h * 0.05)
            local e_min, e_max = Screen:scaleBySize(5), Screen:scaleBySize(14)
            if e0 < e_min then e0 = e_min end
            if e0 > e_max then e0 = e_max end
        end
        tilt_edge = math.max(Screen:scaleBySize(3),
                             math.floor(spine_w * SpineShelf.TILT_TOP_SIN))
        tilt_edge = math.min(tilt_edge, math.floor(spine_h * 0.35))
        local face = math.floor((spine_h - e0) * SpineShelf.TILT_FACE_SCALE)
        spine_h = math.max(Screen:scaleBySize(30), face + tilt_edge)
    end
    local top = y + self.height - spine_h

    -- Selected: the book is pulled up off the plank, the way a hand lifts
    -- it clear of the row -- with DAYLIGHT between its foot and the shelf
    -- (user ruling: the old fixed lift still overlapped the plank's top
    -- surface). The lift is the surface's height above the feet plus an
    -- air gap; a book too tall to have that headroom shrinks a few percent
    -- while held instead of staying overlapped.
    local lifted = false
    if self.is_selected or tilt then
        local pk = self.plank
        local clear = (pk and SpineShelf.plankLift(pk.b) or Screen:scaleBySize(18))
                      + Screen:scaleBySize(6)
        if tilt then
            -- The opening tilt CONTINUES the selection lift (user ruling):
            -- an unselected book jumps to the lifted height as it tips, a
            -- selected one rises a little further.
            clear = clear + Screen:scaleBySize(4)
        end
        -- The empty strip above this row -- the gap between shelves, or the
        -- pad under the chip bar for the first one. A book as tall as the
        -- shelf allows has no headroom inside its own slot, so it used to
        -- shrink while held; it rises into that strip instead, which is
        -- empty by construction and which the selection repaint already
        -- dirties (user ruling: "we can go into/overlap the padding for this
        -- selection effect"). Only a lift that STILL does not fit squashes.
        local head = self.lift_headroom or 0
        if spine_h > self.height + head - clear then
            spine_h = math.max(Screen:scaleBySize(40), self.height + head - clear)
        end
        top = y + self.height - spine_h - clear
        if top < y - head then top = y - head end
        lifted = true
    end

    -- ── The spine proper ────────────────────────────────────────────────
    local hairline = Screen:scaleBySize(1)
    if hairline < 1 then hairline = 1 end
    local skin = BookBinding.skin(e.binding)
    local look = e.look
    if skin then
        -- The title's rotated background uses this same ramp, without
        -- changing the cached cover colour shared with other views.
        look = { r = look.r, g = look.g, b = look.b, aspect = look.aspect, binding_skin = skin,
                 flat_ramp = look.flat_ramp }
    end
    -- Top edge: the sliver of page block you see looking at a real shelf.
    -- Cover boards (spine colour) run up the sides and past the paper by a
    -- lip; between them, fine vertical stripes alternate paper tones. Lives
    -- INSIDE the book's allotted height, so layout is untouched; tiny
    -- spines skip it.
    local edge_h = 0
    if tilt then
        -- Sized above with the face, from the same tip angles.
        edge_h = tilt_edge
    else
        -- (no_top_edge: a book standing in a spine-out series box, whose lid
        -- is the depth.)
        -- The spine-out book's depth into the shelf is its COVER WIDTH
        -- (height over aspect), foreshortened by the camera's pitch (see
        -- VIEW_SIN) -- not a fraction of its height, which made every spine
        -- show the same thin sliver regardless of the book behind it.
        edge_h = SpineShelf.carvedTopEdge(spine_h, e.look and e.look.aspect, e.no_top_edge)
    end
    -- Where the book landed in this render, for the tilt painter's shading
    -- pass (the face below the page block darkens as it tips away from the
    -- light; the block itself faces up and stays lit).
    self._render_spine_rect = { x = x, y = top, w = spine_w, h = spine_h,
                                edge = edge_h }
    local body_top = top + edge_h
    local body_h = spine_h - edge_h
    -- A spine-out series box paints its spines in two passes with the first
    -- cover between them: the body (marks = false), then the lettering
    -- (body = false), so the cover tints the spines without dimming what is
    -- written on them.
    if e.body ~= false then
        -- One pixel per column, copied down it (_fillDown) when it can be.
        local double = _doublable(bb, x, body_top, spine_w, body_h)
        for i = 0, spine_w - 1 do
            bb:paintRectRGB32(x + i, body_top, 1, double and 1 or body_h,
                              _tintColor(look, _rampF(i, spine_w, look), night))
        end
        if double then _fillDown(bb, x, body_top, spine_w, body_h) end
        _paintBorderRGB32(bb, x, body_top, spine_w, spine_h - edge_h, hairline,
                          skin and _tintColor(e.look, 0.8, night) or _boardColor(e.look, night))
    end
    if e.marks == false then return end
    -- The FOOT NICK -- a pixel square off each bottom corner, the softening
    -- where a book meets the shelf -- is not cut here. It takes the colour of
    -- the shelf directly BELOW the foot (maintainer's rule: "with or without
    -- the shadow on the shelf ... a softer very slightly rounded look that
    -- feels more like a real book"), and this cached render has no shelf in
    -- it to copy. Nor is the space a lifted book leaves on the plank painted
    -- here. Both are finished from the destination at paint time
    -- (SpineShelf.finishSlot); the render only records where they are,
    -- relative to its own origin. The feet are recorded for EVERY spine,
    -- standing or lifted; the gap only for a lifted one.
    local foot = body_top + body_h
    local gap = nil
    if lifted and self.plank then
        local span = (y + self.height) - foot
        if span > 0 then
            gap = { dx = 0, dy = foot - y, w = spine_w, h = span }
        end
    end
    self._paint_after = {
        gap  = gap,
        feet = { dx = 0, dy = foot - y, w = spine_w, n = hairline },
    }
    if edge_h > 0 then
        -- ONE pixel above the paper. Given to the pixel by the maintainer,
        -- for a book eight thick:
        --
        --     0 1 0 0 0 0 1 0
        --     1 1 2 2 2 2 1 1
        --
        -- 1 board, 2 pages, 0 the shadow behind. So: the boards rise a single
        -- row above the paper; in that row only each board's INNER pixel is
        -- drawn, its outer one left to the shadow, which is the nick; and the
        -- span between the boards up there is shadow too, not paper and not a
        -- filled hollow. A fraction of the edge was wrong twice over -- it
        -- grew with the book's thickness, so a fat book wore ears.
        local lip     = hairline
        if skin then lip = 0 end
        local board_w = skin and hairline or math.max(2, math.min(Screen:scaleBySize(3),
                                             math.floor(spine_w * 0.1)))
        local function tone(v)
            if night then v = 255 - v end
            return Blitbuffer.ColorRGB32(v, v, v, 0xFF)
        end
        local sx0 = x + board_w
        local sw_edge = spine_w - 2 * board_w
        local sy0 = top + lip
        local sh_edge = edge_h - lip
        if sw_edge > 2 and sh_edge > 1 then
            -- Stripe pitch and tones sized for e-ink: 1px alternation at
            -- 300dpi dithers into a wash (user report), so the stripes are
            -- DPI-scaled and the tones far enough apart to survive 16 greys.
            -- Fine page LINES on paper. Tighter than the comb-fix pass, with
            -- widths that VARY per line (1px up to the pitch) so the block
            -- reads as pressed paper rather than a printed pattern.
            local sp = math.max(2, math.floor(Screen:scaleBySize(1.4)))
            bb:paintRectRGB32(sx0, sy0, sw_edge, sh_edge, tone(skin and skin.paper or 0xF0))
            for cx = sx0 + 1, sx0 + sw_edge - 1, sp + 1 do
                local lw = 1 + ((cx * 73 + 41) % sp)
                lw = math.min(lw, sx0 + sw_edge - cx)
                bb:paintRectRGB32(cx, sy0, lw, sh_edge, tone(skin and skin.page_line or 0xA8))
            end
        end
        -- The boards, rising the lip above the paper, in the board shade --
        -- each with its top OUTER corner left unpainted, which is the nick
        -- that makes the tips read as curving outward rather than as square
        -- ends.
        --
        -- Cut by OMISSION, not by painting over afterwards. That is what the
        -- old cut did and it could never work: the board went down first, so
        -- on a plain page the corner was repainted white (fine) and over a
        -- ground the cut "painted nothing" -- leaving the board's own pixels
        -- exactly where the hole was supposed to be, which is why the nick
        -- vanished the moment any ground was set (maintainer: "there's no
        -- corner nick still ... at the top ends of the boards").
        --
        -- Omission is right in both modes for the same reason the foot
        -- corners are: over a ground the slot buffer is calloc'd and starts
        -- transparent, so an unpainted pixel shows whatever is behind; with
        -- no ground the buffer was pre-filled with page white, so it shows
        -- the page. Either way the corner is the thing behind the book.
        local bc = skin and _tintColor(e.look, 0.8, night) or _boardColor(e.look, night)
        local rx = x + spine_w - board_w
        -- Row two down: both boards, full width, beside the paper.
        bb:paintRectRGB32(x,  top + lip, board_w, edge_h - lip, bc)
        bb:paintRectRGB32(rx, top + lip, board_w, edge_h - lip, bc)
        -- Row one: each board's inner pixel, and NOTHING else. The 0s in the
        -- diagram are the shadow behind the head, and they get it by being
        -- left alone -- the recess ramp now runs one row further down, over
        -- exactly this row, so the gradient already above the book continues
        -- into the nick and the span between the boards (see place() in the
        -- recess painter). Painting a flat tone here instead was far too dark
        -- and did not match that gradient (maintainer).
        local nick = hairline
        if lip > 0 and board_w > nick then
            bb:paintRectRGB32(x + nick, top, board_w - nick, lip, bc)
            bb:paintRectRGB32(rx,       top, board_w - nick, lip, bc)
        end
        -- The joint: where the boards meet the spine they are thicker than
        -- along their length, so the page block's bottom inside corners take
        -- a pixel of board. One pixel each side is enough to read as the
        -- binding turning in rather than as paper meeting a clean edge.
        if not skin and sw_edge > 2 and sh_edge > 1 then
            local jy = sy0 + sh_edge - hairline
            bb:paintRectRGB32(sx0, jy, hairline, hairline, bc)
            bb:paintRectRGB32(sx0 + sw_edge - hairline, jy, hairline, hairline, bc)
        end
    end
    local pad = Space.px(3)
    local cur_top = body_top + pad
    local bottom = top + spine_h - pad

    -- Status glyph (reading / finished / on hold), level, at the head.
    local glyph = _statusGlyph(self.book)
    -- Lettering is sized from the spine as it was before Spine text
    -- thickened it (textThicken), and titleFaceSize then scales the title
    -- once: from the thickened width it would grow twice, and the marks
    -- with it.
    local thick = SpineShelf.textThicken(SpineShelf.spineTextScale())
    local w_dp = (e.w_dp or 20) / thick
    local txt_ref_w_dp = e.ref_w_dp and (e.ref_w_dp / thick) or nil
    if glyph then
        local gsize = _glyphSizeDp(w_dp, txt_ref_w_dp, GLYPH_STATUS)
        local face = BFont:getFace("symbols", gsize)
        -- A cloud (not on the device) is drawn as the favourite is here.
        local used = _paintLevelText(bb, x, cur_top, spine_w, glyph, face, night)
        if used > 0 then cur_top = cur_top + used + math.floor(pad / 2) end
    end
    -- Favourite star under it (face-out favourites show the cover instead).
    -- Shown unless switched off for spine shelves; it never followed the
    -- covers switch here.
    if e.favourite and not e.face_out
            and Marks.explicit("favorite", "spines") ~= false then
        local gsize = _glyphSizeDp(w_dp, txt_ref_w_dp, GLYPH_FAV)
        local face = BFont:getFace("symbols", gsize)
        -- The favourite icon the reader chose (heart unless set to star),
        -- as the cover grid and list draw it; this was always the star.
        local fav_glyph = CoverProgress.favoriteIcon() == "star"
            and CoverProgress.FAV_GLYPH_STAR or CoverProgress.FAV_GLYPH_HEART
        local used = _paintLevelText(bb, x, cur_top, spine_w,
                                     fav_glyph, face, night)
        if used > 0 then cur_top = cur_top + used + math.floor(pad / 2) end
    end
    -- Downloaded tick under them: a book on the device (a MangaDex chapter or
    -- volume, an OPDS download), as the cover grid marks it. A face-out
    -- wears the cover's own.
    if not e.face_out and DownloadedMark.wanted(self.book) then
        local gsize = _glyphSizeDp(w_dp, txt_ref_w_dp, GLYPH_FAV)
        local face = BFont:getFace("symbols", gsize)
        local used = _paintLevelText(bb, x, cur_top, spine_w,
                                     CoverProgress.GLYPH_DOWNLOADED, face, night)
        if used > 0 then cur_top = cur_top + used + math.floor(pad / 2) end
    end

    -- Series number at the foot, level, encyclopedia style: measured, then
    -- anchored so the text BOTTOM sits one pad above the spine's foot --
    -- the reserve arithmetic this replaces drifted with font size and let
    -- the number float above the base.
    if self.show_series and e.series_num and Marks.shown("series_num", "spines") then
        local ssize = math.max(7, math.min(13, math.floor(w_dp * 0.45)))
        local face = BFont:getFace(BFont.getUIFontFace() or "cfont", ssize)
        pcall(function()
            local tw = TextWidget:new{
                text = e.series_num, face = face,
                fgcolor = _textColor(night),
                max_width = spine_w, padding = 0,
            }
            local sz = tw:getSize()
            if sz.w >= 1 and sz.h >= 1 and sz.h < spine_h / 2 then
                local sy = top + spine_h - pad - sz.h
                tw:paintTo(bb, x + math.floor((spine_w - sz.w) / 2), sy)
                bottom = sy - math.floor(pad / 2)
            end
            tw:free()
        end)
    end

    -- Title, rotated, in whatever run is left. The face scales with spine
    -- width but caps at the size an AVERAGE book (unknown page count) gets
    -- on this shelf: a 1000-page spine grew its title far past its
    -- neighbours and truncated harder for it (bigger glyphs, same run).
    -- Thin spines still shrink below the cap as before.
    -- A lying book (Lay flat: flat_ramp): its title runs across the screen,
    -- so the run's ends are its left and right; a little room there keeps
    -- the lettering off the book's ends (maintainer).
    if e.look and e.look.flat_ramp then
        local lp = math.max(1, Screen:scaleBySize(2))
        cur_top, bottom = cur_top + lp, bottom - lp
    end
    local run = bottom - cur_top
    if run > 0 and e.label and e.label ~= "" then
        local tsize = SpineShelf.titleFaceSize(w_dp, txt_ref_w_dp)
        local author = (self.show_author ~= false) and e.author or nil
        _paintRotatedTitle(bb, x, cur_top, run, spine_w, e.label, tsize,
                           look, night, author, hairline)
    end

    -- Bulk selection: the cover grid's corner flag at FULL spine width,
    -- anchored to the FACE -- the top of the spine proper, below the page
    -- block and board tips (user rulings, two rounds). No invert: a
    -- negative colour always looks wrong on a colour panel (green flips
    -- to a plausible mauve), and at full width the flag alone is
    -- unmissable on any spine.
    if self.is_bulk_selected then
        pcall(function()
            -- Sized from an AVERAGE book (e.ref_w_dp, the reference the title
            -- face caps at too), so every spine wears the same badge: the
            -- circle sits centred on the spine, and the triangle behind it
            -- is cut off at the spine's edges on thin books, as if it wrapped
            -- round the side (user ruling). Sizing from the spine's own width
            -- shrank the badge to a speck on a novella and hugged the corner
            -- on everything else -- a cover-grid look, where a frame around
            -- the cover keeps the circle off the edges.
            local fy    = body_top
            local ref_w = Screen:scaleBySize(e.ref_w_dp or 22)
            local pad   = math.max(1, Screen:scaleBySize(1))
            local r     = math.max(2, math.floor(ref_w * 0.28))
            r = math.min(r, math.max(2, math.floor((spine_w - 2) / 2)))
            local cx, cy = x + math.floor(spine_w / 2), fy + pad + r
            -- Leg long enough that the centred circle clears the diagonal
            -- (distance to it >= r), then cropped to the spine's width and
            -- the face's height.
            local leg   = math.max(ref_w,
                              math.floor(spine_w / 2 + pad + 2.414 * r) + 2)
            local max_h = (top + spine_h) - fy
            for i = 0, math.min(leg, max_h) - 1 do
                local run = math.min(leg - i, spine_w)
                if run > 0 then
                    bb:paintRect(x, fy + i, run, 1, Blitbuffer.COLOR_BLACK)
                end
            end
            bb:paintCircle(cx, cy, r, Blitbuffer.COLOR_WHITE)
            bb:paintCircle(cx, cy, math.max(1, math.floor(r * 0.5)),
                           Blitbuffer.COLOR_BLACK)
        end)
    end
end

-- A lifted face-out's shadow on the plank: transparent except for the
-- darker patch, so the plank's own shading shows around it. The patch
-- darkens the SAME banded tones the plank paints at those rows (via the
-- shared plankBandT), so it matches the shadow under a lifted spine.
local LiftShadow = Widget:extend{}

function LiftShadow:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local w, h = self.dimen.w, self.dimen.h
    local ins = Screen:scaleBySize(2)
    if self.plank then
        -- The same fill a lifted spine gets (SpineShelf.fillLiftGap), over
        -- exactly the space the lift opened: one gesture, one shadow. It
        -- replaced a solid box over a wallpaper and a banded plank shadow on
        -- a plain page, the same two looks the spine had.
        local lift_h = math.floor(tonumber(self.shadow_h) or 0)
        if lift_h <= 0 or lift_h > h then lift_h = h end
        SpineShelf.fillLiftGap(bb, x, y, w, lift_h)
        return
    end
    local air = math.max(2, Screen:scaleBySize(1))
    local sh = math.min(self.shadow_h or 0, h - air)
    if sh < 1 then return end
    if SpineShelf.activePlankDesign() then
        -- Over a pack's plank design: darken it by what the computed shade
        -- takes off the plank (x0.35), so the shadow falls on the design.
        SpineShelf.shadeDesign(bb, x + ins, y + air, math.max(1, w - 2 * ins), sh, 0.65)
        return
    end
    bb:paintRectRGB32(x + ins, y + air, math.max(1, w - 2 * ins), sh,
                      _plankShade(0.35))
end

-- ── Face-out page block ─────────────────────────────────────────────────────
-- The book's top edge above a face-out cover: fine vertical page stripes,
-- with the cover board as a border on the LEFT edge and across the TOP (the
-- back board seen edge-on). Its height is the book's thickness -- the same
-- page-count width its spine would have had. Replaces the cover tile's drop
-- shadow, which read as floating rather than shelved.
local FaceOutTopBlock = Widget:extend{}

function FaceOutTopBlock:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local w, h = self.dimen.w, self.dimen.h
    if w < 6 or h < 3 then return end
    -- The block fades with the cover it sits on: one book, one fade.
    local see = nil
    local ok_f, faded = pcall(function() return self.cover and self.cover:isFaded() end)
    if ok_f and faded then see = SeeThrough.take(bb, x, y, w, h) end
    local night = _nightMode()
    local skin = BookBinding.skin(self.binding)
    local board = skin and math.max(1, Screen:scaleBySize(1)) or math.max(2, math.min(Screen:scaleBySize(3),
                                       math.floor(h * 0.3)))
    local function tone(v)
        if night then v = 255 - v end
        return Blitbuffer.ColorRGB32(v, v, v, 0xFF)
    end
    -- Pages first, boards left / top / a thin sliver right, so the block
    -- reads as pages BETWEEN the cover boards like a spine top does. The
    -- stripes run HORIZONTALLY here: a face-out book's pages stack front to
    -- back, so their edges read as lines parallel to the cover's top.
    local rb = math.max(1, math.floor(board / 2))
    -- A book bound on the right (manga, lib/bookshelf_manga) has its board
    -- there: the whole block mirrors, sliver on the left.
    local rtl = self.rtl and true or false
    local sx0, sy0 = rtl and (x + rb) or (x + board), y + board
    local sw, sh = w - board - rb, h - board
    if sw > 2 and sh > 1 then
        local sp = math.max(2, math.floor(Screen:scaleBySize(1.4)))
        bb:paintRectRGB32(sx0, sy0, sw, sh, tone(skin and skin.paper or 0xF0))
        for cy = sy0 + 1, sy0 + sh - 1, sp + 1 do
            local lh = 1 + ((cy * 73 + 41) % sp)
            lh = math.min(lh, sy0 + sh - cy)
            bb:paintRectRGB32(sx0, cy, sw, lh, tone(skin and skin.page_line or 0xA8))
        end
    end
    local fill = skin and _tintColor(self.look, 0.8, night) or _boardColor(self.look, night)
    -- The TOP-LEFT corner pixel comes off, the same chamfer the spine feet get
    -- where they meet the plank. The left only: this block was briefly notched
    -- at both ends, and the right one read wrong, because the right side is
    -- the board standing slightly PROUD of the page edges it wraps -- a cut
    -- there takes the corner off the wrong thing (user ruling, reversing the
    -- earlier both-ends one).
    local ch = skin and 0 or math.max(2, Screen:scaleBySize(1))
    if rtl then
        bb:paintRectRGB32(x + w - board, y + ch, board, h - ch, fill) -- right board
        bb:paintRectRGB32(x, y, w - ch, board, fill)                  -- top board, notched at the right
        bb:paintRectRGB32(x, y + board, rb, h - board, fill)          -- left sliver
    else
        bb:paintRectRGB32(x, y + ch, board, h - ch, fill)     -- left board, below the chamfer
        bb:paintRectRGB32(x + ch, y, w - ch, board, fill)     -- top board, notched at the left
        bb:paintRectRGB32(x + w - rb, y + board, rb, h - board, fill)  -- right sliver
    end
    if see then SeeThrough.put(see, bb, CoverProgress.FADE_STRENGTH) end
end

-- ── Face-out foot nicks ─────────────────────────────────────────────────────
-- The standing cover's bottom corners come off in plank shade, the same
-- softening the spine feet get where they meet the plank. Overlaid on the
-- cover tile (it owns its own paint). It IS painted for a lifted book too --
-- this header once said rowWidget skipped it -- and a lifted book's corners
-- come off into the shelf its lift gap is filled from (see the end).
local FaceOutFeet = Widget:extend{}

function FaceOutFeet:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local w, h = self.dimen.w, self.dimen.h
    local hl = Screen:scaleBySize(1)
    if hl < 1 then hl = 1 end
    -- CONTACT SHADOW, straight across the cover's width (user spec).
    --
    -- The recess's occlusion runs down the gaps on either side of a face-out
    -- and then has nothing to join across the cover's own width, so it broke
    -- off at both edges and the cover sat on a fully lit board looking like
    -- it was floating. A spine does not show this: it ends in its own dark
    -- board edge, which reads as the join whether or not anything is painted
    -- under it. A cover ends in artwork, frequently white.
    --
    -- Runs from the cover's foot forward by one INSET, which is exactly where
    -- the neighbouring spines' feet are, so the band meets the gap columns at
    -- the same row and the shadow reads as one continuous thing across the
    -- run. Darkest at the cover and easing to the board's own tone at the
    -- front, which is the whole of the ambient occlusion principle: the
    -- shadow is deepest where the two surfaces meet.
    local pk = self.plank
    -- With the shadow masks on they draw this line, matched to the spines';
    -- this strip repaints the board's colour and would wipe it out.
    local masks = SpineShelf.shadowsEnabled() and SpineShelf.shadowAssets()
    if pk and not self.lifted and not masks then
        local inset = math.floor(tonumber(pk.inset) or 0)
        -- Cover foot to the plank's front edge, and from there back one inset
        -- to where the neighbouring SPINES stand. That second line is where
        -- the band has to stop: past it the board is lit in front of every
        -- book, face-out or not, and a strip running on to the lip would be
        -- the only dark thing on the row's front edge.
        local lip  = math.floor(tonumber(pk.lip) or (2 * inset))
        local rows = lip - inset
        if rows > 0 then
            local surf_h   = SpineShelf.plankSurfaceOf(pk)
            -- The plank indexed its bands from its OWN front edge, so this
            -- has to as well. Deriving it from the cover's foot plus an inset
            -- put it a whole inset out, and the strip ended BRIGHTER than the
            -- board it was supposed to be shading.
            local surf_top = y + h + lip - surf_h
            local base     = SpineShelf.PLANK_CONTACT_SHADE
            -- Over a pack's plank design the strip DARKENS it by the same
            -- amount instead of repainting plank colour, so the cover keeps
            -- its contact shadow and the design shows through it.
            local design   = SpineShelf.activePlankDesign()
            for i = 0, rows - 1 do
                local yy  = y + h + i
                -- i+1 over rows, so the last row is already back at the
                -- board's own tone and there is no step where it ends.
                local t   = (i + 1) / rows
                local mul = base + (1 - base) * t
                if design then
                    SpineShelf.shadeDesign(bb, x, yy, w, 1, 1 - mul)
                else
                    bb:paintRectRGB32(x, yy, w, 1,
                                      _plankRowAt(yy - surf_top, surf_h, mul))
                end
            end
        end
    end
    if self.lifted then
        -- A LIFTED face-out's corners come off into the shelf the gap below it
        -- is filled from (the column just left of it, which face_gap makes
        -- shelf) -- not into a computed "behind" colour, which was page white
        -- on a plain page. That was the report: a 2x2 of 255 at each bottom
        -- corner of a lifted cover, hl being scaleBySize(1), on a shelf of 50
        -- all round. Painted here, after the cover, because the card itself
        -- is square and never cuts its corners.
        SpineShelf.fillLiftGap(bb, x, y + h - hl, hl, hl, x - 1)
        SpineShelf.fillLiftGap(bb, x + w - hl, y + h - hl, hl, hl, x - 1)
    else
        -- Standing: the corners ROUND into the shelf directly below the
        -- cover -- the contact shade whichever painter drew it (the band
        -- above, or the mask shadows' line), over a design or not -- with the
        -- border following the curve, so the cover inside rounds too
        -- (maintainer). Radius two hairlines; the card's border is one.
        RoundCorner.apply(bb, x, y + h, w, 2 * hl, hl)
    end
end

-- ── Shelf-edge section badges ───────────────────────────────────────────────
-- The bookshop cue for a flattened group's run: an acrylic-style badge --
-- dark, white text, the ribbon folder style's own colours so one setting
-- drives both -- hooked over the front of the plank under the run (user
-- spec). Full label, never truncated, unless it would outgrow the run of
-- spines above it; centred under the run. One badge per run PER ROW, so a
-- run that wraps keeps its name in view on every shelf it crosses.
local ShelfBadges = Widget:extend{}

-- Every badge last drawn on screen: span -> its ShelfBadges (keyed weakly;
-- the span's _rect is where, its _seq when). A module in the layout editor
-- reports the ones it drew past its cell in a paint (badgeRectsSince), which
-- the editor keeps clear of its fade and its outline.
SpineShelf._screen_badges = setmetatable({}, { __mode = "k" })


-- badgeSeq() -> a counter that moves each time a badge is drawn on screen;
-- badgeRectsSince(seq, x, y, w, h) -> the badges drawn since then touching
-- that rect. What a module drew past its cell in ONE paint, not every badge
-- still remembered: a heading hidden since was still kept clear of the
-- layout editor's fade.
function SpineShelf.badgeSeq() return SpineShelf._badge_seq or 0 end
function SpineShelf.badgeRectsSince(seq, x, y, w, h)
    local out = {}
    for span in pairs(SpineShelf._screen_badges) do
        local r = span._rect
        if r and (span._seq or 0) > seq
                and r.x < x + w and r.x + r.w > x and r.y < y + h and r.y + r.h > y then
            out[#out + 1] = r
        end
    end
    return out
end


-- A badge hangs BELOW its plank by design, and by more than the inter-row
-- gap once the label is large (a high DPI, a tall UI font). Painted in row
-- order it loses: the next row's books paint over it, and on the last row the
-- footer does. So in deferred mode the badge only RECORDS where it would
-- draw, and SpineShelf.badgeOverlay -- which the shelf paints last of all --
-- does the drawing. The space it hangs into is empty in every case that
-- matters: books never descend below their own plank, not even lifted.
function ShelfBadges:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    if self.deferred then return end
    self:drawAt(bb, x, y)
end

-- Paint at the position the last paintTo recorded. No-op until the row has
-- been painted once and the position is known.
function ShelfBadges:paintDeferred(bb)
    if not (self.dimen and self.dimen.x and self.dimen.y) then return end
    self:drawAt(bb, self.dimen.x, self.dimen.y)
end

-- fitNameAndSuffix(name, suffix, face, max_w) -> text: name .. suffix when
-- it fits in max_w px, else the name cut short with an ellipsis and the
-- suffix whole ("Allan Quat\xE2\x80\xA6 \xC2\xB7 4"): a laid-flat series' count is what its
-- badge must keep. Remembered per name, suffix, face and width.
local _fit_memo, _fit_n = {}, 0
function SpineShelf.fitNameAndSuffix(name, suffix, face, max_w)
    local key = table.concat({ name, suffix, tostring(face and face.orig_size or face),
                               tostring(face and face.orig_font), max_w }, "\0")
    local hit = _fit_memo[key]
    if hit then return hit end
    local function width(t)
        local tw = TextWidget:new{ text = t, face = face, padding = 0 }
        local w = tw:getSize().w
        tw:free()
        return w
    end
    local out = name .. suffix
    if width(out) > max_w then
        -- Whole characters off the end (UTF-8 lead bytes start each one).
        local starts = {}
        for i = 1, #name do
            local c = name:byte(i)
            if c < 0x80 or c >= 0xC0 then starts[#starts + 1] = i end
        end
        local lo, hi, best = 1, #starts - 1, nil
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            local cut = name:sub(1, starts[mid + 1] - 1):gsub("%s+$", "")
            local t = cut .. "\xE2\x80\xA6" .. suffix
            if width(t) <= max_w then best, lo = t, mid + 1 else hi = mid - 1 end
        end
        out = best or suffix:gsub("^%s+", "")
    end
    if _fit_n > 200 then _fit_memo, _fit_n = {}, 0 end
    _fit_memo[key], _fit_n = out, _fit_n + 1
    return out
end

-- screenAligned(bb, screen_bb) -> true when bb is the screen's buffer or an
-- offscreen one the size of it. The shelf composes a page offscreen (a turn,
-- the next page made ahead) at the screen's own coordinates, then copies it
-- over, so what lands there lands at the same place on screen.
function SpineShelf.screenAligned(bb, screen_bb)
    if not (bb and screen_bb) then return false end
    if rawequal(bb, screen_bb) then return true end
    local ok, same = pcall(function()
        return bb:getWidth() == screen_bb:getWidth()
           and bb:getHeight() == screen_bb:getHeight()
    end)
    return ok and same or false
end

function ShelfBadges:drawAt(bb, x, y)
    local h = self.dimen.h
    local ok_sd, StackDisplay = pcall(require, "lib/bookshelf_stack_display")
    if not (ok_sd and StackDisplay and StackDisplay.ribbonColors) then return end
    local fill, fg = StackDisplay.ribbonColors()
    local pad_x = Space.px(5)
    local pad_y = Space.px(2)
    -- Sized from the TEXT, not the plank: the plank zone alone is too
    -- shallow for a legible label on dense shelves, and a real acrylic
    -- badge covers the books' feet anyway -- it hangs in FRONT of them.
    -- 14pt base, scaled by the same "Stack and folder labels" size
    -- setting the folder cards use -- the badge names sections the way
    -- their labels name stacks (user ruling).
    local scale = 100
    pcall(function()
        local BookshelfSettings = require("lib/bookshelf_settings_store")
        scale = BookshelfSettings.read("stack_label_font_scale", 100) or 100
    end)
    local face = BFont:getFace(BFont.getUIFontFace() or "cfont",
                               math.max(8, math.floor(14 * scale / 100 + 0.5)))
    local spans = self.spans or {}
    for _i, s in ipairs(spans) do
        if s.label and s.label ~= "" then
            pcall(function()
                -- A thin section's badge may stick out past its spines --
                -- real shelf badges do -- by up to 30dp, but never into
                -- the NEXT section's badge (left-aligned, so the next
                -- span's x is the wall).
                local nxt = spans[_i + 1]
                local wall = (nxt and nxt.x or (self.dimen.w
                              - SpineShelf.endMargin(h))) - s.x
                              - Space.px(2)
                local allow = math.max(s.w,
                    math.min(wall, s.w + Screen:scaleBySize(30)))
                -- Below ~9 characters of room the badge is pure noise
                -- ("T…"): skip it. Back-to-back single-book sections on a
                -- dense authors shelf fall out naturally; anything with a
                -- run, a face-out or breathing room keeps its name.
                if allow < Screen:scaleBySize(55) then return end
                local max_w = math.max(8, allow - 2 * pad_x)
                local text = s.label
                if s.suffix and s.name then
                    text = SpineShelf.fitNameAndSuffix(s.name, s.suffix, face, max_w)
                end
                local tw = TextWidget:new{
                    text      = text,
                    face      = face,
                    fgcolor   = fg,
                    max_width = max_w,
                    padding   = 0,
                }
                local sz = tw:getSize()
                if sz.w > 0 and sz.h > 0 then
                    local badge_h = sz.h + 2 * pad_y
                    local bw = math.min(allow, sz.w + 2 * pad_x)
                    -- Left edge flush with the run's first spine (user
                    -- ruling) -- the way a shop's badge marks where the
                    -- section STARTS, not its middle.
                    local bx = x + s.x
                    -- Hooked over the shelf lip: the top edge sits a couple
                    -- of pixels above the plank's FRONT FACE (user ruling),
                    -- the body hanging down over it -- overhanging the row
                    -- bottom into the inter-row gap when the face is
                    -- shallower than the label.
                    local fh = SpineShelf.plankFace(h)
                    local by = y + h - fh - 2
                    -- Through the RGB32-aware dispatch: plain
                    -- paintRoundedRect fills with getColor8(), so a chosen
                    -- Folder overlay colour came out as its grey (issue 525).
                    CoverProgress.paintRoundedRect(bb, bx, by, bw, badge_h, fill,
                                                   Screen:scaleBySize(2))
                    -- Where it stands ON SCREEN, for a tap (BadgeOverlay).
                    -- The page is mostly composed offscreen and copied
                    -- across, so any buffer standing in for the screen
                    -- counts; drawn only there, a tap found no badge.
                    if SpineShelf.screenAligned(bb, Screen.bb) then
                        s._rect = { x = bx, y = by, w = bw, h = badge_h }
                    end
                    -- What the layout editor keeps clear: this paint's.
                    if rawequal(bb, Screen.bb) then
                        SpineShelf._screen_badges[s] = self
                        SpineShelf._badge_seq = (SpineShelf._badge_seq or 0) + 1
                        s._seq = SpineShelf._badge_seq
                    end
                    tw:paintTo(bb, bx + math.floor((bw - sz.w) / 2),
                               by + pad_y)
                end
                tw:free()
            end)
        end
    end
end

-- badgeOverlay(get_badges, w, h) -> a full-screen widget that paints every
-- row's section badges after everything else. `get_badges` is called at paint
-- time rather than a list being captured, so an in-place shelf swap (which
-- replaces the row widgets without rebuilding the window) cannot leave the
-- overlay painting badges that belong to rows that are gone.
--
-- It also takes a tap on a badge whose run is a shelf of shelves' sub-shelf
-- (the records carry shelf_subshelf): `on_tap(id)` opens that shelf, the way
-- its tile does in the other views, and a long-press, `on_hold(id)`, edits it
-- -- a spine shelf of shelves has no tiles to long-press. Any other gesture
-- is left alone.
local BadgeOverlay = InputContainer:extend{}

function BadgeOverlay:init()
    self.ges_events = {}
    if self.on_tap or self.on_series_tap then
        self.ges_events.Tap = { GestureRange:new{ ges = "tap", range = self.dimen } }
    end
    if self.on_hold or self.on_series_hold then
        self.ges_events.Hold = { GestureRange:new{ ges = "hold", range = self.dimen } }
    end
end

-- itemAt(pos) -> the item of the badge under `pos` that answers a touch (a
-- sub-shelf, or a series laid flat), or nil.
function BadgeOverlay:itemAt(pos)
    local list = self.get_badges and self.get_badges() or nil
    if not (pos and list) then return nil end
    for i = 1, #list do
        for _j, sp in ipairs((list[i] and list[i].spans) or {}) do
            local r, it = sp._rect, sp.item
            if r and it and (it.shelf_subshelf or it._series_box)
                    and pos.x >= r.x and pos.x < r.x + r.w
                    and pos.y >= r.y and pos.y < r.y + r.h then
                return it
            end
        end
    end
    return nil
end

-- subShelfAt(pos) -> the sub-shelf id of the badge under `pos`, or nil.
function BadgeOverlay:subShelfAt(pos)
    local it = self:itemAt(pos)
    return it and it.shelf_subshelf or nil
end

-- A sub-shelf's badge opens (holds) that shelf; a laid-flat series' badge
-- opens the series (or its menu), as a tap on a box does.
function BadgeOverlay:_answer(ges, shelf_cb, series_cb)
    local it = self:itemAt(ges and ges.pos)
    if not it then return false end
    if it.shelf_subshelf then
        if not shelf_cb then return false end
        shelf_cb(it.shelf_subshelf)
        return true
    end
    if not series_cb then return false end
    series_cb(it)
    return true
end

function BadgeOverlay:onTap(_args, ges)
    return self:_answer(ges, self.on_tap, self.on_series_tap)
end

function BadgeOverlay:onHold(_args, ges)
    return self:_answer(ges, self.on_hold, self.on_series_hold)
end

function BadgeOverlay:paintTo(bb, _x, _y)
    local list = self.get_badges and self.get_badges() or nil
    if not list then return end
    for i = 1, #list do
        local b = list[i]
        if b and b.paintDeferred then b:paintDeferred(bb) end
    end
end

function SpineShelf.badgeOverlay(get_badges, w, h, on_tap, on_hold, on_series_tap, on_series_hold)
    return BadgeOverlay:new{
        dimen      = Geom:new{ x = 0, y = 0, w = w, h = h },
        get_badges = get_badges,
        on_tap     = on_tap,
        on_hold    = on_hold,
        on_series_tap  = on_series_tap,
        on_series_hold = on_series_hold,
    }
end

-- ── The shelf plank ─────────────────────────────────────────────────────────

local ShelfPlank = Widget:extend{}

-- endMargin(row_h) -> exposed plank at EACH end of a row, px. Books never
-- reach the shelf's ends; the visible margins are what make the plank read
-- as a piece of furniture rather than a stripe (user ruling, promoted from
-- a happy accident on partial rows).
function SpineShelf.endMargin(row_h)
    return SpineShelf.plankUnit(row_h)
end

-- plankUnit(row_h) -> the plank's edge unit in px: roughly one page-block
-- height, derived from the row like the slots derive theirs.
function SpineShelf.plankUnit(row_h)
    local b = math.floor((row_h or 0) * 0.02)
    local bmin, bmax = Screen:scaleBySize(4), Screen:scaleBySize(9)
    if b < bmin then b = bmin end
    if b > bmax then b = bmax end
    return b
end

-- plankFace(row_h) -> the plank's FRONT FACE height in px. 1.4 units: under
-- the shelf's 12-degree view a vertical face barely foreshortens, so this is
-- the plank's thickness against the books -- and at one unit it read as a
-- thin board (~13mm on a 130mm-deep book, where a real shelf is 18-20mm).
-- Books stand on the surface above it, so the stand height, the badges'
-- hang point and the shading bands all derive from this one number.
function SpineShelf.plankFace(row_h)
    return math.max(1, math.floor(SpineShelf.plankUnit(row_h) * 1.4))
end

-- badgeDrop(row_h) -> px a row's section badge hangs BELOW the row.
--
-- ShelfBadges paints the badge at y + h - plankFace(h) - 2, text_h + 2*pad_y
-- tall (see ShelfBadges:drawAt; the face and paddings here must stay those),
-- so it overhangs the plank by that height less the face and the 2px it
-- starts above the face's foot. The layout keeps at least this much after the
-- last row, or the badge sits on the footer panel: the fixed PAD used to
-- clear it by luck, and the balanced gap split trimmed the last gap under it
-- (maintainer: "at least 1px separation"). The text height is measured once
-- per face size, since it depends on the font, not on the row.
-- A face's text height, measured once per size.
function SpineShelf.textHeight(size)
    SpineShelf._badge_text_h = SpineShelf._badge_text_h or {}
    -- Per font as well as per size: the reader can change the UI font
    -- mid-session, and titleFitSize trusts this to say what fits.
    local font = BFont.getUIFontFace() or "cfont"
    local key = font .. "|" .. size
    local text_h = SpineShelf._badge_text_h[key]
    if not text_h then
        local ok = pcall(function()
            local face = BFont:getFace(font, size)
            local tw = TextWidget:new{ text = "Xg", face = face, padding = 0 }
            text_h = tw:getSize().h
            tw:free()
        end)
        if not ok or not text_h then text_h = math.floor(size * 1.9) end
        SpineShelf._badge_text_h[key] = text_h
    end
    return text_h
end

-- The title face an average book's spine gets on this shelf (the cap thicker
-- spines stop at); a series box's name strip uses it too.
function SpineShelf.titleSize(ref_w_dp)
    return math.max(8, math.min(18, math.floor((ref_w_dp or 22) * 0.5)))
end

-- spineTextScale() -> Text size > Spine text, a percentage (50-200).
-- Asked for every visible spine on every paint (the render key and the
-- painter), so read once per settings change, as _themeChar is.
local _text_scale_memo = nil
function SpineShelf.spineTextScale()
    local gen = BookshelfSettings.generation and BookshelfSettings.generation() or 0
    local m = _text_scale_memo
    if m and m.gen == gen then return m.v end
    local v = tonumber(BookshelfSettings.read("spine_font_scale", 100)) or 100
    _text_scale_memo = { gen = gen, v = v }
    return v
end

-- textThicken(scale) -> how much thicker spines stand for Spine text at
-- scale%: the same factor past 100 (to 2), so the bigger face has room
-- across them; 1 at or below 100 (smaller text needs no thinner books).
function SpineShelf.textThicken(scale)
    local k = (tonumber(scale) or 100) / 100
    if k <= 1 then return 1 end
    return math.min(2, k)
end

-- titleFaceSize(w_dp, ref_w_dp) -> the title's face size on a spine w_dp
-- wide: it follows the spine's width but caps at what an AVERAGE book on the
-- shelf gets (titleSize), then Spine text scales it. The author is set a
-- little smaller than this, and _paintRotatedTitle still steps the face
-- down until a line fits across the spine, so a large scale cannot spill
-- over a thin one.
function SpineShelf.titleFaceSize(w_dp, ref_w_dp)
    local base = math.max(8, math.min(SpineShelf.titleSize(ref_w_dp), math.floor((w_dp or 20) * 0.5)))
    return math.max(6, math.floor(base * SpineShelf.spineTextScale() / 100 + 0.5))
end

-- titleFitSize(band_w, face_size, inset, heightOf) -> the size a rotated
-- title is set at on a spine band_w px wide, or nil when none fits and the
-- spine stands bare. From face_size down in twos, and always the floor last:
-- a spine starting on an odd size used to stop at 7 and lose a title that a
-- slightly thinner one, starting on 8 and reaching 6, kept. inset is the
-- spine's border, off both sides. heightOf(size) -> a line's height in px
-- (the test seam; the UI font's own by default).
SpineShelf.TITLE_MIN_SIZE = 6
function SpineShelf.titleFitSize(band_w, face_size, inset, heightOf)
    if band_w < 8 then return nil end
    heightOf = heightOf or SpineShelf.textHeight
    local floor = SpineShelf.TITLE_MIN_SIZE
    local inner = math.max(1, band_w - 2 * math.max(0, inset or 0))
    local size = math.max(floor, face_size or floor)
    while true do
        if heightOf(size) <= inner then return size end
        if size <= floor then return nil end
        size = math.max(floor, size - 2)
    end
end

-- entryTitleFits(e) -> does this spine entry's title fit across it? The
-- sizes _renderIntoAt hands the painter, for a caller deciding before paint.
function SpineShelf.entryTitleFits(e)
    -- An upright CJK column is laid out by its own painter, not this fit.
    if _isCJKText(e.label) then return true end
    local thick = SpineShelf.textThicken(SpineShelf.spineTextScale())
    local w_dp = (e.w_dp or 20) / thick
    local ref = e.ref_w_dp and (e.ref_w_dp / thick) or nil
    local hairline = math.max(1, Screen:scaleBySize(1))
    return SpineShelf.titleFitSize(e.w, SpineShelf.titleFaceSize(w_dp, ref), hairline) ~= nil
end

function SpineShelf.badgeDrop(row_h)
    local scale = 100
    pcall(function()
        local BookshelfSettings = require("lib/bookshelf_settings_store")
        scale = BookshelfSettings.read("stack_label_font_scale", 100) or 100
    end)
    local text_h = SpineShelf.textHeight(math.max(8, math.floor(14 * scale / 100 + 0.5)))
    local pad_y = Space.px(2)
    local drop  = text_h + 2 * pad_y - SpineShelf.plankFace(row_h) - 2
    return math.max(0, drop)
end

-- The plank's THREE numbers, and the accessors that read them. They were two
-- literals -- `3 * b` in five places and `math.floor(b * 0.8)` in three --
-- and the tilt and lift maths reads them as a PAIR, so changing either in one
-- place moved a book without moving the shelf it stands on.
--
-- They are three because they mean three different things, and the old code
-- had two of them sharing one number by accident:
--
--   INSET    how much surface shows in FRONT of the feet. Small on purpose:
--            the books stand almost on the lip, which is how they sit on a
--            real shelf (maintainer, when this was tried the other way). It
--            is the one that costs book height, since the stand height is
--            the row minus the front face minus this.
--   SURFACE  the whole painted top face. Mostly HIDDEN behind the books, and
--            visible in the gaps between them and past the ends of a run --
--            which is exactly where a reader reads the shelf's depth. NOT a
--            multiple of the edge unit: see plankSurface.
--   LIFT     how far a held book rises off the plank. Nothing to do with how
--            deep the board is; it was the old surface value and it stays
--            that value, or deepening the shelf would double the jump.
SpineShelf.PLANK_INSET_UNITS  = 0.8
SpineShelf.PLANK_LIFT_UNITS   = 3.0
-- A board is a little deeper than what stands on it. Barely -- the point is
-- only that the shelf must never read as SHALLOWER than the books, which is
-- what it did: a 24px top surface under a 43px page block (maintainer).
SpineShelf.PLANK_DEPTH_FACTOR = 1.06
-- The far edge is flat against the back wall, so its corner gets a nick
-- rather than a chamfer: a 45 degree cut of this many pixels at most.
SpineShelf.PLANK_BACK_CHAMFER_MAX = 3
-- How dark the plank goes where a book TOUCHES it. Contact occlusion is the
-- darkest shadow on a shelf -- there is no angle from which light reaches the
-- join -- so it is well under the 0.72 a LIFTED book's soft patch uses. One
-- value for both places it appears: the nick taken off a foot corner, and the
-- strip in front of a face-out cover.
SpineShelf.PLANK_CONTACT_SHADE = 0.42

-- plankInset(b) and plankLift(b) take the EDGE UNIT, because the callers that
-- need them hold a stashed `plank.b` and never saw the row. plankSurface
-- takes the ROW HEIGHT, because it is derived from the books, not the unit.
function SpineShelf.plankInset(b)
    return math.max(0, math.floor((tonumber(b) or 0) * SpineShelf.PLANK_INSET_UNITS))
end

-- stackHeadroom(row_h, gap) -> px: the clear height above a row's books' feet,
-- for a stack of laid-flat books to pile into (FlatStack.stackLimit). The
-- feet stand a front face and an inset above the row's foot, so a stack the
-- row's whole height rose that far into the strip above the row (gap, the
-- row gap) and, where a plank design hangs a deep front below its shelf
-- (designDrop), over the bottom of the shelf above (PW5: 5px into a 41px
-- front), and its cast shadow under that (designReach): a stack in the
-- shadow covered it, cut off as if it stood over the shelf. One plank unit
-- of daylight is kept under the shadow.
function SpineShelf.stackHeadroom(row_h, gap)
    row_h = tonumber(row_h) or 0
    if row_h <= 0 then return nil end
    local b = SpineShelf.plankUnit(row_h)
    local feet = row_h - SpineShelf.plankFace(row_h) - SpineShelf.plankInset(b)
    return math.max(1, feet + (tonumber(gap) or 0) - SpineShelf.designReach(row_h) - b)
end

-- plankLift(b) -> how far a selected or tipping book rises above its feet, so
-- there is daylight between it and the shelf (user ruling: the old fixed lift
-- still overlapped the plank's top surface).
function SpineShelf.plankLift(b)
    return math.max(0, math.floor((tonumber(b) or 0) * SpineShelf.PLANK_LIFT_UNITS)
                       - SpineShelf.plankInset(b))
end

-- plankSurface(row_h) -> the painted top surface in px.
--
-- THE SHELF IS AS DEEP AS THE BOOKS. Both are horizontal surfaces under the
-- same 12-degree camera, so a spine's page block and the plank's top face are
-- the same kind of measurement and the eye compares them directly. A board
-- projecting LESS than the books standing on it is not a shallow shelf, it is
-- an impossible one, and that is what it looked like.
--
-- So it asks SpineLayout for the depth the row's TALLEST book would show --
-- the same call the painter makes to carve that book's top edge -- rather
-- than being one more multiple of the edge unit that happens to look close.
-- Change the camera angle or the default aspect and the board follows.
-- overhangReach(row_h) -> how far below an ornament's feet its overhang may
-- reach: the plank's surface strip and front face, plus one plank unit of air
-- under the front edge. Leaves or a scarf's fringe hanging over a shelf hang
-- a little PAST its edge, and a piece whose overhang reaches further than
-- this is shrunk until it does not (Orn.pick). From the row height alone, so
-- the plan and the render agree on every piece's size.
function SpineShelf.overhangReach(row_h)
    local b = SpineShelf.plankUnit(row_h)
    return SpineShelf.plankInset(b) + SpineShelf.plankFace(row_h) + b
end

function SpineShelf.plankSurface(row_h)
    row_h = tonumber(row_h) or 0
    if row_h <= 0 then return 1 end
    local b     = SpineShelf.plankUnit(row_h)
    local stand = row_h - SpineShelf.plankFace(row_h) - SpineShelf.plankInset(b)
    local depth = SpineLayout.topEdgeHeight(stand, SpineLayout.DEFAULT_ASPECT)
    return math.max(1, math.floor(depth * SpineShelf.PLANK_DEPTH_FACTOR))
end

-- plankSurfaceOf(pk) -> the band for a STASHED plank descriptor.
--
-- Three painters (the corner cut behind a lifted book, its under-strip, and
-- its drop shadow) reproduce the plank's own bands and have to quantise over
-- the same height the plank painted, or the patch stops matching the shelf
-- around it. They hold a descriptor, not a row, so rowWidget stashes the
-- answer on it. The fallback is what those sites used before the board was
-- deepened, so a descriptor built without one still paints a coherent shelf.
function SpineShelf.plankSurfaceOf(pk)
    if type(pk) ~= "table" then return 1 end
    local s = tonumber(pk.surf)
    if s and s > 0 then return s end
    return math.max(1, SpineShelf.plankLift(pk.b) + (tonumber(pk.inset) or 0))
end

-- ── Plank designs (theme packs) ─────────────────────────────────────────────
--
-- A pack's plank design: three images the same height (middle repeated across
-- the row, left and right drawn over it at the ends), each three equal bands:
-- the top third ABOVE the plank (snow drifts up the back, behind the books),
-- the middle third the plank EXACTLY (surface top to front-face bottom), the
-- bottom third BELOW it (icicles). Drawn over Bookshelf's own plank, so
-- transparent parts show the reader's plank colour. See bookshelf_theme_pack.
--
-- THE TEMPLATE RULES (maintainer's spec, 2026-09-26):
--   plank.middle.png covers the ORIGINAL plank exactly: tiled from its left
--   end, clipped at its right end, Bookshelf's own corner bevels cut into it,
--   so switching a design on changes the material and never the outline.
--   Its middle third splits 80/20: the top 80% is the plank's top surface,
--   the bottom 20% its front face. Each part is fitted to Bookshelf's own
--   surface and face height, because their ratio changes with the row height
--   (measured 2.7:1 to 5.3:1 on a PW5), and a uniform scale would put the
--   art's front edge somewhere other than where the books stand.
--   plank.left/right.png are drawn over it, flush with the screen edges --
--   or, when the file says bookshelf:plank_end=N (px in from its outer edge
--   where the art's plank ends), placed so that point is the real plank end,
--   which is the only way one image lines up on every screen: the margin
--   between screen edge and plank does not grow with the plank.
--
-- The share of a plank design's middle band that is the top surface; the
-- rest is the front face. Part of the template: pack art is drawn to it.
SpineShelf.PLANK_SURFACE_SHARE = 0.8

-- plankDesignLayout(a) -> sizes and positions, screen coordinates.
--   a = { screen_w, row_x, row_w, surf_h, face_h, mid = {w, h},
--         left = {w, h, edge?} | nil, right = {w, h, edge?} | nil }
function SpineShelf.plankDesignLayout(a)
    local B0    = math.floor(a.mid.h / 3)
    local surf0 = math.floor(B0 * SpineShelf.PLANK_SURFACE_SHARE + 0.5)
    local face0 = B0 - surf0
    local plank = a.surf_h + a.face_h
    local s     = plank / math.max(1, B0)
    local band  = math.max(1, math.floor(B0 * s + 0.5))
    local mid_w = math.max(1, math.floor(a.mid.w * s + 0.5))
    local x0, x1 = a.row_x, a.row_x + a.row_w
    local tiles = {}
    local x = x0
    while x < x1 do tiles[#tiles + 1] = x; x = x + mid_w end
    local half = math.floor(a.screen_w / 2)
    local function sized(e)
        if not e then return 0, 0 end
        local es = plank / math.max(1, math.floor(e.h / 3))
        return math.min(half, math.max(1, math.floor(e.w * es + 0.5))), es
    end
    local left_w, ls  = sized(a.left)
    local right_w, rs = sized(a.right)
    local left_x, right_x = 0, a.screen_w - right_w
    if a.left and a.left.edge then
        left_x = x0 - math.floor(a.left.edge * ls + 0.5)
    end
    if a.right and a.right.edge then
        right_x = x1 + math.floor(a.right.edge * rs + 0.5) - right_w
    end
    return { s = s, top_h = band, bot_h = band, surf_h = a.surf_h, face_h = a.face_h,
             surf0 = surf0, face0 = face0, mid_w = mid_w, tiles = tiles,
             clip_x0 = x0, clip_x1 = x1,
             left_x = left_x, left_w = left_w, right_x = right_x, right_w = right_w,
             left_solid = (a.left and a.left.solid) and true or false,
             right_solid = (a.right and a.right.solid) and true or false }
end

local _design_memo, _design_gen = nil, nil
-- activePlankDesign() -> { middle, left, right } paths of the plank design on
-- show, or nil. Memoised per settings generation (the browser's switches all
-- save a setting).
function SpineShelf.activePlankDesign()
    -- A card drawing its own shelf holds that shelf's plank (withPlank):
    -- false is the plain colour.
    if SpineShelf._design_override ~= nil then return SpineShelf._design_override or nil end
    local gen = BookshelfSettings.generation and BookshelfSettings.generation() or 0
    -- And the shelf's look: a shelf may wear its own theme's plank.
    local ok_t, TP = pcall(require, "lib/bookshelf_theme_pack")
    local key = tostring(gen) .. "|" .. ((ok_t and TP and TP.shelfKey) and TP.shelfKey() or "lib")
    if _design_gen == key then return _design_memo or nil end
    _design_gen = key
    _design_memo = false
    pcall(function()
        _design_memo = TP.activePlank() or false
    end)
    return _design_memo or nil
end

-- withPlank(design, fn, ...) -> fn's results, with `design` (a plank design,
-- false for the plain colour) as the active plank while fn runs. A card's
-- shelf holds its own plank for its rows' build and paint; nil leaves the
-- main shelf's. Restored even if fn fails.
function SpineShelf.withPlank(design, fn, ...)
    if design == nil then return fn(...) end
    local prev = SpineShelf._design_override
    SpineShelf._design_override = design
    local res = { pcall(fn, ...) }
    SpineShelf._design_override = prev
    if not res[1] then error(res[2], 0) end
    return select(2, (unpack or table.unpack)(res))
end

-- Rendered design strips, per (files, row width, plank height, frame).
local _strip_cache, _strip_order = {}, {}

-- _pngInfo(path) -> { w, h, edge } from the header: size from IHDR, the
-- bookshelf:plank_end marker from a tEXt chunk, or nil.
local function _pngInfo(path)
    if not path then return nil end
    local f = io.open(path, "rb"); if not f then return nil end
    local head = f:read(8192); f:close()
    if not head or #head < 24 or head:sub(13, 16) ~= "IHDR" then return nil end
    local function be32(i)
        local a1, b1, c1, d1 = head:byte(i, i + 3)
        return ((a1 * 256 + b1) * 256 + c1) * 256 + d1
    end
    local info = { w = be32(17), h = be32(21) }
    local ok, Orn = pcall(require, "lib/bookshelf_ornaments")
    local text = ok and Orn.pngDirectives and Orn.pngDirectives(head) or ""
    info.edge = tonumber(text:match("bookshelf:plank_end%s*=%s*([%d%.]+)"))
    info.bottom = tonumber(text:match("bookshelf:plank_bottom%s*=%s*([%d%.]+)"))
    info.top = tonumber(text:match("bookshelf:plank_top%s*=%s*([%d%.]+)"))
    -- A SOLID end (tEXt "plank_solid"): the end image stands in for the
    -- middle across its whole width, see _designStrip.
    info.solid = text:find("bookshelf:plank_solid", 1, true) ~= nil
    return info
end

-- _unpremultiply(bb): MuPDF decodes plank PNGs premultiplied and everything
-- here blends straight alpha; see bookshelf_ornaments.unpremultiply. Used
-- premultiplied, each end's fade into the middle came out as a dark band.
local function _unpremultiply(bb)
    local ok, Orn = pcall(require, "lib/bookshelf_ornaments")
    if ok and Orn and Orn.unpremultiply then Orn.unpremultiply(bb) end
end

-- _bandImage(path, W, l) -> the image at width W with its four bands fitted
-- to (top_h, surf_h, face_h, bot_h): top third, the middle third split 80/20
-- into surface and face, bottom third. Rendered at native size and each
-- slice scaled on its own.
local function _bandImage(path, W, l)
    local RenderImage = require("ui/renderimage")
    local ok, src = pcall(RenderImage.renderImageFile, RenderImage, path, false)
    if not ok or not src then return nil end
    local w0, h0 = src:getWidth(), src:getHeight()
    local band0 = math.floor(h0 / 3)
    local surf0 = math.floor(band0 * SpineShelf.PLANK_SURFACE_SHARE + 0.5)
    local slices = {
        { 0,             band0,          l.top_h },
        { band0,         surf0,          l.surf_h },
        { band0 + surf0, band0 - surf0,  l.face_h },
        { 2 * band0,     h0 - 2 * band0, l.bot_h },
    }
    local total = l.top_h + l.surf_h + l.face_h + l.bot_h
    local out = Blitbuffer.new(W, total, Blitbuffer.TYPE_BBRGB32)
    local ty = 0
    for _i, sl in ipairs(slices) do
        local y0, sh, th = sl[1], sl[2], sl[3]
        if sh > 0 and th > 0 then
            local piece = Blitbuffer.new(w0, sh, Blitbuffer.TYPE_BBRGB32)
            piece:blitFrom(src, 0, 0, 0, y0, w0, sh)
            local scaled = RenderImage:scaleBlitBuffer(piece, W, th)
            out:blitFrom(scaled, 0, ty, 0, 0, W, th)
            scaled:free()
        end
        ty = ty + th
    end
    src:free()
    _unpremultiply(out)
    return out
end

-- _taperBands(strip, l, surf_h, face_h) -- fade the middle's ABOVE and BELOW
-- bands to nothing over one band's width at each plank end. The plank band
-- keeps its hard outline (the original plank's), but a cast shadow or a drift
-- stopping square at the plank end read as cut off, and an end image can only
-- paint over the middle, not erase it. Not under a SOLID end: that end
-- replaces the middle there outright (_designStrip), so a fade under it only
-- left half-transparent arches, icicles or fringe where the two met.
local function _taperBands(strip, l, surf_h, face_h)
    local T = math.max(1, l.bot_h)
    local total = l.top_h + surf_h + face_h + l.bot_h
    local ranges = { { 0, l.top_h }, { l.top_h + surf_h + face_h, total } }
    pcall(function()
        for k = 0, T - 1 do
            local f = (k + 0.5) / T
            f = f * f * (3 - 2 * f)
            local xs = {}
            if not l.left_solid then xs[#xs + 1] = l.clip_x0 + k end
            if not l.right_solid then xs[#xs + 1] = l.clip_x1 - 1 - k end
            for _i, xx in ipairs(xs) do
                if xx >= 0 and xx < strip:getWidth() then
                    for _j, r in ipairs(ranges) do
                        for yy = r[1], r[2] - 1 do
                            local p = strip:getPixelP(xx, yy)
                            p.alpha = math.floor(p.alpha * f)
                        end
                    end
                end
            end
        end
    end)
end

-- _designStrip(design, width, row_x, row_w, surf_h, face_h, inverting)
-- -> strip, top_h: the whole design composed across `width` (the screen, or
-- the row alone offscreen), middle clipped to the plank with its bevels cut,
-- ends over it. Pre-inverted for an inverting frame, like the ornaments.
-- alphaRegions(w, h, alphaAt) -> { {x, y, w, h, solid}, ... }: the parts of
-- a w x h image worth painting, as few rectangles as it can: rows (and runs
-- within them) that are fully transparent left out, fully opaque runs marked
-- solid (a plain copy), the rest to be alpha-blended. Consecutive rows with
-- the same runs merge into one rectangle.
--
-- Why: a plank design strip is the full screen width by three bands, and
-- blending all of it on every row at every paint was ~20% of a spine-shelf
-- tap on a PW5 (profile, 2026-09-28). Its top band is usually empty (it sits
-- behind the books) and its middle band solid wood, so most of that blend
-- was work with no effect. A strip too fragmented to be worth splitting (more
-- than MAX_ALPHA_REGIONS pieces) comes back as one rectangle to blend.
SpineShelf.MAX_ALPHA_REGIONS = 64
function SpineShelf.alphaRegions(w, h, alphaAt)
    local function cls(a) if a == 0 then return 0 elseif a == 255 then return 1 end return 2 end
    local rects, open, prev_sig = {}, {}, nil
    for y = 0, h - 1 do
        local runs, x = {}, 0
        while x < w do
            local c = cls(alphaAt(x, y))
            local x0 = x
            x = x + 1
            while x < w and cls(alphaAt(x, y)) == c do x = x + 1 end
            if c ~= 0 then runs[#runs + 1] = { x0, x - x0, c } end
        end
        local run_sig = {}
        for i, r in ipairs(runs) do run_sig[i] = r[1] .. ":" .. r[2] .. ":" .. r[3] end
        local sig = table.concat(run_sig, ",")
        if sig == prev_sig then
            for _i, rect in ipairs(open) do rect.h = rect.h + 1 end
        else
            open = {}
            for _i, r in ipairs(runs) do
                local rect = { x = r[1], y = y, w = r[2], h = 1, solid = (r[3] == 1) }
                rects[#rects + 1] = rect
                open[#open + 1] = rect
            end
            prev_sig = sig
        end
        if #rects > SpineShelf.MAX_ALPHA_REGIONS then
            return { { x = 0, y = 0, w = w, h = h, solid = false } }
        end
    end
    return rects
end

-- _alphaAt(bb) -> function(x, y) -> 0..255, read straight from an unrotated
-- RGB32 buffer's bytes (r, g, b, alpha); getPixel otherwise.
local function _alphaAt(bb)
    local ok, ffi = pcall(require, "ffi")
    if ok and bb.data and bb.stride and bb.getType and bb:getType() == Blitbuffer.TYPE_BBRGB32
            and (not bb.getRotation or bb:getRotation() == 0) then
        local p, stride = ffi.cast("uint8_t*", bb.data), tonumber(bb.stride)
        return function(x, y) return p[y * stride + x * 4 + 3] end
    end
    return function(x, y)
        local c = bb:getPixel(x, y)
        return c and (c.alpha or c.a or 255) or 0
    end
end

-- How far a design's plank really reaches below the nominal plank: rows of
-- the middle's bottom band (its own pixels, from the band's top) that are
-- the shelf rather than its shadow. A pack may say so (tEXt
-- bookshelf:plank_bottom=N on the middle); otherwise measured once per file:
-- the last row where at least half the columns are at least half opaque, so
-- a soft cast shadow and a few icicles do not count, a carved apron does.
SpineShelf.DROP_ALPHA, SpineShelf.DROP_COVER = 128, 0.5
local _drop_memo = {}
-- _dropRows(path) -> rows, B0: the drop in the file's own pixels and its
-- band height; memoised, so a placement reads no file.
-- reach: the soft cast shadow counted too (any row at least faintly shaded
-- across half the columns), for what must keep clear of all of it.
SpineShelf.REACH_ALPHA = 24
local function _bandRows(path, rise, reach)
    local key = path .. (rise and "|rise" or (reach and "|reach" or "|drop"))
    local hit = _drop_memo[key]
    if hit ~= nil then return hit[1], hit[2] end
    -- Measured once per file, not per session (a full decode of the plank).
    local Derived = require("lib/bookshelf_derived_cache")
    local stamp = Derived.stamp(path)
    local dkey = stamp and ("band:" .. key .. "|" .. stamp)
    local kept = dkey and Derived.get(dkey)
    if type(kept) == "table" and kept[1] and kept[2] then
        _drop_memo[key] = kept
        return kept[1], kept[2]
    end
    local rows = 0
    local info = _pngInfo(path)
    if info and not rise and not reach and info.bottom then
        rows = info.bottom
    elseif info and rise and info.top then
        rows = info.top
    elseif info then
        pcall(function()
            local RenderImage = require("ui/renderimage")
            local src = RenderImage:renderImageFile(path, false)
            if not src then return end
            local w0, h0 = src:getWidth(), src:getHeight()
            local B0 = math.floor(h0 / 3)
            local alpha = _alphaAt(src)
            local step = math.max(1, math.floor(w0 / 240))
            local need = SpineShelf.DROP_COVER * math.ceil(w0 / step)
            local floor_a = reach and SpineShelf.REACH_ALPHA or SpineShelf.DROP_ALPHA
            local function covered(y)
                local n = 0
                for x = 0, w0 - 1, step do
                    if alpha(x, y) >= floor_a then n = n + 1 end
                end
                return n >= need
            end
            if rise then
                -- Band 1, from its top down: the first covered row is as
                -- high as the design stands above the plank.
                for y = 0, B0 - 1 do
                    if covered(y) then rows = B0 - y; break end
                end
            else
                for y = 2 * B0, 3 * B0 - 1 do
                    if covered(y) then rows = y - 2 * B0 + 1 end
                end
            end
            src:free()
        end)
    end
    local B0 = info and math.max(1, math.floor(info.h / 3)) or 1
    _drop_memo[key] = { rows, B0 }
    if dkey and info then Derived.put(dkey, { rows, B0 }) end
    return rows, B0
end
local function _dropRows(path) return _bandRows(path, false) end

-- designDrop(row_h) -> px the active plank design's shelf shows below the
-- nominal plank (its bottom band's apron, a thicker front), at this row
-- height; 0 with no design. Where hanging pieces meet the shelf above, and
-- what they size their gap from (ornamentY, plan's hang_room).
function SpineShelf.designDrop(row_h)
    local design = SpineShelf.activePlankDesign()
    if not design or not design.middle then return 0 end
    local rows, B0 = _dropRows(design.middle)
    if rows <= 0 then return 0 end
    local plank = SpineShelf.plankSurface(row_h) + SpineShelf.plankFace(row_h)
    return math.floor(rows * plank / B0 + 0.5)
end

-- designReach(row_h) -> px the active plank design's shelf AND its soft
-- cast shadow show below the nominal plank, at this row height; never less
-- than designDrop; 0 with no design (the plain plank casts none below). What
-- a stack of laid-flat books keeps clear of (stackHeadroom): one standing
-- in the shadow cut it off, as if over the shelf (maintainer, PW5).
function SpineShelf.designReach(row_h)
    local design = SpineShelf.activePlankDesign()
    if not design or not design.middle then return 0 end
    local rows, B0 = _bandRows(design.middle, false, true)
    local plank = SpineShelf.plankSurface(row_h) + SpineShelf.plankFace(row_h)
    local px = (rows > 0) and math.floor(rows * plank / B0 + 0.5) or 0
    return math.max(px, SpineShelf.designDrop(row_h))
end

-- designRise(row_h) -> px the active plank design's shelf stands ABOVE the
-- plank (band 1: a sofa's back, a gallery rail, a snow drift), measured the
-- same way, or from a bookshelf:plank_top=N tEXt marker; 0 with no design.
-- Hanging pieces keep clear of it as they do of designDrop (plan's
-- hang_room): art hangs on the wall and never overlaps the shelf.
function SpineShelf.designRise(row_h)
    local design = SpineShelf.activePlankDesign()
    if not design or not design.middle then return 0 end
    local rows, B0 = _bandRows(design.middle, true)
    if rows <= 0 then return 0 end
    local plank = SpineShelf.plankSurface(row_h) + SpineShelf.plankFace(row_h)
    return math.floor(rows * plank / B0 + 0.5)
end

-- _remember(key, entry): into the session's strip cache, oldest out.
local function _remember(key, entry)
    _strip_cache[key] = entry
    _strip_order[#_strip_order + 1] = key
    if #_strip_order > 6 then
        local old = table.remove(_strip_order, 1)
        if _strip_cache[old] then _strip_cache[old].bb:free(); _strip_cache[old] = nil end
    end
end

local function _designStrip(design, width, row_x, row_w, surf_h, face_h, inverting)
    local key = table.concat({ design.middle, design.left or "-", design.right or "-",
                               width, row_x, row_w, surf_h, face_h,
                               inverting and "n" or "d" }, "|")
    local hit = _strip_cache[key]
    if hit then return hit.bb, hit.top_h, hit.regions end
    -- The finished strip outlives the session (decoding and scaling the
    -- design's three images, then a pass over its pixels, on the first shelf
    -- of every session), keyed on the design files as they are.
    local Derived = require("lib/bookshelf_derived_cache")
    local stamp = Derived.stamp(design.middle, design.left, design.right)
    local dkey = stamp and ("strip:" .. key .. "|" .. stamp)
    local meta = dkey and Derived.get(dkey)
    if type(meta) == "table" and meta.top_h then
        local kept = Derived.bb(dkey)
        if kept then
            local entry = { bb = kept, top_h = meta.top_h, regions = meta.regions }
            _remember(key, entry)
            return entry.bb, entry.top_h, entry.regions
        end
    end
    local mid = _pngInfo(design.middle); if not mid then return nil end
    local l = SpineShelf.plankDesignLayout{
        screen_w = width, row_x = row_x, row_w = row_w, surf_h = surf_h, face_h = face_h,
        mid = mid, left = _pngInfo(design.left), right = _pngInfo(design.right) }
    local total = l.top_h + surf_h + face_h + l.bot_h
    local strip = Blitbuffer.new(width, total, Blitbuffer.TYPE_BBRGB32)
    local m = _bandImage(design.middle, l.mid_w, l)
    if m then
        for _i, x in ipairs(l.tiles) do
            strip:blitFrom(m, x, 0, 0, 0, math.min(l.mid_w, l.clip_x1 - x), total)
        end
        m:free()
        -- The original plank's outline: its front bevel and back nick (see
        -- ShelfPlank:paintTo), cut back to transparent at both ends.
        local blank = Blitbuffer.new(math.max(2, face_h) + 2, 1, Blitbuffer.TYPE_BBRGB32)
        local function clear(cx, cy, cw) strip:blitFrom(blank, cx, cy, 0, 0, cw, 1) end
        local c  = math.max(2, face_h)
        local cb = math.max(1, math.min(SpineShelf.PLANK_BACK_CHAMFER_MAX, Screen:scaleBySize(1)))
        local bottom = l.top_h + surf_h + face_h - 1
        for i = 0, c - 1 do
            clear(l.clip_x0, bottom - i, c - i); clear(l.clip_x1 - (c - i), bottom - i, c - i)
        end
        for j = 0, cb - 1 do
            clear(l.clip_x0, l.top_h + j, cb - j); clear(l.clip_x1 - (cb - j), l.top_h + j, cb - j)
        end
        blank:free()
        _taperBands(strip, l, surf_h, face_h)
        -- A SOLID end replaces the middle across its whole width (maintainer,
        -- 2026-10-05: the middle's fade under a fading end overlapped
        -- awkwardly): the middle is cleared from the plank end to the end
        -- image's inner edge, so only the end's own shape shows there, with
        -- a hard inner edge, and nothing of the middle through its gaps.
        local function cut(x0, x1)
            x0, x1 = math.max(0, x0), math.min(width, x1)
            if x1 <= x0 then return end
            local b = Blitbuffer.new(x1 - x0, total, Blitbuffer.TYPE_BBRGB32)
            strip:blitFrom(b, x0, 0, 0, 0, x1 - x0, total)
            b:free()
        end
        if l.left_solid and l.left_w > 0 then cut(l.clip_x0, l.left_x + l.left_w) end
        if l.right_solid and l.right_w > 0 then cut(l.right_x, l.clip_x1) end
    end
    local function place(path, ex, ew, solid)
        if not path or ew <= 0 then return end
        local e = _bandImage(path, ew, l); if not e then return end
        local sx, dx, cw = 0, ex, ew
        if dx < 0 then sx = -dx; cw = cw + dx; dx = 0 end
        if dx + cw > width then cw = width - dx end
        if cw > 0 and not solid then
            -- A fading end (5.3's kind: Hinoki, the Planks pack): drawn over
            -- the middle keeping the middle's alpha, so its shadow fades with
            -- the middle's end taper. Composited "over" (below), Hinoki's
            -- flat end shadow showed at full strength right up to the plank
            -- end: a sharp cut (maintainer, 2026-10-08).
            strip:alphablitFrom(e, dx, 0, sx, 0, cw, total)
        elseif cw > 0 then
            -- A SOLID end: "over", alpha included. alphablitFrom keeps the
            -- target's alpha, so a part-transparent end pixel (a cast shadow,
            -- a soft edge) over the part of the strip the solid end cleared
            -- was lost.
            for yy = 0, total - 1 do
                for xx = 0, cw - 1 do
                    local s = e:getPixelP(sx + xx, yy)
                    local sa = s.alpha
                    if sa == 255 then
                        strip:getPixelP(dx + xx, yy)[0] = s[0]
                    elseif sa > 0 then
                        local d = strip:getPixelP(dx + xx, yy)
                        local da = d.alpha * (255 - sa) / 255
                        local oa = sa + da
                        d.r = math.floor((s.r * sa + d.r * da) / oa + 0.5)
                        d.g = math.floor((s.g * sa + d.g * da) / oa + 0.5)
                        d.b = math.floor((s.b * sa + d.b * da) / oa + 0.5)
                        d.alpha = math.floor(oa + 0.5)
                    end
                end
            end
        end
        e:free()
    end
    place(design.left, l.left_x, l.left_w, l.left_solid)
    place(design.right, l.right_x, l.right_w, l.right_solid)
    if inverting then strip:invertRect(0, 0, width, total) end
    local ok_r, regions = pcall(SpineShelf.alphaRegions, width, total, _alphaAt(strip))
    if not ok_r then regions = nil end
    _remember(key, { bb = strip, top_h = l.top_h, regions = regions })
    if dkey then
        Derived.putBB(dkey, strip)
        Derived.put(dkey, { top_h = l.top_h, regions = regions })
    end
    return strip, l.top_h, regions
end

local PlankDesign = Widget:extend{}
function PlankDesign:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local w, h = self.dimen.w, self.dimen.h
    local surf_h, face_h = SpineShelf.plankSurface(h), SpineShelf.plankFace(h)
    -- Across the whole TARGET when it is wider than the row, so end art can
    -- reach its edges: the screen, and the page wipe's screen-sized offscreen
    -- buffer too (bookshelf_widget paints the incoming page there). Keyed on
    -- the framebuffer alone, a wiped page turn got a row-wide strip and cut
    -- off everything a design draws beyond the plank ends (Night Sky's
    -- knobs, Cats' arms). A target only the row's width (plankPreview) still
    -- gets the row-wide strip, ends at its own edges.
    local tw = bb.getWidth and bb:getWidth() or w
    local on_screen = tw > w and x >= 0 and x + w <= tw
    local width, row_x = w, 0
    if on_screen then width, row_x = tw, x end
    local strip, top_h, regions = _designStrip(self.design, width, row_x, w, surf_h, face_h, _nightMode())
    if not strip then return end
    -- The middle band's surface lands on the plank's own surface top.
    local top = y + h - face_h - surf_h - top_h
    local dx = on_screen and 0 or x
    if not regions then
        bb:alphablitFrom(strip, dx, top, 0, 0, width, strip:getHeight())
        return
    end
    -- Only what has any alpha, copying what is solid (see alphaRegions).
    for _i, r in ipairs(regions) do
        if r.solid then
            bb:blitFrom(strip, dx + r.x, top + r.y, r.x, r.y, r.w, r.h)
        else
            bb:alphablitFrom(strip, dx + r.x, top + r.y, r.x, r.y, r.w, r.h)
        end
    end
end

-- plankPreview(design, w, row_h, ground) -> a Blitbuffer of the plank as a
-- row row_h tall paints it, cropped to the plank and whatever the design
-- paints above and below it (design nil: the plain colour plank). For the
-- plank picker; drawn offscreen, so the design's ends sit at the preview's
-- own edges. On ground (default white): the card it is shown on, so a
-- design's transparent parts and the plain plank's bevels show the card.
-- The caller frees it.
function SpineShelf.plankPreview(design, w, row_h, ground)
    local p = SpineShelf.plankSurface(row_h) + SpineShelf.plankFace(row_h)
    local canvas = Blitbuffer.new(w, row_h + p, Blitbuffer.TYPE_BBRGB32)
    canvas:fill(ground or Blitbuffer.COLOR_WHITE)
    local g = canvas:getPixel(0, 0):getColorRGB32()
    if design then
        PlankDesign:new{ dimen = Geom:new{ w = w, h = row_h }, design = design }:paintTo(canvas, 0, 0)
    else
        ShelfPlank:new{ dimen = Geom:new{ w = w, h = row_h }, keep_ground = true }:paintTo(canvas, 0, 0)
    end
    -- Trimmed to the rows anything was painted on: most designs leave the
    -- bands above and below the plank empty, and a picker of planks is
    -- tighter without them. Sampled every few columns against the ground.
    local function painted(y)
        for x = 0, w - 1, 6 do
            local c = canvas:getPixel(x, y):getColorRGB32()
            if math.abs(c.r - g.r) > 5 or math.abs(c.g - g.g) > 5 or math.abs(c.b - g.b) > 5 then
                return true
            end
        end
        return false
    end
    local top, bot = math.max(0, row_h - 2 * p), row_h + p - 1
    while top < bot and not painted(top) do top = top + 1 end
    while bot > top and not painted(bot) do bot = bot - 1 end
    local out = Blitbuffer.new(w, bot - top + 1, Blitbuffer.TYPE_BBRGB32)
    out:blitFrom(canvas, 0, 0, 0, top, w, bot - top + 1)
    canvas:free()
    return out
end

function SpineShelf.plankDesignWidget(w, h)
    local design = SpineShelf.activePlankDesign()
    if not design then return nil end
    return PlankDesign:new{ dimen = Geom:new{ w = w, h = h }, design = design }
end

-- The plank in 3D (user spec): the upward-facing top surface rises TWO edge
-- units behind the books, the front-top edge is a thin dark line, and below
-- it the plank's front face drops (see plankFace), darker. Shading is
-- derived from the one plank colour: surface lit, face in shade, edge darkest.
function ShelfPlank:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local w, h = self.dimen.w, self.dimen.h
    local b = SpineShelf.plankUnit(h)
    local fh = SpineShelf.plankFace(h)
    local pr, pg, pb = _plankRGB()
    local function shade(f)
        return Blitbuffer.ColorRGB32(
            math.floor(math.min(255, pr * f) + 0.5),
            math.floor(math.min(255, pg * f) + 0.5),
            math.floor(math.min(255, pb * f) + 0.5), 0xFF)
    end
    local front_y = y + h - fh
    -- keep_ground: a plank drawn over something other than the shelf's own
    -- page (the Shelf micro-module's, over a card or the main shelf) cuts its
    -- bevels back to what WAS there, copied out before it paints -- painting
    -- them the page's white left white corners on it (maintainer).
    local keep_l, keep_r, keep_top, keep_w
    if self.keep_ground then
        keep_w = math.min(w, math.max(2, fh, SpineShelf.PLANK_BACK_CHAMFER_MAX))
        keep_top = front_y - SpineShelf.plankSurface(h)
        local kh = y + h - keep_top
        if keep_w > 0 and kh > 0 then
            keep_l = Blitbuffer.new(keep_w, kh, bb:getType())
            keep_l:blitFrom(require("lib/bookshelf_clip_bb").real(bb), 0, 0, x, keep_top, keep_w, kh)
            keep_r = Blitbuffer.new(keep_w, kh, bb:getType())
            keep_r:blitFrom(require("lib/bookshelf_clip_bb").real(bb), 0, 0, x + w - keep_w, keep_top, keep_w, kh)
        end
    end
    -- Top surface, receding: darker at the far (top) edge, lighter as it
    -- reaches the front. Three units deep, so the books stand back from
    -- the lip with surface showing in front of their feet.
    local surf_h = SpineShelf.plankSurface(h)
    local bands = PLANK_BANDS
    for i = 0, bands - 1 do
        local by0 = front_y - surf_h + math.floor(surf_h * i / bands)
        local by1 = front_y - surf_h + math.floor(surf_h * (i + 1) / bands)
        bb:paintRectRGB32(x, by0, w, by1 - by0,
                          _plankBandColor(by0 - (front_y - surf_h), surf_h))
    end
    -- The front-top edge line: the brightest element, a lit highlight along
    -- the shelf's leading edge, with the front face clearly lighter than the
    -- top surface below it -- the look the user picked out of dark mode and
    -- asked to keep in both ('the inverted colours look best').
    local line = math.max(1, Screen:scaleBySize(1))
    bb:paintRectRGB32(x, front_y - line, w, line, _plankLit(0.55))
    bb:paintRectRGB32(x, front_y, w, fh, _plankLit(0.12))
    -- Chamfered ends: a board's corners are eased, not sliced square at the
    -- screen's edge (user report: the ends looked harshly cut off). Painted
    -- back to the row's ground (paper white in pre-invert space, which is
    -- what night displays as the shelf's black background).
    --
    -- TWO PROFILES, because the two corners are doing different jobs.
    --
    -- The FRONT face is vertical and barely foreshortens: its corner is a
    -- true 45 degree bevel `c` pixels each way, which is what stops the board
    -- reading as sliced square at the screen's edge.
    --
    -- The FAR edge sits flat against the back wall (user ruling), so it gets
    -- no easing to speak of -- just a small 45 degree nick so the corner is
    -- not a sharp point. A pixel or three: this is a corner against a wall,
    -- not a visible end of the board. It is deliberately NOT derived from
    -- `c`. An earlier version cut both corners in one loop, and because the
    -- top surface recedes, an 11px vertical cut up there was the equivalent
    -- of 11 / VIEW_SIN -- nearly five times `c` -- of real board. That passed
    -- unnoticed while the surface was shallow and read as a slice taken off
    -- the corner the moment it was deepened (maintainer).
    local c  = math.max(2, fh)
    local cb = math.max(1, math.min(SpineShelf.PLANK_BACK_CHAMFER_MAX,
                                    Screen:scaleBySize(1)))
    local band_top = front_y - surf_h
    local ground = Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF)
    -- Over a wallpaper there is no ground COLOUR to paint back to -- the
    -- ground is a photograph -- so the bevel is cut by putting the wallpaper's
    -- own pixels back. Wallpaper.restore refuses an offscreen target and
    -- answers false, which falls through to the paint below, so a plank
    -- rendered anywhere other than the screen keeps its old behaviour.
    local Wallpaper = SpineShelf.has_wallpaper
                      and select(2, pcall(require, "lib/bookshelf_wallpaper"))
                      or nil
    local function cut(cx, cy, cw)
        if keep_l then
            if cx < x + keep_w then
                bb:blitFrom(keep_l, cx, cy, cx - x, cy - keep_top, cw, 1)
            else
                bb:blitFrom(keep_r, cx, cy, cx - (x + w - keep_w), cy - keep_top, cw, 1)
            end
            return
        end
        if Wallpaper and Wallpaper.restore
                and Wallpaper.restore(bb, cx, cy, cw, 1) then
            return
        end
        bb:paintRectRGB32(cx, cy, cw, 1, ground)
    end
    -- Far (top) edge: a nick, square 45 degrees, a few pixels at most.
    for j = 0, cb - 1 do
        local run = cb - j
        cut(x, band_top + j, run)
        cut(x + w - run, band_top + j, run)
    end
    -- Front-bottom: a vertical face, so a square 45 degree bevel.
    for i = 0, c - 1 do
        local run = c - i
        cut(x, y + h - 1 - i, run)
        cut(x + w - run, y + h - 1 - i, run)
    end
    if keep_l then keep_l:free(); keep_r:free() end
end

-- _folderIsSingleBook(path) -> true when the folder holds exactly ONE book
-- file and no subfolders -- a wrapper folder (one Calibre-style directory
-- per book), whose spine should read as its book, not as its directory
-- name. Shallow scan, early exit on the second book or any subfolder.
local _folder_single_cache = {}
local function _folderIsSingleBook(path)
    local hit = _folder_single_cache[path]
    if hit ~= nil then return hit end
    local ok, result = pcall(function()
        local lfs = require("libs/libkoreader-lfs")
        local ok_repo, Repo = pcall(require, "lib/bookshelf_book_repository")
        if not (ok_repo and Repo and Repo.isBookFile) then return false end
        local count = 0
        for entry in lfs.dir(path) do
            if entry ~= "." and entry ~= ".." and entry:sub(1, 1) ~= "." then
                local mode = lfs.attributes(path .. "/" .. entry, "mode")
                if mode == "directory" then
                    -- KOReader sidecars ride beside their book; only a real
                    -- subfolder makes this a collection.
                    if not entry:match("%.sdr$") then return false end
                elseif mode == "file" and Repo.isBookFile(entry) then
                    count = count + 1
                    if count > 1 then return false end
                end
            end
        end
        return count == 1
    end)
    local single = ok and result == true
    _folder_single_cache[path] = single
    return single
end

-- ── Plan: which books fit which rows, and how wide each stands ──────────────
--
-- plan(items, opts) -> {
--   entries = { {book, w, h, w_dp, look, face_out, favourite, label,
--                series_num}, ... },   -- one per (non-nil) item, in order
--   rows    = { {first,last}, ... },   -- capped at opts.n_rows
--   shown   = <count of books that made it onto this page>,
-- }
-- opts: content_w, row_h (px), gap (px), n_rows, face_out (bool),
--       height_pct (50..100, scales the spine height budget).
-- _flattenItems(items) -> flat
--
-- One entry per spine the page will stand, in order. Pulled out of plan() so
-- the run bookkeeping can be tested on its own: it decides three things that
-- are easy to get subtly wrong, and a shelf full of spines is a poor place to
-- notice.
--
--   item_idx   what the CURSOR counts -- one per item the fetch returned.
--   run_idx    the VISUAL run: what gets a wider gap either side and a name
--              badge under it. The same thing as item_idx for a group (one
--              item, one run), but NOT for a shelf whose items are the books
--              themselves and whose runs are a tag they share -- the
--              Home-folders source, where a folder with more books than fit a
--              page could never be paged through if the folder were the item.
--   first_of_group  the head of a run of more than one, which the "first in
--              series" face-out mode stands cover-forward.
--   series_stack  a member of a series box laid flat (Series boxes > Lay
--              flat): stacked(box) says which boxes are. Its books are a run
--              of their own, the box their one item, and plan() lays every
--              one of them flat for FlatStack.fold to pile.
function SpineShelf._flattenItems(items, stacked)
    local flat, n_items = {}, 0
    local run_n, prev_key = 0, nil
    for i = 1, #items do
        local it = items[i]
        if it then
            n_items = n_items + 1
            local members = it._series_display_books or it.books
            local stack_box = it._series_box and stacked and stacked(it) or nil
            if it._series_box and not stack_box then members = nil end
            if members and #members > 0 then
                run_n = run_n + 1
                -- A group is its own run whatever stands next to it.
                prev_key = nil
                for m = 1, #members do
                    flat[#flat + 1] = { item = it, book = members[m],
                                        item_idx = n_items, run_idx = run_n,
                                        in_group = #members > 1,
                                        -- The "first in series/stack"
                                        -- face-out mode stands this one
                                        -- cover-forward at the head of
                                        -- its run.
                                        first_of_group = m == 1
                                            and #members > 1 or nil,
                                        series_stack = stack_box }
                end
            else
                -- A plain book. Consecutive books sharing a section tag are
                -- one run; untagged ones each stand alone, exactly as every
                -- book-list chip has always done.
                local key = it.shelf_section
                if not (key and key == prev_key) then
                    run_n = run_n + 1
                    prev_key = key
                end
                flat[#flat + 1] = { item = it, book = it,
                                    item_idx = n_items, run_idx = run_n,
                                    section_label = key, in_group = false }
            end
        end
    end
    -- A tagged run of one is a lone book, not a section: it gets the badge
    -- (single-member groups do too) but not the wider boundary gap.
    do
        local run_len, run_head = {}, {}
        for i = 1, #flat do
            local r = flat[i].run_idx
            run_len[r] = (run_len[r] or 0) + 1
            if run_head[r] == nil then run_head[r] = i end
        end
        for i = 1, #flat do
            local f = flat[i]
            if f.section_label and run_len[f.run_idx] > 1 then
                f.in_group = true
                -- The head of the run, which the "first in series" face-out
                -- mode stands cover-forward -- the same thing a group's first
                -- member gets above. A Home-folders shelf had no heads at all
                -- without this: its books are their own items, so the group
                -- branch never sees them and nothing ever faced out.
                if run_head[f.run_idx] == i then f.first_of_group = true end
            end
        end
    end
    return flat
end

-- faceOutPaths(items, opts) -> { filepath, ... }, { record, ... } the books among items that
-- would stand face out, in shelf order: a run of the shelf's list walked as
-- plan() walks it (groups flattened, series heads marked in order, the
-- reasons through facesOut). For the warm-up of the covers ahead
-- (BookshelfWidget:_spineFaceOutJobs). opts: face_out (the stored choice),
-- face_recent_set and series_next_claimed, as plan() takes them. A status is
-- only looked up when a reason asks about status.
function SpineShelf.faceOutPaths(items, opts)
    opts = opts or {}
    local face_spec = SpineShelf.faceOutSpec(opts.face_out)
    local out, books = {}, {}
    if SpineShelf.faceOutEmpty(face_spec) then return out, books end
    local by_status = not face_spec.all and (face_spec.first_unread or face_spec.reading
        or face_spec.finished or face_spec.on_hold or face_spec.unread or face_spec.standalone)
    local flat = SpineShelf._flattenItems(items or {})
    local face_recent = opts.face_recent_set
    if face_recent == nil then face_recent = SpineShelf.recentSet(flat, face_spec.recent) end
    local st = { run_has_series = {}, run_next = {}, series_first = {}, series_next = {} }
    for name in pairs(opts.series_next_claimed or {}) do st.series_next[name] = true end
    for _i, f in ipairs(flat) do
        local sn = f.book and f.book.series_name
        if f.in_group and type(sn) == "string" and sn ~= "" then st.run_has_series[f.run_idx] = true end
    end
    for _i, f in ipairs(flat) do
        local bk = f.book
        if bk and bk.filepath and not bk._series_box and not bk.add_subshelf and not bk.is_opds_nav then
            -- The record as the plan sees it, its status resolved; the
            -- record itself is left as it was.
            local view = setmetatable({
                status = by_status and SpineShelf.resolvedStatus(bk) or bk.status,
                _spine_status_checked = true,
            }, { __index = bk })
            SpineShelf.markSeriesHeads(f, view, st)
            if SpineShelf.facesOut(face_spec, f, view, _isFavourite(bk.filepath), face_recent) then
                out[#out + 1] = bk.filepath
                books[#books + 1] = bk
            end
        end
    end
    return out, books
end

-- ── The entries cache ──────────────────────────────────────────────────────
--
-- plan() builds one entry per flattened item -- look, favourite, progress,
-- width, twenty-odd fields -- for EVERY item the chip holds, on every call,
-- and a page turn calls it to show six of them. Measured on a PW5 at 1234
-- entries: 0.6-1.0s a turn, warm, which was most of the turn.
--
-- So the full entry list is kept between calls and sliced per page. It is
-- keyed on the items table itself (the fetch cache hands the same table
-- back turn after turn), the settings generation, the night flag, and every
-- option that shapes an entry. It is dropped by dropPlanCache (every shelf
-- rebuild: chip switch, return from a book, theme change) and by
-- invalidateBook (a book's status or progress moved). It is stored ONLY
-- from a plan that hydrated nothing: a pass that was still filling in
-- stubs would freeze those stubs for every later page. (_plan_cache is
-- declared above invalidateBook, which has to see it.)

function SpineShelf.dropPlanCache()
    _plan_cache = nil
end

-- _suffixEntries(pc, base, ids) -> entries | nil
-- A page's items are the shelf's list FROM the page's first item, so each
-- page that starts on a new item asked with a shorter list, missed the cache
-- and rebuilt every entry (PW5, a Genres shelf of 111 genres: 1,800 entries,
-- 1.1-1.4 s, on almost every turn). When the asked-for list is the tail of
-- the cached one, under the same options, its entries are the cached ones
-- from that item on, renumbered: item_idx and run_idx count from the start of
-- the list asked for, and the first entry gets what a fresh build gives the
-- first spine (no gap, no ornament seed: there is nothing before it).
-- Copies, so the cached entries are never changed.
local function _suffixEntries(pc, base, ids)
    if not (pc and pc.base == base and pc.ids and pc.entries) then return nil end
    local off = #pc.ids - #ids
    if off <= 0 then return nil end
    for i = 1, #ids do
        if pc.ids[off + i] ~= ids[i] then return nil end
    end
    local src = pc.entries
    local first
    for j = 1, #src do
        if src[j].item_idx > off then first = j; break end
        -- A stack the new window starts inside: plan afresh, so its later
        -- books pile on their own rather than vanish with it.
        if (src[j].item_idx_last or 0) > off then return nil end
    end
    if not first then return nil end
    local run_off = (src[first].run_idx or 1) - 1
    -- The first entry is a full copy: it CLEARS orn_seed, and a nil in a
    -- proxy would fall through to the cached value. The rest are proxies
    -- holding only what differs (a field-by-field copy of ~1,800 entries was
    -- 15% of a PW5 page turn). Nothing walks an entry's fields with pairs.
    local head = {}
    for k, v in pairs(src[first]) do head[k] = v end
    head.item_idx = head.item_idx - off
    if head.item_idx_last then head.item_idx_last = head.item_idx_last - off end
    if head.run_idx then head.run_idx = head.run_idx - run_off end
    head.gap_before, head.gap_base, head.orn_seed = 0, 0, nil
    -- Nor anything to lean back onto (leanBase): its room went with its gap.
    if head.lean_base and head.lean_base.side < 0 then head.lean_base = nil end
    local out = { head }
    for j = first + 1, #src do
        local e = src[j]
        out[#out + 1] = setmetatable({
            item_idx = e.item_idx - off,
            item_idx_last = e.item_idx_last and (e.item_idx_last - off) or nil,
            run_idx  = e.run_idx and (e.run_idx - run_off) or nil,
        }, { __index = e })
    end
    return out
end
SpineShelf._suffixEntries = _suffixEntries

local function _optsKey(opts)
    local parts = {}
    local keys = {}
    for k in pairs(opts or {}) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    for _i = 1, #keys do
        local k = keys[_i]
        -- skip, n_rows, rows_per_page, page_index and orn_state (where the
        -- page starts in the ornament deck) are page-relative and balance
        -- only shapes rows: none of them is an entry input, and the
        -- pagination plan (n_rows = math.huge, balance = false) must share the
        -- slot with the page plans. orn_state in the key missed on every
        -- render (PW5: every tap rebuilt every entry). orn_shelf and orn_drill
        -- only say which deck and seed the pieces come from, never an entry's
        -- look.
        if k ~= "skip" and k ~= "n_rows" and k ~= "balance"
                and k ~= "rows_per_page" and k ~= "page_index"
                and k ~= "orn_state" and k ~= "orn_shelf" and k ~= "orn_drill" then
            local v = opts[k]
            if type(v) == "table" then
                local sub = {}
                for sk, sv in pairs(v) do
                    -- A table inside (Face out's books turned spine out, by
                    -- path) by its CONTENTS: its address does not change when
                    -- a book is turned, and the plan from before the turn
                    -- was handed back.
                    if type(sv) == "table" then
                        local inner = {}
                        for ik, iv in pairs(sv) do inner[#inner + 1] = tostring(ik) .. "=" .. tostring(iv) end
                        table.sort(inner)
                        sv = "{" .. table.concat(inner, ",") .. "}"
                    end
                    sub[#sub + 1] = tostring(sk) .. "=" .. tostring(sv)
                end
                table.sort(sub)
                v = "{" .. table.concat(sub, ",") .. "}"
            end
            parts[#parts + 1] = k .. "=" .. tostring(v)
        end
    end
    -- NOT the settings generation: the page position is saved on every
    -- turn (active_page, deferred) and every save bumps it, so a key that
    -- carried it missed on every turn -- the first device round with this
    -- cache built the entries every time. Every setting that shapes an
    -- entry ends in a rebuild, and a rebuild drops the cache.
    parts[#parts + 1] = "night=" .. tostring(_nightMode())
    parts[#parts + 1] = "wp=" .. tostring(SpineShelf.has_wallpaper)
    return table.concat(parts, "|")
end

-- seriesPrefix(label, series_num) -> label, series_num: a filename-style
-- leading index ("2 - Player of Games", "3. Morning Star") is the last-resort
-- number when metadata has none, and is stripped from the spine text. Guarded
-- to plausible series indices so "2001: A Space Odyssey" keeps its title.
-- Stripped even when it DISAGREES with the metadata number (Culture numbering
-- is contested territory): the foot is authoritative, and a conflicting index
-- inside the title reads as two different numbers on one spine. plan applies
-- it to a group's spines, a laid-flat series' books among them.
function SpineShelf.seriesPrefix(label, series_num)
    if type(label) ~= "string" then return label, series_num end
    local pre, rest = label:match("^%s*(%d+%.?%d*)%s*[%-%.:]%s+(.+)$")
    local n = tonumber(pre)
    if n and n < 100 and rest and #rest > 2 then
        return rest, series_num or pre
    end
    return label, series_num
end

-- ── Leaning books ───────────────────────────────────────────────────────────
-- Untidy shelf, Spines: lib/bookshelf_lean decides which books wish
-- to lean and how far. The planner's part is the room a leaning book's top
-- needs: added to the gaps the fill packs with BEFORE the fill (leanBase,
-- kept with the cached entries as gap_base is), and taken out again after it
-- for every lean the rows do not keep (leanRows, every plan, as gap_before
-- is set every plan). A row only ever gets shorter for that, so nothing is
-- laid out twice.

-- _leanKind(e) -> what a plan entry is to Lean.resolve: "spine" for a book
-- standing spine out, "face" for one cover forward, and otherwise what it
-- really is ("flat" books laid flat, "box" a series box, "group" a folder or
-- group standing as one item, "ornament" a shelf module), none of which
-- leans or holds a book that does.
local function _leanKind(e)
    if e.shelf_module then return "ornament" end
    if e.stack or e.flat then return "flat" end
    if e.series_box then return "box" end
    local bk = e.book
    -- A folder stands as its first book's spine, "+ Add shelf" and a
    -- source's folder tile as covers, but none of them is a book.
    if not (bk and bk.filepath) or bk.kind == "folder" or bk.add_subshelf or bk.is_opds_nav then
        return "group"
    end
    return e.face_out and "face" or "spine"
end

-- leanBase(entries): which books of a whole list lean, decided once and kept
-- with the entries as e.lean_base = { deg, gap, side } (side 1 leans right,
-- -1 left; gap the room the lean takes, 0 where it bridges a gap already
-- there), the room added to the gap the fill packs with: before the support
-- for a right lean, before the book itself for a left one (Lean.resolve).
--
-- plan() runs twice for a shelf, and the two must break the rows in the same
-- places: the page map plans the whole list, the render the list from the
-- page's first book. Lean.resolve lets a book lean only onto one that is not
-- leaning itself, which runs along a line of books all wishing the same way
-- (each one granted turns the next down), so where the line starts decides
-- which of them lean, and the render's list starts at the page where the
-- map's starts at the shelf's first book. Planned from the top, a book could
-- stand because the one before it leaned back onto the last page; planned on
-- its own page it leans, takes room, and the page ends a book early. So a
-- lean is kept only where its support does not itself wish to lean the same
-- way: every lean is then settled by its two books alone, the same from
-- wherever the list starts. (The render's first book starts a row in both
-- plans, so its lean back is dropped in both; its last stands at or past
-- the page's end.) Of a line of books wishing one way, only the end one
-- leans: the last of a line leaning right, the first of a line leaning left.
function SpineShelf.leanBase(entries)
    local Lean = require("lib/bookshelf_lean")
    local seq = {}
    for i, e in ipairs(entries) do
        local kind = _leanKind(e)
        local h = e.h
        -- A face-out shows its cover and the page block above it, shorter
        -- than the spine height its book was sized from (see rowWidget):
        -- that is what a book leaning onto it touches.
        if kind == "face" and e.face_h then h = math.min(e.h, e.face_h + (e.depth or 0)) end
        seq[i] = { fp = e.book and e.book.filepath, w = e.w, h = h, kind = kind,
                   gap_before = e.gap_base or 0 }
    end
    local leans = Lean.resolve(seq)
    for i = 1, #entries do
        local l = leans[i]
        if l then
            local side = l.support > i and 1 or -1
            local s = seq[l.support]
            local wish = s.kind == "spine" and Lean.pick(s.fp) or nil
            if not (wish and (wish > 0) == (side > 0)) then
                entries[i].lean_base = { deg = l.deg, gap = l.gap, side = side }
                if l.gap > 0 then
                    local c = entries[side > 0 and l.support or i]
                    c.gap_base = (c.gap_base or 0) + l.gap
                    c.gap_before = (c.gap_before or 0) + l.gap
                end
            end
        end
    end
end

-- _runEnd(entries, row, i, j) -> true when entry i, a standing spine on row,
-- ends a run on the side of its neighbour j (i - 1 or i + 1): j is off the
-- row, or not a standing spine (a face-out, a piece, a stack, a box, a
-- folder), or a piece was dealt into the gap between them, or a group's
-- edge runs there (the wide gap the plan gives a group's side).
local function _runEnd(entries, row, i, j)
    if j < row.first or j > row.last then return true end
    local e, n = entries[i], entries[j]
    if not n or _leanKind(n) ~= "spine" then return true end
    if entries[math.max(i, j)].ornament then return true end
    return e.run_idx ~= n.run_idx and (e.in_group or n.in_group) and true or false
end

-- _endLeans(entries, rows, row_room): a book at the end of a run (_runEnd on
-- one side only) leans more often than one inside it (Lean.pickEnd), and
-- always inward, onto its one neighbour on the row: a standing spine that
-- is not leaning itself. Not one holding a leaner (nothing rests on a
-- leaning book), nor one already leaning; earlier in shelf order first.
--
-- After the fill, inside a row, and only where the row has the room:
-- row_room(r) the width row r may hold, less what it holds (as rowWidget
-- adds it up). Run ends that are only known once the rows are filled (a
-- row's ends, a dealt piece) and those known before (a face-out, a group's
-- edge) the same way, because that never moves a break: raising a wish
-- before the fill by what stands next to a book would read a different
-- neighbour in the render's plan, which starts at the page's first book,
-- than in the page map's, and the two would break pages differently
-- (leanBase).
local function _endLeans(entries, rows, row_room)
    local Lean = require("lib/bookshelf_lean")
    local held = {}
    for i = 1, #entries do
        local l = entries[i].lean
        if l then held[l.support] = true end
    end
    for r, row in ipairs(rows) do
        local cap = row.last > row.first and row_room(r, row)
        if cap then
            local slack = cap
            for i = row.first, row.last do
                local e = entries[i]
                slack = slack - (e.w or 0)
                if i > row.first then slack = slack - (e.gap_before or 0) end
            end
            for i = row.first, row.last do
                local e = entries[i]
                if not e.lean and not held[i] and _leanKind(e) == "spine" then
                    local at_l, at_r = _runEnd(entries, row, i, i - 1), _runEnd(entries, row, i, i + 1)
                    local d = at_l ~= at_r and Lean.pickEnd(e.book.filepath)
                    local j = d and (at_l and i + 1 or i - 1)
                    local s = j and entries[j]
                    if s and not s.lean then
                        local c = entries[math.max(i, j)]
                        local seq = {
                            [i] = { w = e.w, h = e.h, kind = "spine", gap_before = e.gap_before or 0 },
                            [j] = { w = s.w, h = s.h, kind = "spine", gap_before = s.gap_before or 0 },
                        }
                        local l = Lean.onto(seq, i, j, j > i and d or -d)
                        if l and l.gap <= slack then
                            e.lean = { deg = l.deg, gap = l.gap, support = j }
                            c.gap_before = (c.gap_before or 0) + l.gap
                            slack = slack - l.gap
                            held[j] = true
                        end
                    end
                end
            end
        end
    end
end

-- leanRows(entries, rows, lean_in, row_room): the leans a plan's rows keep,
-- set on the entries as e.lean = { deg, gap, support } (support the index of
-- the entry it rests on) or false, and the room of every other lean taken
-- back out of the gap it was added to. A lean is kept where the book and its
-- support stand on one row (Lean.trim) and no piece was dealt into the gap
-- between them: it would stand where the book leans. lean_in: room before
-- the first entry for a lean of the entry before it, which this plan does
-- not hold (a page resuming inside a group). Then the books at the ends of
-- runs lean more often (_endLeans), where row_room(r, row) says how wide
-- row r may be (none without it). Run after the fill and the balancing, so
-- a row only gets shorter, or uses room it had spare, and nothing is laid
-- out again.
function SpineShelf.leanRows(entries, rows, lean_in, row_room)
    local Lean = require("lib/bookshelf_lean")
    local leans, all = {}, {}
    for i = 1, #entries do
        local e = entries[i]
        -- false, not nil: a page's entries can be proxies over the cached
        -- ones (_suffixEntries), where a nil reads through to the lean
        -- another plan left on the cached entry.
        e.lean = false
        local lb = e.lean_base
        if lb then
            local l = { deg = lb.deg, gap = lb.gap, support = i + lb.side }
            leans[i], all[i] = l, l
        end
    end
    local kept = {}
    for _r, row in ipairs(rows) do
        if row.last >= row.first then
            Lean.trim(entries, leans, row.first, row.last)
            for i = row.first, row.last do
                local l = leans[i]
                if l and not entries[math.max(i, l.support)].ornament then kept[i] = l end
            end
        end
    end
    for i = 1, #entries do
        local l = all[i]
        if l then
            if kept[i] then
                entries[i].lean = l
            elseif l.gap > 0 then
                -- The room is before the support (a right lean) or before the
                -- book (a left one): the later of the two either way.
                local c = entries[math.max(i, l.support)]
                if c then c.gap_before = (c.gap_before or 0) - l.gap end
            end
        end
    end
    if (lean_in or 0) > 0 and entries[1] then
        entries[1].gap_before = (entries[1].gap_before or 0) - lean_in
    end
    if row_room then _endLeans(entries, rows, row_room) end
end

function SpineShelf.plan(items, opts)
    -- The ornament scan's window: see Ornaments.allowRecent. Only if the
    -- module is already loaded (a shelf with ornaments off never loads it).
    -- A table only: after a failed require LuaJIT leaves its loading
    -- sentinel in package.loaded, where Lua 5.4 leaves nothing.
    local OrnScan = (type(package.loaded["lib/bookshelf_ornaments"]) == "table" and package.loaded["lib/bookshelf_ornaments"] or nil)
    local orn_scan_was_open = false
    if OrnScan and OrnScan.allowRecent then orn_scan_was_open = OrnScan.allowRecent(true) end
    local entries = {}
    local budget = opts.row_h
    -- Auto thickness: base widths scale with the shelf height, so one tall
    -- row doesn't stand needle-thin books (calibrated on device: two rows =
    -- 1.0, one row wants ~1.5). The chip's thickness % multiplies on top.
    local px_per_dp = Screen:scaleBySize(100) / 100
    local auto_thick = SpineLayout.autoThickness(
        px_per_dp > 0 and (budget / px_per_dp) or nil)
    local book_gap  = opts.gap or 0
    local group_gap = opts.group_gap or book_gap
    -- Title-size reference: the width an AVERAGE book (unknown page count)
    -- gets under this shelf's thickness modifiers. The title face scales
    -- with spine width, so long books grew their font far past the rest of
    -- the shelf and truncated harder (user report); the paint site caps the
    -- face at this book's size while thin spines still shrink below it.
    local ref_w_dp = SpineLayout.spineWidthDp(nil) * auto_thick
    do
        local t = tonumber(opts.thickness_pct)
        if t and t >= 40 and t <= 300 and t ~= 100 then
            ref_w_dp = ref_w_dp * t / 100
        end
    end
    -- Spine text past 100%: every spine-out book thicker by its factor, so
    -- the bigger lettering fits across it (opts.text_scale, both passes).
    local text_k = SpineShelf.textThicken(opts.text_scale)
    ref_w_dp = ref_w_dp * text_k
    -- Face-out policy: which books stand cover-forward. Mode string from
    -- the chip editor's picker; the old boolean pins normalise onto it
    -- (true/nil were "favourites face out: yes", false was "no").
    -- A SET now, not one exclusive mode. faceOutSpec normalises every shape
    -- the setting has ever held, so an untouched shelf keeps its behaviour.
    local face_spec = SpineShelf.faceOutSpec(opts.face_out)
    -- Ornaments BETWEEN sections, on a grouping chip. Decided here rather
    -- than at paint time because the space has to be RESERVED: fillRows packs
    -- the row out of these gaps, so an ornament conjured later would stand on
    -- top of a book. The geometry is derived from the row height exactly as
    -- rowWidget derives it, so the width booked here is the width painted.
    local orn = nil
    if opts.row_h and opts.row_h > 0 then
        local ok_o, Orn = pcall(require, "lib/bookshelf_ornaments")
        if ok_o and Orn then
            local b     = SpineShelf.plankUnit(opts.row_h)
            local fh    = SpineShelf.plankFace(opts.row_h)
            local inset = SpineShelf.plankInset(b)
            orn = {
                mod       = Orn,
                stand_h   = math.max(1, opts.row_h - fh - inset),
                pad       = math.max(book_gap, b),
                max_below = SpineShelf.overhangReach(opts.row_h),
                -- A hanging piece's room: from the shelf above as it is
                -- drawn (the row gap less designDrop) down to this row's
                -- plank top, a front face's height kept clear of it.
                hang_room = math.max(1, (opts.row_h - fh - SpineShelf.plankSurface(opts.row_h))
                                        + (opts.hang_gap or 0)
                                        - SpineShelf.designDrop(opts.row_h)
                                        - SpineShelf.designRise(opts.row_h) - fh),
                -- The widest any piece stands by default, in a section gap,
                -- at a row end or on a bare plank (Orn.maxWidth: one stand
                -- height, so it grows with the books). A wider piece is
                -- scaled down to it, never left out. Sizing by height alone
                -- put a 3:1 pair of glasses 677px along a 1135px row
                -- (maintainer: "it looks crazy"); only a reader's own size
                -- nudge takes a piece past it, up to orn.row_end.
                budget    = Orn.maxWidth(math.max(1, opts.row_h - fh - inset),
                                         opts.content_w or 0),
            }
            -- The most a row-end piece can ever take: the whole row, for a
            -- piece a reader has scaled up (maintainer: "max width for an
            -- ornament is a full row, it can even have no books"). By
            -- default it gets orn.budget. The books make room for it, and
            -- a row left too narrow for its next book stands empty rather
            -- than overflowing (SpineLayout.fillRows, empty_ok). Derived
            -- from opts alone, so both planning passes agree on it.
            orn.row_end = (opts.content_w or 0)
            pcall(Orn.ensureTemplate)
        end
    end
    local Deck = orn and require("lib/bookshelf_ornament_deck") or nil
    local orn_level = (Deck and orn) and Deck.levelOf(orn.mod.frequency()) or "off"
    -- Width the books may use. The reservation comes off here, ONCE, so
    -- fillRows and balanceRows agree about how much room there is; give one
    -- the full width and it packs a book into the strip the other paints an
    -- ornament in.
    --
    -- Dropped entirely on a shelf too narrow to spare it. Normally the slot
    -- is sized to leave exactly `keep` behind, so this only bites when the
    -- stand-height floor above pushed it past that -- tall rows on a narrow
    -- screen, where a reservation would cost books to gain decoration.
    local content_w_books = opts.content_w or 0

    -- ── Flatten ─────────────────────────────────────────────────────────
    -- A group that carries its member records (series stack, author /
    -- genre / tag pile) is flattened: every member stands as its own
    -- spine, and the run gets a wider gap on each side so the grouping
    -- still reads on the shelf. Groups that only know their first book
    -- (folders) stay as one drillable spine.
    local _t0 = _gettime()
    local _t_hydrate, _t_look, _t_pages, _t_fav, _n_hydrated = 0, 0, 0, 0, 0
    local _t_balance, _n_balance, _r_balance = 0, 0, 0
    -- KOReader's debug-logging switch (frontend/dbg.lua), the same one that
-- turns logger.dbg into a no-op. Read once per plan.
    -- KOReader's debug-logging switch (frontend/dbg.lua), the same one that
    -- turns logger.dbg into a no-op. Read once per plan.
    local _verbose = false
    do
        local ok_d, dbg = pcall(require, "dbg")
        _verbose = ok_d and type(dbg) == "table" and dbg.is_on and true or false
    end
    --
    -- run_idx is the VISUAL run -- what gets a wider gap either side and a
    -- name badge under it. item_idx is what the CURSOR counts. They are the
    -- same thing for a group (one item, one run), but not for a shelf where
    -- the books themselves are the items and the run is a tag they share:
    -- the Home-folders source hands over books carrying the folder they live
    -- in, because a folder with more books than fit a page could never be
    -- paged through if the folder were the item (see Repo.getFolderSections).
    -- A series box in the Lay flat style stands as its books laid flat.
    local SeriesBoxes = require("lib/bookshelf_series_boxes")
    local flat = SpineShelf._flattenItems(items, function(box)
        return SeriesBoxes.styleFor(box, opts) == "flat"
    end)
    -- The newest N across this shelf's WHOLE list, worked out once: a per-book
    -- test would re-sort the library for every spine.
    -- Worked out by the CALLER from the chip's whole item list, because
    -- "the newest N" is a fact about the shelf and `flat` here is one screen
    -- of it in the render pass. A caller that hands none still gets the old
    -- answer rather than no answer, which is wrong by a screen but never
    -- blank; every caller in this plugin passes one.
    local face_recent = opts.face_recent_set
    if face_recent == nil then
        face_recent = SpineShelf.recentSet(flat, face_spec.recent)
    end
    -- What the series reasons have claimed so far; see markSeriesHeads.
    -- run_has_series is filled before the walk, since a run's first member
    -- need not be the one with a series name.
    local series_state = { run_has_series = {}, run_next = {},
                           series_first = {}, series_next = {} }
    -- Series that already had their "first unread" on an EARLIER screen
    -- (issue 458). A book on its own is marked by its series name alone, and
    -- this list is one screen of the shelf, so a series running across a page
    -- boundary used to get a second first-unread on the next page. The caller
    -- works out which series were claimed before this window
    -- (seriesClaimedBefore) and they start this screen already taken.
    for name in pairs(opts.series_next_claimed or {}) do
        series_state.series_next[name] = true
    end

    -- Resume INSIDE an item. A group bigger than a page cannot be paged
    -- through in item units, so a page that starts partway through one is
    -- given the count of spines already seen and drops them. item_idx is left
    -- alone: it still names the item in the caller's array, which is what
    -- next_item is reported in.
    local skip = tonumber(opts.skip) or 0
    if skip >= #flat then
        skip = 0            -- a stale skip past the end starts the item over
    end
    -- The entry loops below run over the FULL flat (so their result can be
    -- kept for the next page); the page's own slice is taken afterwards.
    -- The items are keyed by CONTENT, not identity: the shelf hands plan()
    -- a fresh array on every turn (the device round with an identity check
    -- said items=false, key=true on every warm plan). One identifier per
    -- item plus its member count; ~100 items, well under a millisecond.
    local ids = {}
    for i = 1, #items do
        local it = items[i]
        ids[i] = tostring(it and (it.filepath or it.key or it.id or it.label) or "?")
                 .. ":" .. tostring(it and it.books and #it.books or 0)
        if it and (it._series_box or it._series_display_books) then
            ids[i] = ids[i] .. ":" .. require("lib/bookshelf_series_boxes").signature(it)
        end
    end
    local base_key = _optsKey(opts)
    local cache_key = base_key .. "|n=" .. #flat .. "|" .. table.concat(ids, ",")
    local cached = _plan_cache
                   and _plan_cache.key == cache_key
                   and _plan_cache.entries or nil
    local derived = false
    if not cached then
        cached = _suffixEntries(_plan_cache, base_key, ids)
        derived = cached ~= nil
    end
    if _verbose then
        -- On a miss against a filled slot, the first part of the key that
        -- differs: what changed between two plans that should have shared.
        local diff = ""
        if _plan_cache and _plan_cache.key ~= cache_key then
            local a, b = {}, {}
            for part in _plan_cache.key:gmatch("[^|,]+") do a[#a + 1] = part end
            for part in cache_key:gmatch("[^|,]+") do b[#b + 1] = part end
            for i = 1, math.max(#a, #b) do
                if a[i] ~= b[i] then
                    diff = string.format(" first diff #%d: %s -> %s", i,
                        tostring(a[i]):sub(1, 60), tostring(b[i]):sub(1, 60))
                    break
                end
            end
        end
        logger.dbg(string.format(
            "[bookshelf perf] spine plan: entries %s (slot=%s key=%s)%s",
            derived and "DERIVED" or (cached and "CACHED" or "built"),
            _plan_cache and "yes" or "empty",
            tostring(_plan_cache and _plan_cache.key == cache_key), diff))
    end

    -- One read for the whole page's facts (look, count, cached status), so
    -- the per-book lookups below are table hits rather than a query each.
    -- Shelf modules (lib/bookshelf_shelf_modules) stand among the books at
    -- a width of their own: set aside from the book loop and put back at
    -- their places after it, so nothing in it has to know about them.
    local module_flats
    if cached then
        entries = cached
    else
    do
        local kept = {}
        for j = 1, #flat do
            local f = flat[j]
            if f.book and f.book.shelf_module then
                module_flats = module_flats or {}
                module_flats[#module_flats + 1] = { pos = j, f = f }
            else
                kept[#kept + 1] = f
            end
        end
        if module_flats then flat = kept end
    end
    do
        local fps = {}
        local has_series = series_state.run_has_series
        for j = 1, #flat do
            local f = flat[j]
            local bk = f and f.book
            local fp = bk and bk.filepath
            if fp then fps[#fps + 1] = fp end
            -- A series box's members too: its geometry and its read count
            -- ask each one's stored page count and status, one query each
            -- when left out (PW5, 99 MangaDex boxes: 789 lookups, 267 ms).
            if bk and bk._series_box == true and type(bk.books) == "table" then
                for _k, m in ipairs(bk.books) do
                    if m.filepath then fps[#fps + 1] = m.filepath end
                end
            end
            local sn = bk and bk.series_name
            if f and f.in_group and type(sn) == "string" and sn ~= "" then
                has_series[f.run_idx] = true
            end
        end
        SpineShelf.prefetchFacts(fps)
    end

    local ok_repo, Repo = pcall(require, "lib/bookshelf_book_repository")
    for j = 1, #flat do
        local f = flat[j]
        local bk = f.book
        local rep = bk
        if not bk.filepath then
            rep = bk.first_book or bk
        end
        -- A wrapper folder (exactly one book inside) stands on the shelf AS
        -- its book: title, author, number and thickness all come from the
        -- book record; only the tap stays a folder drill. Checked once per
        -- record, cached on it.
        local src = bk
        if bk.kind == "folder" and bk.first_book and bk.path then
            if bk._spine_single == nil then
                bk._spine_single = _folderIsSingleBook(bk.path)
            end
            if bk._spine_single then src = bk.first_book end
        end
        -- A stack member is a LIGHT stub, built from whatever the light-meta
        -- cache held when the group was assembled -- on a cold start that
        -- can predate the Calibre load, so its title can be the filename and
        -- its series number missing while the hero (full record) shows both
        -- cleanly. Hydrate once per stub from the same resolver the hero
        -- uses; the answers are written back onto the stub, which lives in
        -- the group cache, so this costs one metadata read per book ever.
        if f.in_group and bk.filepath and not bk._spine_meta_checked then
            bk._spine_meta_checked = true
            local _th = _gettime()
            -- The stubs are REBUILT on every fetch (the group cache holds
            -- shapes, not records), so a flag on the stub only dedupes
            -- within one plan. The resolver's answers live in a module map
            -- keyed by filepath -- measured before it existed: 76 full
            -- metadata builds per page turn, every page turn.
            local hyd = _hydrate_cache[bk.filepath]
            -- Only PAY the full build when the stub actually shows the
            -- stale-cache tell: a filename-shaped (or missing) title, or no
            -- author anywhere. A complete light record already carries the
            -- Calibre/Hardcover folds, its own series_num, and authors[1]
            -- serves the spine's author segment -- hydrating it changes
            -- nothing. Measured before this gate: a cold series-chip open
            -- in spine mode paid 155 unconditional builds, 3.9s of a 4.3s
            -- open on device flash.
            local stem = type(bk.filename) == "string"
                         and bk.filename:gsub("%.%w+$", "") or nil
            local complete = type(bk.title) == "string" and bk.title ~= ""
                             and bk.title ~= stem and bk.title ~= bk.filename
                             and (bk.author ~= nil
                                  or (type(bk.authors) == "table"
                                      and bk.authors[1] ~= nil)
                                  or type(bk.authors) == "string")
            if not hyd and not complete then
                _n_hydrated = _n_hydrated + 1
                pcall(function()
                    if not (ok_repo and Repo) then return end
                    -- Light record first: the series stubs are BARE (only a
                    -- filepath -- the group cache holds shapes), and the
                    -- fields this needs are all on the memoised light
                    -- record, an O(1) map hit. The full build is the
                    -- fallback for books the batch doesn't know. Measured
                    -- before: a cold series-chip open in spine mode paid
                    -- 155 unconditional FULL builds, 3.9s of a 4.3s open.
                    local full = Repo.lightMetaFor
                                 and Repo.lightMetaFor(bk.filepath) or nil
                    if not (full and full.title) and Repo.buildBookMeta then
                        full = Repo.buildBookMeta(bk.filepath,
                                                  { want_cover = false })
                    end
                    if not full then return end
                    hyd = {
                        display_title = full.display_title,
                        title         = full.title,
                        series_num    = full.series_num
                                        and tostring(full.series_num) or nil,
                        -- ...and the NAME, which isFirstInSeries needs: a
                        -- number with no series is not first of anything.
                        series_name   = full.series_name,
                        page_count    = full.page_count,
                        cover_sizetag = full.cover_sizetag,
                        author        = full.author
                                        or (type(full.authors) == "table"
                                            and full.authors[1]) or nil,
                    }
                    _hydrate_cache[bk.filepath] = hyd
                end)
            end
            if hyd then
                if hyd.display_title and hyd.display_title ~= "" then
                    bk.display_title = hyd.display_title
                end
                if hyd.title and hyd.title ~= "" then
                    bk.title = hyd.title
                end
                if (not bk.series_num or tostring(bk.series_num) == "")
                        and hyd.series_num and hyd.series_num ~= "" then
                    bk.series_num = hyd.series_num
                end
                if (not bk.series_name or bk.series_name == "")
                        and hyd.series_name and hyd.series_name ~= "" then
                    bk.series_name = hyd.series_name
                end
                if not bk.page_count and hyd.page_count then
                    bk.page_count = hyd.page_count
                end
                if not bk.cover_sizetag and hyd.cover_sizetag then
                    bk.cover_sizetag = hyd.cover_sizetag
                end
                if (not bk.author or bk.author == "") and hyd.author then
                    bk.author = hyd.author
                end
            end
            _t_hydrate = _t_hydrate + (_gettime() - _th)
        end
        local label = src.display_title or src.title or src.label
                      or bk.label or src.series_name or src.text or src.name
        if (not label or label == "") and src.filename then
            label = src.filename:gsub("%.%w+$", "")
        end
        if (not label or label == "") and type(src.filepath) == "string" then
            label = src.filepath:match("([^/]+)%.%w+$")
                    or src.filepath:match("([^/]+)$") or ""
        end
        label = label or ""
        do
            local sname = src.series_name or src.series
            if SpineShelf.seriesNamedAround(opts, f, sname) then
                label = SpineShelf.shownTitle(label, sname)
            end
        end
        local _tl = _gettime()
        local look = SpineShelf.shownLook(rep)
        _t_look = _t_look + (_gettime() - _tl)
        local _tf = _gettime()
        local fav = bk.filepath ~= nil and _isFavourite(bk.filepath)
        _t_fav = _t_fav + (_gettime() - _tf)
        -- The light record path leaves page_count nil for reflowables;
        -- the sidecar knows better and CoverProgress.decide reads it at
        -- paint time anyway for the glyphs, through the same TTL cache,
        -- so this backfill costs the page ONE sidecar read per book.
        -- Not a count a paint left on the record (CoverProgress marks those
        -- "paint"): the plan reads its own, or a page built again plans
        -- differently from its first build.
        local pages = (src._page_src ~= "paint") and src.page_count or nil
        -- BIM's own count, before this block writes others onto the record: a
        -- fixed-layout book's page count, which is layout-free (thickness).
        local bim_pages = (src._page_src == nil) and src.page_count or nil
        local thick = {}
        do
            local pp, ps, known, psrc, opened = SpineShelf.cachedProgress(src.filepath)
            if pp then
                if psrc == "stable" then thick.stable = pp
                elseif SCAN_TAGS[psrc] then thick.scan = pp
                -- Untagged, from before the tags: a book with no sidecar can
                -- only have had it from the scan or its filename.
                elseif psrc == nil and not opened then thick.scan = pp
                end
                -- Only a count fit to show goes on the record; a layout
                -- render sets the width and nothing else (shownPages).
                if SHOWN_TAGS[psrc] then pages = pages or pp end
            end
            if src.status == nil and ps then src.status = ps end
            -- A width-only count still answers "is anything known": without
            -- it every layout-scanned book would open its sidecar on every
            -- plan, for a count the sidecar does not have.
            -- An OPENED book with only a scan's count may have its own page
            -- numbers in its sidecar since, which beat the scan for width
            -- (see thicknessPages); look once a session, and a stable count
            -- found replaces the scan's in the store.
            local check_stable = thick.scan and opened and psrc ~= "stable"
                                 and not _stable_checked[src.filepath]
            if check_stable then _stable_checked[src.filepath] = true end
            -- Only while the status is unknown. A book with no count at all
            -- used to read its sidecar on EVERY plan as well, though its
            -- status was known and the sidecar unchanged (a known book with
            -- no count has none in its sidecar: a count found there is
            -- persisted with the status). 18% of a PW5 page turn. Closing the
            -- book (dropLook) or a changed sidecar (cachedProgress) clears
            -- known, so it is read again then.
            if (not known or check_stable) and src.filepath
                    and ok_repo and Repo and Repo.readProgress then
                local _tp = _gettime()
                pcall(function()
                    local _pct, st, _rating, pc, _pn, pc_src = Repo.readProgress(src.filepath)
                    -- Only when nothing better is in hand. BIM's count (the
                    -- record's own, set for fixed-layout formats) is what the
                    -- hero and the rows show, and a spine whose width came
                    -- from the sidecar's last-render figure instead read a few
                    -- pixels narrower than the same book everywhere else.
                    if pc and (not src.page_count or src._page_src == "paint") then
                        pages = pc
                        src.page_count = pc
                        src._page_src = pc_src or "render"
                    end
                    if src.status == nil then src.status = st end
                    if pc and pc_src == "stable" then
                        thick.stable = thick.stable or pc
                    end
                    -- A count the store itself supplied goes back unchanged
                    -- (nil leaves it alone), keeping its tag. So does a
                    -- filename marker's, which is free to read again: stored
                    -- as "stable" it passed for the book's own page numbers,
                    -- and a scan skipped the book as already counted.
                    local tag = (pc_src == "stable" and "stable")
                                or (pc_src == "render" and "render") or nil
                    local keep = pc_src ~= "store" and pc_src ~= "filename"
                    SpineShelf.persistProgress(src.filepath,
                        keep and pc or nil, st, tag)
                end)
                _t_pages = _t_pages + (_gettime() - _tp)
            end
            -- The tail of the ladder, owned by the repository, and the result
            -- written back onto the RECORD. The width used to take a count
            -- from the persisted store into a local and leave the record
            -- empty, so anything reading entry.page_count later saw nothing.
            if ok_repo and Repo and Repo.pageCountFor then
                pages = Repo.pageCountFor(src.filepath, pages)
            end
            if pages and not src.page_count then src.page_count = pages end
            thick.filename = ok_repo and Repo and Repo.pageCountFromFilename
                             and Repo.pageCountFromFilename(src.filepath) or nil
            thick.bim      = bim_pages
            thick.rendered = pages
            -- The glyph resolver's lazy fallback opens the sidecar whenever
            -- status is nil; a checked record with no status is a book that
            -- has genuinely never been opened.
            src._spine_status_checked = true
        end
        -- The two series reasons. Marked here rather than in _flattenItems
        -- because that runs before any status is known, and "unread" is a
        -- status question; this loop walks the list in shelf order, so the
        -- first to come up is the first on the shelf.
        SpineShelf.markSeriesHeads(f, src, series_state)
        -- Decided AFTER the status block: the "reading" mode needs
        -- src.status. Books only -- a plain folder keeps its spine.
        -- ANY reason is enough. They are not ranked: a book that is both a
        -- favourite and newly added is not more face-out than one that is
        -- only a favourite, it simply qualifies twice.
        local face_out = SpineShelf.facesOut(face_spec, f, src, fav, face_recent)
        -- Laid flat by the reader: sized as its spine, then piled with its
        -- flat neighbours by FlatStack.fold after the loop.
        local lies_flat = SpineShelf.liesFlat(face_spec, src) or nil
        -- A laid-flat series' books: always flat, never faced out.
        if f.series_stack then lies_flat, face_out = true, false end
        -- A shelf of shelves' "+ Add shelf" takes a face-out cover's place
        -- and size, as a dashed outline (see the tile branch below). A
        -- source's folder record (issue 588: a fetch-mode source on Spines)
        -- stands as its folder tile too, not as a book's spine.
        if bk.add_subshelf or bk._series_box or bk.is_opds_nav then face_out = true end
        -- facesOut is false for a flat book, so only the line above stands
        -- one up: a tile or a box keeps its own shape, never a stack's.
        if face_out then lies_flat = nil end
        if face_out and src.has_cover == nil and not src._cover_meta_tried
                and src.filepath and ok_repo and Repo and Repo.buildBookMeta then
            -- Light page records carry no has_cover, and the cover tile
            -- gates its whole cover ladder on it (the face-out rendered as
            -- the text placeholder). Enrich the record with the full
            -- metadata build, missing fields only, cover pixels still
            -- lazy-loaded by the tile.
            --
            -- Once per record: a book KOReader hasn't indexed yet still has
            -- no answer afterwards, and asking again on every plan was a
            -- metadata build per such book per page turn (PW5). A record
            -- rebuilt after its metadata changes starts without the mark.
            src._cover_meta_tried = true
            pcall(function()
                local full = _meta_memo[src.filepath]
                if not full then
                    full = Repo.buildBookMeta(src.filepath, { want_cover = false })
                    if full then _meta_memo[src.filepath] = full end
                end
                if full then
                    for k, v in pairs(full) do
                        if src[k] == nil then src[k] = v end
                    end
                end
            end)
        end
        -- The shape the book is sized from: its own, or the default on a
        -- shelf whose Book sizes is Same (bookShape).
        local aspect, shape_pages, height_aspect
        aspect, look, shape_pages, height_aspect = SpineShelf.bookShape(look,
            SpineShelf.thicknessPages(thick), opts.same_size)
        -- Size, from Arrange: this book larger or smaller than the shelf
        -- would make it, as if its row were that much taller. Never taller
        -- than the row itself.
        local size_k = SpineShelf.bookScale(opts.book_sizes, src)
        local own_budget = size_k and math.floor(budget * size_k + 0.5) or budget
        local h = math.min(budget, SpineLayout.spineHeight(own_budget, height_aspect))
        local w_dp, w, depth, face_h, true_thick
        if face_out then
            -- The page block above a face-out cover is the book's THICKNESS:
            -- the same page-count width its spine would have had (auto scale
            -- and the chip's thickness % included), capped so the cover
            -- stays the point.
            local depth_dp = SpineLayout.spineWidthDp(shape_pages) * auto_thick * (size_k or 1)
            local t = tonumber(opts.thickness_pct)
            if t and t >= 40 and t <= 300 and t ~= 100 then
                depth_dp = depth_dp * t / 100
            end
            -- The true thickness, before the block's rounding and minimum:
            -- the opening pose turns the book and shows it edge on.
            true_thick = Screen:scaleBySize(depth_dp)
            -- The visible top is the thickness foreshortened by the camera's
            -- pitch (see VIEW_SIN): a fat book shows a broad page block above
            -- its cover, a novella a sliver. Only the cover's own height caps
            -- it, so the cover stays the point.
            depth = math.floor(Screen:scaleBySize(depth_dp) * SpineShelf.VIEW_SIN)
            local d_max = math.floor(h * 0.15)
            if depth > d_max then depth = d_max end
            if depth < Screen:scaleBySize(3) then depth = Screen:scaleBySize(3) end
            -- The COVER's height, which is the book's front face, and so is
            -- exactly what this book's spine would show if it were turned the
            -- other way: the allotted height less the top edge a spine-out
            -- carves (see SpineLayout.topEdgeHeight). NOT `h - depth`: that
            -- left the cover a whole spine's top edge taller than its
            -- neighbours, because a book's thickness is far smaller than its
            -- cover width.
            face_h, w = SpineShelf.faceOutCover(own_budget, aspect, height_aspect)
            if own_budget ~= budget then
                -- Sized up past the row: the whole cover held to it.
                local full = SpineLayout.spineHeight(own_budget, height_aspect)
                if full > budget then
                    local f = budget / full
                    face_h, w = math.floor(face_h * f), math.floor(w * f)
                end
            end
            w_dp = math.floor(w / (Screen:scaleBySize(100) / 100) + 0.5)
        else
            w_dp = SpineLayout.spineWidthDp(shape_pages) * auto_thick * (size_k or 1)
            -- Per-chip thickness: a straight multiplier on top of the
            -- height-scaled width. Face-out covers are aspect-true and
            -- stay out of both.
            local t = tonumber(opts.thickness_pct)
            if t and t >= 40 and t <= 300 and t ~= 100 then
                w_dp = w_dp * t / 100
            end
            w_dp = math.max(8, w_dp * text_k)
            w = Screen:scaleBySize(w_dp)
        end
        local series_box
        if bk._series_box then
            series_box = require("lib/bookshelf_series_boxes").geometry(bk,
                { w = w, h = h, face_h = face_h, depth = depth, aspect = aspect,
                  ref_w_dp = ref_w_dp,
                  -- A shelf item of its own, as rowWidget's own_box asks:
                  -- a flat one's name goes on the shelf edge, not a band.
                  own = (f.item == bk and not f.section_label) or nil }, opts)
            w, h, face_h, depth = series_box.w, series_box.h, series_box.face_h, series_box.depth
        end
        local series_num = nil
        if src.series_num and tostring(src.series_num) ~= "" then
            series_num = tostring(src.series_num)
        end
        -- Filename-style leading index ("2 - Player of Games"): see
        -- seriesPrefix. Only inside a group, where the number means a place
        -- in the series.
        if f.in_group then
            label, series_num = SpineShelf.seriesPrefix(label, series_num)
        end
        -- The gap this spine carries on its left: none at the very start,
        -- the small gap inside a run or between loose books, the wide one
        -- whenever the item boundary being crossed involves a group -- and
        -- a face-out lifts anything smaller to FACE_GAP (see the constant),
        -- except against its own run's spines.
        local gap_before = 0
        local orn_seed = nil
        if j > 1 then
            local prev   = flat[j - 1]
            local prev_e = entries[#entries]
            local prev_face = prev_e and prev_e.face_out
            local face_gap  = Space.px(SpineShelf.FACE_GAP_DP)
            if prev.run_idx == f.run_idx then
                -- Same run: tight, unless BOTH neighbours are covers
                -- (the "All books" wall) -- covers need air.
                -- EITHER side, not both. This used to need both neighbours
                -- to be covers, so a face-out standing among its own series'
                -- spines got the tight book gap -- which was a deliberate
                -- ruling once ("that adjacency is what shows the run belongs
                -- to it") and has been reversed: a cover wants air on both
                -- sides wherever it stands (maintainer, on device, after the
                -- constant was widened and nothing appeared to change --
                -- because this branch never reached it).
                -- A series box inside a group (an author's books) is one of
                -- the run's books, not a cover: it stands at the book gap,
                -- or the group's edges read no wider than its insides
                -- (issue 620; the face gap is as wide as the group gap).
                local cover_here = face_out and not bk._series_box
                local cover_prev = prev_face and not (prev_e and prev_e.series_box)
                gap_before = (cover_here or cover_prev) and face_gap or book_gap
            else
                if prev.in_group or f.in_group then
                    gap_before = group_gap
                    -- Now and then the break between two sections widens
                    -- enough for something to stand in it. Only the seed is
                    -- noted here: the piece is dealt when the row fill
                    -- reaches this gap (see `gaps` below), so a gap further
                    -- down the list than the page never takes a card.
                    if orn then
                        orn_seed = "grp|"
                            .. tostring(prev_e and prev_e.book
                                        and prev_e.book.filepath or prev.item_idx)
                            .. "|" .. tostring(src.filepath or label or f.item_idx)
                    end
                else
                    gap_before = book_gap
                end
                if (face_out or prev_face) and gap_before < face_gap then
                    gap_before = face_gap
                end
            end
        end
        entries[#entries + 1] = {
            book = bk, item = f.item, item_idx = f.item_idx,
            run_idx = f.run_idx, section_label = f.section_label,
            w = w, h = h, w_dp = w_dp, ref_w_dp = ref_w_dp,
            look = look, depth = depth, face_h = face_h, thick = true_thick,
            -- The cover height a standard 2:3 book stands at on this row:
            -- face-out marks are sized from it, so a wide cover's glyphs
            -- match its neighbours' (its own h is shorter, see spineHeight).
            mark_ref_h = face_out and SpineShelf.faceOutCover(budget,
                SpineLayout.DEFAULT_ASPECT, SpineLayout.DEFAULT_ASPECT) or nil,
            series_box = series_box,
            binding = BookBinding.resolve(bk, src, opts),
            -- Reads right to left (manga): bound on the right.
            rtl = require("lib/bookshelf_manga").rtl(bk) or nil,
            face_out = face_out, favourite = fav, label = label,
            author = src.author or (src.authors and src.authors[1]) or nil,
            series_num = series_num, gap_before = gap_before,
            gap_base = gap_before, orn_seed = orn_seed,
            in_group = f.in_group or nil, flat = lies_flat,
        }
        -- Gated on the flag, not on logger.dbg: a disabled logger.dbg is a
        -- no-op, but its ARGUMENTS are still built, and this is a ten-field
        -- format per entry, ~1200 entries a plan, three plans a rebuild.
        if _verbose then
            logger.dbg(string.format(
                "[bookshelf perf] spine plan: %-24s w_dp=%.1f pages=%s aspect=%s rgb=%d,%d,%d sampled=%s fav=%s face_out=%s item=%d",
                label:sub(1, 24), w_dp, tostring(pages),
                tostring(aspect and string.format("%.2f", aspect)),
                look.r, look.g, look.b, tostring(look.sampled),
                tostring(fav), tostring(face_out), f.item_idx))
        end
    end

    if module_flats then
        -- Back at their places: each a face-out cover's width per unit, with
        -- a face-out's air either side (FACE_GAP) so it doesn't read as part
        -- of the books beside it.
        local unit = math.max(1, math.floor((opts.row_h or 0) * 2 / 3))
        local face_gap = Space.px(SpineShelf.FACE_GAP_DP)
        for _k, mf in ipairs(module_flats) do
            local f, m = mf.f, mf.f.book.shelf_module
            local n = math.max(1, math.floor(tonumber(m.w) or 2))
            local w = SpineShelf.moduleWidth(n, unit, opts.gap, opts.content_w)
            -- A pinned piece (an Ornament module) is sized as the shelf sizes
            -- the piece -- the same placement a dealt piece gets, the
            -- reader's Size and Height included -- and drawn as one
            -- (rowWidget), not scaled to a module's box.
            local orn_pl
            if m.module == "ornament" and m.ornament and orn then
                pcall(function()
                    for _i, pe in ipairs(orn.mod.listAll() or {}) do
                        if pe.name == m.ornament then
                            orn_pl = orn.mod.place(pe, orn.budget, orn.stand_h, {
                                max_below = orn.max_below, hang_room = orn.hang_room,
                                max_room = (opts.content_w or 0) - 2 * orn.pad })
                            break
                        end
                    end
                end)
                if orn_pl then w = orn_pl.w end
            end
            local at = math.min(mf.pos, #entries + 1)
            table.insert(entries, at, {
                book = f.book, item = f.item, item_idx = f.item_idx, run_idx = f.run_idx,
                shelf_module = m, w = w, h = opts.row_h, w_dp = w, orn_pl = orn_pl,
                look = { r = 128, g = 128, b = 128 }, label = "",
                gap_before = face_gap, gap_base = face_gap, in_group = false,
            })
            -- gap_base as well as gap_before: the row layout starts every
            -- entry's gap from gap_base, so raising gap_before alone was
            -- undone and the book after a module stood against it.
            local nxt = entries[at + 1]
            if nxt and (nxt.gap_base or 0) < face_gap then nxt.gap_base = face_gap end
            if nxt and (nxt.gap_before or 0) < face_gap then nxt.gap_before = face_gap end
        end
    end
    -- Runs of flat books pile into stacks, one entry each, so a stack pages
    -- as a unit. Inside the cached block: the cache holds folded entries.
    -- A laid-flat series (series_stack) piles too, with no flat book set.
    local any_stacked = false
    for k = 1, #flat do if flat[k].series_stack then any_stacked = true break end end
    if any_stacked or (type(face_spec.flat) == "table" and next(face_spec.flat)) then
        local FlatStack = require("lib/bookshelf_flat_stack")
        entries = FlatStack.fold(entries, FlatStack.stackLimit(opts.row_h or 0,
            SpineShelf.stackHeadroom(opts.row_h, opts.hang_gap)))
    end
    -- Leaning books, decided on the whole list once the stacks are piled and
    -- kept with it, their room in the gaps the fill packs with (leanBase).
    if opts.lean then SpineShelf.leanBase(entries) end
    if _n_hydrated == 0 then
        _plan_cache = { key = cache_key, entries = entries, base = base_key, ids = ids }
    end
    end -- cached
    -- The page's slice. Entries carry no page-relative state: a row start
    -- drops its leading gap in the layout, and next_skip is derived below
    -- from skip itself.
    local lean_in = 0
    -- The books of this item already behind the page, for the footer's range
    -- (skip counts spines, and a stack is one of those).
    local skip_books = 0
    if skip > 0 then
        skip_books = require("lib/bookshelf_flat_stack").booksIn(entries, skip)
        -- A right lean of the last book left behind rests on the page's
        -- first, whose gap holds its room (leanRows takes it back out).
        local cut = opts.lean and entries[skip]
        if cut and cut.lean_base and cut.lean_base.side > 0 then lean_in = cut.lean_base.gap end
        local sliced = {}
        for j = skip + 1, #entries do sliced[#sliced + 1] = entries[j] end
        entries = sliced
    end
    -- Rows per page, and whether this plan is the whole-chip pagination pass
    -- (the render plans one page): the deck's hooks count shelves and pages
    -- from them the same way in both.
    local per_page = tonumber(opts.rows_per_page)
        or (opts.n_rows and opts.n_rows < math.huge and opts.n_rows) or 1
    if per_page < 1 then per_page = 1 end
    local paginating = not (opts.n_rows and opts.n_rows < math.huge)
    local widths = {}
    for i = 1, #entries do widths[i] = entries[i].w end
    -- Every ornament is dealt through the deck's hooks (see
    -- lib/bookshelf_ornament_deck: which slots hold a piece is the level's
    -- pattern, which piece is the saved order). One implementation for both
    -- passes, so the render and the page map cannot decide differently.
    -- The shelf's own deck (opts.orn_shelf, its chip id), dealt from the
    -- shelf's own pool: its theme's pieces, none on Plain, else the
    -- reader's own collection (TP.ornamentsFor).
    local TP = require("lib/bookshelf_theme_pack")
    if Deck and orn and orn_level ~= "off" then Deck.sync(orn.mod.listAll(), opts.orn_shelf) end
    local cards = (Deck and orn and orn_level ~= "off")
        and Deck.order(orn.mod.listFor(TP.ornamentsFor(opts.orn_shelf)), opts.orn_shelf) or {}
    -- A piece pinned to this shelf (an Ornament module among its books) is
    -- out of its deal: it stands where it was pinned, not twice.
    pcall(function()
        local tab = require("lib/bookshelf_tab_model").getById(opts.orn_shelf)
        local pinned = {}
        for _i, m in ipairs(require("lib/bookshelf_shelf_modules").list(tab) or {}) do
            if m.module == "ornament" and m.ornament then pinned[m.ornament] = true end
        end
        if next(pinned) then
            local kept = {}
            for _i, c in ipairs(cards) do if not pinned[c.name] then kept[#kept + 1] = c end end
            cards = kept
        end
    end)
    -- cap: the most width the piece may take (the deck's squeeze, for a row
    -- that must also seat a book); caps a reader's scale nudge as well.
    local function size(kind, e, deal_no, cap)
        local o = { max_below = orn.max_below, hang_room = orn.hang_room }
        if kind == "rowend" or kind == "bare" then
            o.max_room = orn.row_end - 2 * orn.pad
        else
            o.max_room = (opts.content_w or 0) - 2 * orn.pad
        end
        local budget = orn.budget
        if cap then
            budget = math.min(budget, cap)
            o.max_room = math.min(o.max_room, cap)
        end
        return orn.mod.place(e, budget, orn.stand_h, o, deal_no)
    end
    local function space(kind, pl)
        if kind == "rowend" then return SpineShelf.rowEndRoom(orn and orn.pad or 0, pl) end
        local p = SpineShelf.ornPad(orn and orn.pad or 0, pl)
        if kind == "lead" then return pl.w + p end
        return pl.w + 2 * p
    end
    -- pageKey(i): the page's first book, as the widget names a cursor: the
    -- item index and how many of that item's books came before it.
    local function pageKey(i)
        local e = entries[i]
        local k, j = 0, i - 1
        while j >= 1 and entries[j].item_idx == e.item_idx do k = k + 1; j = j - 1 end
        if j == 0 then k = k + skip end
        return tostring(e.item_idx) .. ":" .. tostring(k)
    end
    local hk = Deck and orn and Deck.fillHooks({
        dealer = Deck.dealer(Deck.copyState(opts.orn_state), cards),
        level = (#cards > 0) and orn_level or "off",
        -- The shelf's own seed: where the pieces stand varies page to page,
        -- the same way every visit (lib/bookshelf_ornament_deck). A drill-in
        -- adds its own (BookshelfWidget:_ornDrill), so its pieces stand
        -- elsewhere than the shelf's top level and other drill-ins'.
        seed = orn.mod.hash(tostring(opts.orn_shelf or "")
                            .. (opts.orn_drill and ("|" .. opts.orn_drill) or "")),
        entries = entries, paginating = paginating, per_page = per_page,
        n_rows = opts.n_rows, content_w = content_w_books,
        size = size, space = space, pageKey = pageKey,
    }) or nil
    local rows
    if hk then
        -- A pinned piece keeps its row: the dealt end piece gives way to it.
        hk.keep = function(i) return entries[i] and entries[i].orn_pl ~= nil end
        -- A shelf module at a row's start claims the row: its dealt end
        -- piece gives way rather than stand alone and push the module down
        -- (a full-row module left page 1 with no books; maintainer).
        hk.claims = function(i)
            local e = entries[i]
            return e ~= nil and e.shelf_module ~= nil and e.orn_pl == nil
        end
        rows = SpineLayout.fillRows(widths, hk.avail, hk.gaps, hk.empty_ok, hk)
    else
        local g = {}
        for i = 1, #entries do
            g[i] = entries[i].gap_base or 0
            entries[i].gap_before, entries[i].ornament, entries[i].lead_ornament = g[i], nil, nil
        end
        rows = SpineLayout.fillRows(widths, content_w_books, g)
    end
    while #rows > (opts.n_rows or 1) do table.remove(rows) end
    -- The balancer re-breaks the same books: it deals nothing.
    if hk then hk.stop() end
    -- Even the shelves out. The fill has decided WHICH books are on this page
    -- -- greedy packs the most it can, and the cursor step, the page map and
    -- the footer range are all built on that -- so this re-breaks the SAME
    -- run of books across the SAME rows, purely to share the slack out. Rows
    -- are painted centred, so without it sixteen books on a two-row shelf
    -- read as fifteen books and one marooned mid-plank. run_idx tells the
    -- balancer where the sections are, so a series or a folder resists being
    -- cut in half; on a chip with no grouping every book is its own run and
    -- the preference costs nothing.
    -- Balance the rows a PAGE will show. A caller planning every row of the
    -- chip (n_rows = math.huge, for pagination) says balance = false; the
    -- cap is a backstop, since the DP is rows x books and the visible shelf
    -- never has more than a handful of rows.
    -- An empty row is a row the balancer cannot speak about: it re-breaks a
    -- run of books across a fixed number of rows and has no way to express
    -- "this one holds none". Keep the greedy break in that case.
    local has_empty = false
    for r = 1, #rows do if rows[r].empty then has_empty = true break end end
    if #rows > 1 and opts.balance ~= false and #rows <= 8 and not has_empty then
        local runs = {}
        for i = 1, #entries do runs[i] = entries[i].run_idx end
        local _tb = _gettime()
        _n_balance, _r_balance = rows[#rows].last, #rows
        -- The widths the fill committed, and the pieces' constraints: a
        -- mid-row piece's boundary may not start a row (its width is only
        -- right mid-row), a lead piece's book must.
        local fin_gaps, fin_lead, fin_nb, fin_fixed = {}, nil, nil, nil
        if hk then
            fin_gaps, fin_lead, fin_nb, fin_fixed = hk.final()
        else
            for i = 1, #entries do fin_gaps[i] = entries[i].gap_before or 0 end
        end
        local even = SpineLayout.balanceRows(widths, hk and hk.avail or content_w_books, fin_gaps,
                                             rows[#rows].last, #rows,
                                             { runs = runs,
                                               lead = fin_lead, no_break = fin_nb, fixed = fin_fixed })
        _t_balance = _gettime() - _tb
        if even then rows = even end
    end
    if hk then for r = 1, #rows do rows[r].ornament = hk.row_orn[r] end end
    -- Leaning books: the leans these rows keep, and the room of the rest
    -- given back (leanRows); and the books at the ends of runs lean more
    -- often, in what room their row has spare: the width the fill allowed
    -- it, less its end piece and a section's piece before its first book.
    if opts.lean then
        SpineShelf.leanRows(entries, rows, lean_in, function(r, row)
            local cap = content_w_books
            if row.ornament then cap = cap - space("rowend", row.ornament) end
            local fe = entries[row.first]
            if fe and fe.lead_ornament then cap = cap - space("lead", fe.lead_ornament) end
            return cap
        end)
    end

    -- shown is in ITEM units (what the cursor counts): the last item whose
    -- spines ALL made it onto the page. Kept for the callers that still speak
    -- item units.
    --
    -- next_item / next_skip say where the NEXT page begins, and they exist
    -- because item units alone CANNOT express it. A group bigger than one page
    -- is a single item, so "how many items did this page finish?" is zero for
    -- it -- and the floor of one that used to paper over that meant the cursor
    -- stepped past the WHOLE group. Every book after the first pageful of a
    -- large genre or author was unreachable, forwards and backwards alike.
    --
    -- The next page now resumes INSIDE the item, next_skip spines in.
    local shown, next_item, next_skip = 0, nil, 0
    if #rows > 0 and rows[#rows].last >= 1 then
        local last_entry = rows[#rows].last
        local last_item  = entries[last_entry].item_idx
        local after      = entries[last_entry + 1]
        local fully      = (after == nil) or after.item_idx ~= last_item
        -- A stack is one entry over several items: it ends on its last book.
        if fully and entries[last_entry].item_idx_last then
            last_item = entries[last_entry].item_idx_last
        end
        shown = fully and last_item or (last_item - 1)
        if shown < 1 then shown = 1 end
        if after then
            next_item = after.item_idx
            if not fully then
                -- How many of this item's spines this page showed, so the
                -- next one carries on instead of starting the group again.
                local k, j = 0, last_entry
                while j >= 1 and entries[j].item_idx == next_item do
                    k = k + 1
                    j = j - 1
                end
                -- Walked off the start: the item was already part-consumed
                -- before this page, so those spines count too.
                if j == 0 then k = k + skip end
                next_skip = k
            end
        else
            -- The whole window fit. The caller knows whether more items
            -- exist; this just names the one after the last.
            next_item = last_item + 1
        end
    end
    local bare = {}
    if hk and not paginating and #rows < (opts.n_rows or 1) then
        bare = hk.bare(#rows + 1, opts.n_rows or 1)
    end
    _flushLooks()
    SpineShelf._last_plan = {
        total_ms   = (_gettime() - _t0) * 1000,
        entries    = #entries,
        hydrate_ms = _t_hydrate * 1000,
        hydrated   = _n_hydrated,
        look_ms    = _t_look * 1000,
        pages_ms   = _t_pages * 1000,
    }
    logger.dbg(string.format(
        "[bookshelf perf] spine plan TOTAL=%.0fms entries=%d hydrate=%.0fms/%d look=%.0fms pages=%.0fms fav=%.0fms balance=%.0fms/%d/%d",
        (_gettime() - _t0) * 1000, #entries, _t_hydrate * 1000, _n_hydrated,
        _t_look * 1000, _t_pages * 1000, _t_fav * 1000,
        _t_balance * 1000, _n_balance, _r_balance))
    -- Closed only if this plan opened it: inside a rebuild or a page turn the
    -- widget holds it open for the rest of its run (_ornScanWindow).
    if OrnScan and OrnScan.allowRecent and not orn_scan_was_open then OrnScan.allowRecent(false) end
    return { entries = entries, rows = rows, shown = shown,
             next_item = next_item, next_skip = next_skip,
             skip_books = skip_books,
             -- Where the deck stands after this plan's rows (the next page
             -- starts here), every page's start (paginating), and the
             -- pieces for the empty planks under the last books (render).
             orn_end = hk and Deck.copyState(hk.state()) or nil,
             page_orn = hk and hk.page_orn or {},
             bare = bare }
end

-- ── Row widget ──────────────────────────────────────────────────────────────
--
-- rowWidget(opts) -> a width × height widget: shelf plank across the base,
-- spines stood on it. opts: plan, row (a {first,last} slice or nil for an
-- empty row), width, height, gap, on_book_tap/on_book_hold/on_book_open.
-- ornamentY(pl, stand_h, opts) -> the y (row coordinates) a placement's top
-- goes at. The anchor pins the piece: "bottom" stands it on this row's plank
-- (the file's overhang below its feet), "top" puts the top of the DRAWING
-- (pl.content_top skips the file's transparent top room) against the
-- underside of the plank above, which is the row gap above this row's top
-- (lift_headroom, one hairline kept back), whatever the sizes. The offset
-- (pl.offset, the piece's height) moves it from there by a share of the stand
-- height, + up, so a step is the same distance for every piece (maintainer:
-- a share of the room left above a piece shrank to nothing for a tall one).
-- Below the plank it dangles in front of its own; above the shelf above it
-- goes behind that shelf.
function SpineShelf.ornamentY(pl, stand_h, opts)
    local off = math.floor((pl.offset or 0) * stand_h + 0.5)
    if pl.anchor == "top" then
        local meet_top = -((opts and opts.lift_headroom or 0) + Screen:scaleBySize(2)) - (pl.content_top or 0)
        -- Under the shelf above as it is DRAWN: a plank design may carry its
        -- apron or a deeper front below the nominal plank (designDrop). Not
        -- on a page's first row, which hangs from the top panel.
        if opts and (opts.row_index or 1) > 1 and opts.height then
            meet_top = meet_top + SpineShelf.designDrop(opts.height)
        end
        -- Never raised into the shelf it hangs from: a hanging piece only
        -- lowers (sizeFor keeps it clear of the plank below).
        return meet_top - math.min(off, 0)
    end
    return stand_h - pl.above - off
end

-- behindAbove(pl, y, opts) -> is the piece painted by the row ABOVE, before
-- its plank (BookshelfWidget:_hangUnder), so that shelf is in front of it?
-- A hanging piece always is; so is one whose top (y, in its own row) rises
-- above its row, a large piece standing tall (maintainer: "they should
-- always go behind/under the shelf above", as the hanging ones do). Not on a
-- page's first row: nothing above to go behind, so it stays in its own row.
function SpineShelf.behindAbove(pl, y, opts)
    if (opts and opts.row_index or 1) <= 1 then return false end
    return (y or 0) < 0
end

-- ownRowPart(w_, Orn) -> for a STANDING piece that rises above its row (and
-- so is painted whole by the row above, behind that shelf), a second copy
-- cropped to its own row, which that row paints in front of its own plank
-- as it always did. nil for a hanging piece (behind both, as it should be)
-- or one that does not rise. Without it, growing a piece past its row's top
-- popped it behind its own shelf too (device report).
function SpineShelf.ownRowPart(w_, Orn)
    local pl = w_.placement
    if not pl then return nil end
    local off = w_.overlap_offset or { 0, 0 }
    local rise = -(off[2] or 0)
    if rise <= 0 or rise >= (pl.h or 0) then return nil end
    local part = setmetatable({ crop = { x = 0, y = rise, w = pl.w, h = pl.h - rise } }, { __index = pl })
    local c = Orn.Ornament:new{ placement = part, night = w_.night }
    c.overlap_offset = { off[1], 0 }
    -- The copy answers a long-press as the piece: "Pin here" reads where the
    -- piece stands from it (pin_after_idx, set on the piece by its row).
    c._pin_of = w_
    return c
end

-- noteOrn(list, w_, opts, part): a piece the widget may still have to move,
-- remembered with the row gap it was placed against, for
-- BookshelfWidget:_hangUnder: one anchored to the top, placed against the
-- layout's nominal gap (t = 1: it follows the real gap all the way), and one
-- lowered below its plank, which may dangle into the row beneath (dangle).
-- pinAfter(entries, i, side) -> where "Pin here" stands a piece found before
-- (side "before") or after (side "after") entries[i]: the plan item index it
-- would stand after, or nil when that isn't a boundary between items -- on a
-- grouped shelf a row may start or end inside a group, and a shelf module
-- stands only between items, so it would land at the group's far end.
function SpineShelf.pinAfter(entries, i, side)
    local e = entries and entries[i]
    if not (e and e.item_idx) then return nil end
    if side == "before" then
        local prev = entries[i - 1]
        if prev and prev.item_idx == e.item_idx then return nil end
        return e.item_idx - 1
    end
    local nxt = entries[i + 1]
    if nxt and nxt.item_idx == e.item_idx then return nil end
    -- A stack spans several items: after it means after its last book.
    return e.item_idx_last or e.item_idx
end

function SpineShelf.noteOrn(list, w_, opts, part)
    local pl = w_.placement
    if not pl then return end
    local top = pl.anchor == "top"
    local dangle = not top and (pl.offset or 0) < 0
    if not (top or dangle) then return end
    list[#list + 1] = { w = w_, t = top and 1 or 0, dangle = dangle, part = part, rh = opts.height,
                        gap = (opts.lift_headroom or 0) + Screen:scaleBySize(2) }
end

-- ornPad(base, pl) -> the room each side of a placed piece: the shelf's own
-- pad plus the piece's padding (ornaments.json, px).
-- A negative padding may take the piece behind the books beside it.
function SpineShelf.ornPad(base, pl)
    -- Negative padding may take the piece behind the books beside it (they
    -- paint over it, see rowWidget), down to half its width: past that the
    -- room it asks for would turn negative (maintainer).
    return math.max(-math.floor((pl and pl.w or 0) / 2), (base or 0) + (pl and pl.pad_px or 0))
end

-- rowEndRoom(base, pl) -> the width a row-end piece takes from its row: its
-- own, its padding on the books' side, and on the shelf-end side the padding
-- only when it is positive. Negative padding cannot reach past the end of the
-- shelf, so the piece stands flush there and tucks into the books instead
-- (device report: a -20% moth left room on the left and pushed the far book
-- off the shelf, because the plan counted the padding twice and the row once).
-- The plan's reserve and the row's are this one function.
function SpineShelf.rowEndRoom(base, pl)
    local p = SpineShelf.ornPad(base, pl)
    return (pl and pl.w or 0) + math.max(0, p) + p
end

-- ornamentRow(opts) -> a row of pieces alone on a plank (the pack editor,
-- lib/bookshelf_pack_editor), built from the same parts as rowWidget's: the
-- plank, its design, each piece at its own height (ornamentY), a name badge
-- under each. opts: width, height, row_index, lift_headroom, items = {
-- { pl = placement (Ornaments.place), x = left edge, label = text }, ... }.
-- Returns the row and the pieces that go behind the shelf above (behindAbove),
-- for the caller to paint before that row, as BookshelfWidget:_hangUnder does.
function SpineShelf.ornamentRow(opts)
    local OverlapGroup = require("ui/widget/overlapgroup")
    local Orn = require("lib/bookshelf_ornaments")
    local w, h = opts.width, opts.height
    local fh      = SpineShelf.plankFace(h)
    local inset   = SpineShelf.plankInset(SpineShelf.plankUnit(h))
    local stand_h = math.max(1, h - fh - inset)
    -- A pack's plank design covers the plank, so the colour plank is not
    -- painted under it (its transparent parts show the row's ground).
    local design = SpineShelf.plankDesignWidget(w, h)
    local kids = { dimen = Geom:new{ w = w, h = h },
                   design or ShelfPlank:new{ dimen = Geom:new{ w = w, h = h } } }
    local hanging, spans = {}, {}
    for _i, it in ipairs(opts.items or {}) do
        local pl = it.pl
        local w_ = Orn.Ornament:new{ placement = pl, night = _nightMode() }
        w_.overlap_offset = { it.x, SpineShelf.ornamentY(pl, stand_h, opts) }
        if SpineShelf.behindAbove(pl, w_.overlap_offset[2], opts) then
            hanging[#hanging + 1] = w_
            local part = SpineShelf.ownRowPart(w_, Orn)
            if part then kids[#kids + 1] = part end
        else
            kids[#kids + 1] = w_
        end
        if it.label and it.badge_w then
            spans[#spans + 1] = { x = it.x + math.floor((pl.w - it.badge_w) / 2),
                                  w = it.badge_w, label = it.label }
        end
    end
    if #spans > 0 then
        kids[#kids + 1] = ShelfBadges:new{ dimen = Geom:new{ w = w, h = h }, spans = spans }
    end
    return OverlapGroup:new(kids), hanging, stand_h
end

-- moduleWidth(n, unit, gap, content_w) -> a shelf module's width on a spine
-- row: n face-out widths (unit) and the gaps between, never wider than the
-- row (content_w). Wider, it fitted no row: it stood alone on the next and
-- the page ended at it, with no spines (a 4-wide module on tall rows). A
-- cover shelf caps its modules at the row's slots the same way.
function SpineShelf.moduleWidth(n, unit, gap, content_w)
    local w = n * unit + (n - 1) * (gap or 0)
    if content_w and content_w > 0 then w = math.min(w, content_w) end
    return w
end

-- _bareModule(m) -> true for a module drawn with no card behind it.
function SpineShelf._bareModule(m)
    local ok, def = pcall(function()
        return require("lib/bookshelf_start_menu_modules").get(m.module)
    end)
    return ok and def and def.bare == true or false
end

-- _pinnedPieceTile(e, stand_h, opts) -> a pinned piece: drawn as the shelf
-- draws a piece (Orn.Ornament, standing at SpineShelf.ornamentY), in a tile
-- as wide as the piece and as tall as the row. A long-press opens its module
-- menu (it is a module), not the ornament menu; the module menu and its
-- swipes find it through _spine_module_cells.
-- _noteKeyOrn(opts, w_): a dealt piece that can be pinned is a stop for the
-- keys' cursor on the shelf (BookshelfWidget:_noteKeyOrn), its long-press
-- menu reached from the keys.
function SpineShelf._noteKeyOrn(opts, w_)
    if opts and opts.bw and opts.bw._noteKeyOrn and w_ and w_.pin_after_idx then
        opts.bw:_noteKeyOrn(w_)
    end
end

function SpineShelf._pinnedPieceTile(e, stand_h, opts)
    local Orn = require("lib/bookshelf_ornaments")
    local OverlapGroup = require("ui/widget/overlapgroup")
    local pl = e.orn_pl
    local w_ = Orn.Ornament:new{ placement = pl, night = _nightMode() }
    w_.overlap_offset = { math.floor((e.w - pl.w) / 2), SpineShelf.ornamentY(pl, stand_h, opts) }
    local m, bw = e.shelf_module, opts.bw
    if bw and m and m.id then
        w_.hold_fn = function()
            if bw._spineModuleMenu then bw:_spineModuleMenu(m) end
            return true
        end
        bw._spine_module_cells = bw._spine_module_cells or setmetatable({}, { __mode = "v" })
        bw._spine_module_cells[m.id] = w_
        -- The keys' ring while their cursor is on it.
        w_.key_focus = function()
            local cm = bw._cursorModule and bw:_cursorModule()
            return cm ~= nil and cm.id == m.id
        end
    end
    return OverlapGroup:new{ dimen = Geom:new{ w = e.w, h = opts.height or stand_h },
                             allow_mirroring = false, w_ }
end

-- _moduleTile(e, stand_h, opts, push) -> a shelf module standing on the
-- plank: its cell (HeroModules._makeCell), e.w wide, pushed back like a
-- face-out cover. It never lifts (selection doesn't apply), so it takes the
-- whole stand bar a hair of headroom, and records what it drew for the shadow.
function SpineShelf._moduleTile(e, stand_h, opts, push)
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan  = require("ui/widget/verticalspan")
    push = push or 0
    local top = Screen:scaleBySize(4)
    local cell_h = math.max(1, stand_h - push - top)
    e._drawn_h = cell_h
    local cell
    pcall(function()
        local HeroModules = require("lib/bookshelf_hero_modules")
        if opts.bw then HeroModules._applyPalette(opts.bw) end
        cell = HeroModules._makeCell(opts.bw, e.shelf_module, e.w, cell_h, 100, false, false)
    end)
    cell = cell or Widget:new{ dimen = Geom:new{ w = e.w, h = cell_h } }
    -- Where the module stands, once painted: its long-press menu opens
    -- beside it rather than over it (BookshelfWidget:_spineModuleMenu).
    if opts.bw and e.shelf_module and e.shelf_module.id then
        opts.bw._spine_module_cells = opts.bw._spine_module_cells or setmetatable({}, { __mode = "v" })
        opts.bw._spine_module_cells[e.shelf_module.id] = cell
        -- The keys' ring while their cursor is on it, decided as it paints.
        local bw, id, paint = opts.bw, e.shelf_module.id, cell.paintTo
        cell.paintTo = function(c, bb, x, y)
            paint(c, bb, x, y)
            local cm = bw._cursorModule and bw:_cursorModule()
            if cm and cm.id == id then bw:_paintKeyRing(bb, x, y, c:getSize()) end
        end
    end
    return VerticalGroup:new{ align = "left",
        VerticalSpan:new{ width = top }, cell,
        VerticalSpan:new{ width = push + math.max(0, (opts.height or stand_h) - stand_h) } }
end

-- _leanShape(x, w, h, deg): Lean.shape, memoised on its arguments as
-- passed. A page turn back builds the same rows again, so it hits; the
-- shape is only read downstream (the recess; a plain page copies it). The
-- memo empties past SHAPE_MEMO_MAX entries.
local SHAPE_MEMO_MAX = 512
local _shape_memo, _shape_memo_n = {}, 0
local function _leanShape(x, w, h, deg)
    -- (x * 4096 + w) * 4096 + h is exact in a double for whole px below 4096.
    if not (deg and x == math.floor(x) and w == math.floor(w) and h == math.floor(h)
            and w >= 0 and w < 4096 and h >= 0 and h < 4096) then
        return require("lib/bookshelf_lean").shape(x, w, h, deg)
    end
    local k = (x * 4096 + w) * 4096 + h
    local by = _shape_memo[deg]
    local hit = by and by[k]
    if hit ~= nil then return hit or nil end
    if _shape_memo_n >= SHAPE_MEMO_MAX then
        _shape_memo, _shape_memo_n = {}, 0
        by = nil
    end
    if not by then by = {}; _shape_memo[deg] = by end
    local shape = require("lib/bookshelf_lean").shape(x, w, h, deg)
    by[k] = shape or false
    _shape_memo_n = _shape_memo_n + 1
    return shape
end

-- LeanLayer: a row's lean layer (Untidy shelf: Spines), painted
-- right after its books. A slot that must paint after the books beside it
-- puts its paint off to it (SpineBookSlot:paintTo): a leaning book, so the
-- book it rests on is there before it, then a lifted book one of them rests
-- on, which stands in front of it.
local LeanLayer = Widget:extend{ is_lean_layer = true }

function LeanLayer:defer(slot, bb, x, y)
    local q = self.queue
    -- One entry a slot: a later paint replaces one left from a paint that
    -- never reached the layer, or a book left queued for the same buffer
    -- would paint twice over itself and darken its anti-aliased edges.
    for _i, it in ipairs(q) do
        if it.slot == slot then
            it.bb, it.x, it.y = bb, x, y
            return
        end
    end
    q[#q + 1] = { slot = slot, bb = bb, x = x, y = y }
end

function LeanLayer:paintTo(bb)
    local q = self.queue
    if #q == 0 then return end
    self.queue = {}
    for pass = 1, 2 do
        for _i, it in ipairs(q) do
            local s = it.slot
            -- Only this paint's: one left from a paint that never reached the
            -- layer may name a buffer gone since (a page turn's scratch).
            if it.bb == bb and (s:_leaning() ~= nil) == (pass == 1) then
                -- Put back even when the paint fails, or the slot would
                -- paint itself on the spot ever after, under its support.
                s._from_layer = true
                local ok, err = pcall(s.paintTo, s, it.bb, it.x, it.y)
                s._from_layer = nil
                if not ok then error(err, 0) end
            end
        end
    end
end

-- opts.no_pin: the row is in a Shelf module, whose pieces are dealt for the
-- module, so none offers "Pin here" (it would pin to the main shelf).
-- opts.twist_stacks: the shelf's Untidy shelf: Stacks (twistFor):
-- its loose stacks' books rest twisted; a box set laid flat stays square.
function SpineShelf.rowWidget(opts)
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan  = require("ui/widget/horizontalspan")
    local OverlapGroup    = require("ui/widget/overlapgroup")

    local dimen = Geom:new{ w = opts.width, h = opts.height }
    -- A pack's plank design covers the plank, so the colour plank is not
    -- painted under it (its transparent parts show the row's ground).
    local design = SpineShelf.plankDesignWidget(opts.width, opts.height)
    local plank = design or ShelfPlank:new{ dimen = Geom:new{ w = opts.width, h = opts.height },
                                            keep_ground = opts.keep_ground }
    if not opts.row then
        -- A bare plank under the last books takes a piece when its shelf's
        -- turn comes round, like any other shelf (user ask: an empty shelf
        -- looked unfinished). Dealt by the plan (plan.bare), after the books.
        local ornament
        pcall(function()
            local pl = opts.bare_piece
            if not pl then return end
            local Orn     = require("lib/bookshelf_ornaments")
            local b       = SpineShelf.plankUnit(opts.height)
            local fh      = SpineShelf.plankFace(opts.height)
            local inset   = SpineShelf.plankInset(b)
            local stand_h = math.max(1, opts.height - fh - inset)
            local margin  = SpineShelf.endMargin(opts.height)
            -- At the shelf end its turn gave it (the deck's alternating side).
            local x = (pl.side == "left") and margin or (opts.width - margin - pl.w)
            local w_ = Orn.Ornament:new{ placement = pl, night = _nightMode() }
            w_.overlap_offset = { x, SpineShelf.ornamentY(pl, stand_h, opts) }
            -- Past the last book: "Pin here" stands it after all of them.
            if not opts.no_pin then w_.pin_after_idx = math.huge end
            SpineShelf._noteKeyOrn(opts, w_)
            ornament = w_
        end)
        local kids = { dimen = dimen, plank }
        local hanging = {}
        local orn_list = {}
        if ornament and SpineShelf.behindAbove(ornament.placement, ornament.overlap_offset[2], opts) then
            hanging[1] = ornament
            local part = SpineShelf.ownRowPart(ornament, require("lib/bookshelf_ornaments"))
            if part then kids[#kids + 1] = part end
            SpineShelf.noteOrn(orn_list, ornament, opts, part)
        elseif ornament then
            kids[#kids + 1] = ornament
            SpineShelf.noteOrn(orn_list, ornament, opts)
        end
        local g = OverlapGroup:new(kids)
        g._hanging, g._orn_list = hanging, orn_list
        return g
    end

    -- Books stand ON the plank's top surface, a step back from the lip:
    -- their feet sit one inset above the front-top edge, so a strip of
    -- surface shows in FRONT of them, the front face drops below that,
    -- and the rest of the surface rises behind (all painted by ShelfPlank
    -- underneath this group).
    local b = SpineShelf.plankUnit(opts.height)
    local fh = SpineShelf.plankFace(opts.height)
    local inset = SpineShelf.plankInset(b)
    -- Stashed for the three painters that reproduce the plank's bands
    -- from a descriptor rather than from the row.
    local surf = SpineShelf.plankSurface(opts.height)
    local stand_h = math.max(1, opts.height - fh - inset)
    local group = HorizontalGroup:new{ align = "top" }
    -- Under a right-to-left UI the group lays the row out mirrored, and the
    -- row group stands it at the row's right end: an entry laid out at
    -- cursor c, w wide, is drawn at width - c - w. What is drawn with a book
    -- but not by the group (its recess columns, the room beside a stack, the
    -- side a lean tips to) goes where the book is drawn.
    local mirrored = false
    pcall(function() mirrored = require("ui/bidi").mirroredUILayout() and true or false end)
    local function drawnX(c, w) return mirrored and (opts.width - c - w) or c end
    -- The shelf-order side (stackRoom's) drawn on the left and on the right.
    local side_l, side_r = "left", "right"
    if mirrored then side_l, side_r = "right", "left" end
    -- Books stand CENTRED on their plank (user ruling, made obvious by the
    -- all-face-out wall: left-aligned rows left all the slack ragged on the
    -- right). The lead span absorbs half the row's leftover, floored at the
    -- end margin so books never reach the shelf's ends -- an overwide
    -- single book keeps the old left anchor and clips right as before.
    -- Spine colors: the row's spines coloured by their place along it (or
    -- given back their covers' colours). Before anything paints.
    require("lib/bookshelf_spine_colors").apply(opts.plan.entries,
        opts.row.first, opts.row.last, opts.spine_colors)
    local content_w = 0
    for i = opts.row.first, opts.row.last do
        local e = opts.plan.entries[i]
        if e then
            content_w = content_w + e.w
            if i > opts.row.first then
                content_w = content_w + (e.gap_before or opts.gap)
            end
        end
    end
    -- A section's piece whose boundary fell at this row's start (the deck's
    -- lead piece) stands before the first book, in room the plan gave it.
    local first_e  = opts.plan.entries[opts.row.first]
    local lead_pl  = first_e and first_e.lead_ornament
    local lead_pad = math.max(opts.gap or 0, SpineShelf.plankUnit(opts.height))
    if lead_pl then content_w = content_w + lead_pl.w + SpineShelf.ornPad(lead_pad, lead_pl) end
    -- With a row-end piece decided by the plan, the piece takes exactly its
    -- width (plus the pad) at its end and the books centre in what is left;
    -- otherwise the books centre in the whole row as they always did.
    local lead
    do
        local margin0 = SpineShelf.endMargin(opts.height)
        local rowo = opts.row and opts.row.ornament
        if rowo then
            local pad_o   = math.max(opts.gap or 0, SpineShelf.plankUnit(opts.height))
            local reserve = SpineShelf.rowEndRoom(pad_o, rowo)
            local span    = opts.width - 2 * margin0 - reserve
            lead = margin0 + (rowo.side == "left" and reserve or 0)
                   + math.max(0, math.floor((span - content_w) / 2))
        else
            lead = math.max(margin0, math.floor((opts.width - content_w) / 2))
        end
    end
    group[#group + 1] = HorizontalSpan:new{ width = lead }
    -- Section badges: collect each flattened group's run in THIS row (x
    -- extent in row coordinates) so ShelfBadges can hang its name off the
    -- plank beneath it.
    local cursor, badge_spans = lead, {}
    -- Where the current FLUSH block begins: spines in a run stand with no gap
    -- between them, so the shelf beside a lifted one is only visible left of
    -- the block's first book. A new block starts at the row's first book and
    -- after any real gap -- a group gap, the gap beside a face-out, an
    -- ornament's. Handed to each spine as flush_dx for SpineShelf.fillLiftGap.
    local block_x0 = lead
    local recess_cols = {}
    -- Where each entry's recess columns start in recess_cols.
    local col_starts = {}
    -- The stacks whose columns these are (attachRecess), asked to have them
    -- ready before the recess paints (readyRecess).
    local recess_stacks = {}
    -- Each face-out's opening-pose record (faceout_fx), handed its row, its
    -- widget and its recess column once the row exists.
    local faceout_fxs = {}
    local slots_by_fp = {}
    local gap_ornaments = {}
    -- Pieces that hang from the shelf above: the widget hands them to the row
    -- above, to paint before its plank (BookshelfWidget:_hangUnder), so the
    -- shelf above and its shadow are in front of them.
    local hanging = {}
    -- Pieces off 0% height, for the widget to correct to the real row gap.
    local orn_list = {}
    -- Leaning books (Untidy shelf: Spines): the row's lean layer,
    -- made with its first leaning book; the entries those books rest on; and
    -- each entry's tile, to tell those their book leans on them.
    local lean_layer, lean_supports, tile_at = nil, {}, {}
    for i = opts.row.first, opts.row.last do
        local e = opts.plan.entries[i]
        if e then
            if i == opts.row.first and lead_pl then
                pcall(function()
                    local Orn = require("lib/bookshelf_ornaments")
                    local w_ = Orn.Ornament:new{ placement = lead_pl, night = _nightMode() }
                    w_.overlap_offset = { cursor, SpineShelf.ornamentY(lead_pl, stand_h, opts) }
                    -- Where "Pin here" stands it: before this row's first
                    -- item (an item index into the plan's list).
                    if not opts.no_pin then w_.pin_after_idx = SpineShelf.pinAfter(opts.plan.entries, i, "before") end
                    SpineShelf._noteKeyOrn(opts, w_)
                    local part
                    if SpineShelf.behindAbove(lead_pl, w_.overlap_offset[2], opts) then
                        hanging[#hanging + 1] = w_
                        part = SpineShelf.ownRowPart(w_, Orn)
                        gap_ornaments[#gap_ornaments + 1] = part
                    else gap_ornaments[#gap_ornaments + 1] = w_ end
                    SpineShelf.noteOrn(orn_list, w_, opts, part)
                end)
                local lw = lead_pl.w + SpineShelf.ornPad(lead_pad, lead_pl)
                group[#group + 1] = HorizontalSpan:new{ width = lw }
                cursor = cursor + lw
                block_x0 = cursor
            end
            if #group > 1 and i > opts.row.first then
                -- Each spine carries its own leading gap: hairline inside a
                -- run, wider across a group boundary. The row's first spine
                -- carries none (fillRows dropped it from the arithmetic too;
                -- the end margin span is group[1]).
                local gap_w = e.gap_before or opts.gap
                -- The section break's ornament, standing centred in the gap
                -- the plan widened for it. Only here, where the gap is real:
                -- a boundary that landed at a row's start carries no gap, and
                -- fillRows dropped the reservation with it.
                if e.ornament then
                    pcall(function()
                        local Orn = require("lib/bookshelf_ornaments")
                        local pl  = e.ornament
                        local w_  = Orn.Ornament:new{ placement = pl,
                                                      night = _nightMode() }
                        w_.overlap_offset = { cursor + math.floor((gap_w - pl.w) / 2),
                                              SpineShelf.ornamentY(pl, stand_h, opts) }
                        if not opts.no_pin then w_.pin_after_idx = SpineShelf.pinAfter(opts.plan.entries, i, "before") end -- in the gap before e
                        SpineShelf._noteKeyOrn(opts, w_)
                        local part
                        if SpineShelf.behindAbove(pl, w_.overlap_offset[2], opts) then
                            hanging[#hanging + 1] = w_
                            part = SpineShelf.ownRowPart(w_, Orn)
                            gap_ornaments[#gap_ornaments + 1] = part
                        else gap_ornaments[#gap_ornaments + 1] = w_ end
                        SpineShelf.noteOrn(orn_list, w_, opts, part)
                    end)
                end
                group[#group + 1] = HorizontalSpan:new{ width = gap_w }
                cursor = cursor + gap_w
                if gap_w > 0 then block_x0 = cursor end
            end
            -- A box that is a shelf item of its own (Series chip) carries its
            -- name on its front and gets no badge; a box inside a group or a
            -- tagged section is one of its books, under its badge (issue
            -- 620: an author whose books were all boxed lost its name).
            -- A series laid flat is no box: its books are a run, under a
            -- badge as a group's (with the count, below).
            local own_box = e.series_box and e.item == e.book and not e.section_label
            if not own_box and ((e.item and e.item.books) or e.section_label) then
                -- Every GROUP gets a badge, single-member ones included --
                -- on a grouping chip each item is a section, and an
                -- unbadged lone book reads as a stray (user report: the
                -- narrator-split singles looked like anonymous duplicates).
                -- e.in_group stays the >1 flatten/gap semantics.
                local seg = badge_spans[#badge_spans]
                if seg and seg.run == e.run_idx then
                    seg.w = (cursor + e.w) - seg.x
                else
                    local it = e.item or {}
                    -- A section tag names its own run (the folder it came
                    -- from); a group's name comes off the group.
                    local label = e.section_label
                                  or it.label or it.series_name or it.name
                    -- Author sections sort by SURNAME, and the surname is
                    -- what a shopper scans the shelf edge for -- so the
                    -- badge always reads "Last, First", whatever the
                    -- author-name display setting says (user ruling: with
                    -- first_last the sort order looked arbitrary).
                    if it.kind == "author" and label then
                        pcall(function()
                            local AuthorName =
                                require("lib/bookshelf_author_name")
                            label = AuthorName.formatted(label, "last_first")
                        end)
                    end
                    -- A series laid flat (its books are this run): how many
                    -- it holds, as a box's front would say, since a long one
                    -- stands as several stacks and may run onto the next row.
                    -- No suffix with the count switched off.
                    local name, suffix
                    if it._series_box and label and not e.section_label then
                        suffix = require("lib/bookshelf_series_boxes").flatSuffix(it)
                        if suffix then name, label = label, label .. suffix end
                    end
                    badge_spans[#badge_spans + 1] = {
                        item  = e.item,
                        run   = e.run_idx,
                        x     = cursor,
                        w     = e.w,
                        label = label,
                        -- Shortened, the name gives way and the count stays.
                        name  = name,
                        suffix = suffix,
                    }
                end
            end
            local fx_here
            local is_sel = opts.selected_filepath ~= nil
                           and e.book.filepath == opts.selected_filepath
            -- Bulk selection: mark this book when selection mode is live
            -- and holds it (books only -- the bulk actions operate on
            -- files).
            local is_bulk = false
            if opts.selection and e.book.filepath then
                local ok_b, hit = pcall(function()
                    return opts.selection:isActive()
                           and opts.selection:contains(e.book.filepath)
                end)
                is_bulk = ok_b and hit or false
            end
            local tile
            local _tile_t0 = e.face_out and _gettime() or nil
            if e.shelf_module and e.orn_pl then
                tile = SpineShelf._pinnedPieceTile(e, stand_h, opts)
            elseif e.shelf_module then
                tile = SpineShelf._moduleTile(e, stand_h, opts, inset)
            elseif e.series_box then
                tile = require("lib/bookshelf_series_box_widget"):new{
                    entry = e, width = e.w, height = stand_h, inset = inset,
                    callbacks = opts.callbacks, book_look = SpineShelf.shownLook,
                }
            elseif e.stack then
                -- Books laid flat, piled into one stack (lib/
                -- bookshelf_flat_stack_widget), standing on the plank as
                -- spines do.
                -- The room drawn either side of it: the stack is drawn as it
                -- is, not mirrored, so its left is the shelf-order side drawn
                -- there (side_l).
                local room_l = SpineShelf.stackRoom(opts, i, side_l, cursor, lead, lead_pl, lead_pad, e.w)
                local room_r = SpineShelf.stackRoom(opts, i, side_r, cursor, lead, lead_pl, lead_pad, e.w)
                local twist = opts.twist_stacks or nil
                tile = require("lib/bookshelf_flat_stack_widget"):new{
                    entry = e, width = e.w, height = stand_h,
                    callbacks = opts.callbacks,
                    selected_filepath = opts.selected_filepath,
                    selection = opts.selection,
                    show_author = opts.show_author,
                    -- The plank's surface and inset: a selected book's shadow
                    -- and the pockets beside a shorter book fall on it.
                    plank = { b = b, inset = inset, face = fh, surf = surf },
                    -- The empty row either side: a turned book stays in it,
                    -- never over a neighbour (SpineShelf.stackRoom).
                    room_left = room_l,
                    room_right = room_r,
                    -- Untidy shelf: Stacks: each book rests a little
                    -- turned and slid, in the room either side, a gap's
                    -- share where a stack twists into it from across
                    -- (SpineShelf.twistRoom). Left out when off: square.
                    twist = twist,
                    twist_room_left = twist and SpineShelf.twistRoom(opts, i, side_l, room_l) or nil,
                    twist_room_right = twist and SpineShelf.twistRoom(opts, i, side_r, room_r) or nil,
                }
            elseif e.face_out and e.book and e.book.add_subshelf then
                -- A shelf of shelves' "+ Add shelf": a face-out cover's width,
                -- drawn as a dashed outline over the panel shading
                -- (bookshelf_add_tile). It is not a book, so it does not stand
                -- on the plank: it hangs on the wall above it, clear of the
                -- plank's top surface by the gap a lifted face-out leaves, and
                -- shorter than a cover (maintainer). No shadow on the shelf.
                local VerticalGroup = require("ui/widget/verticalgroup")
                local VerticalSpan  = require("ui/widget/verticalspan")
                local avail = math.min(e.h, stand_h)
                local cover_h = math.max(1, math.min(e.face_h or avail, avail))
                -- The slot's foot is the books' feet, `inset` behind the
                -- plank's front edge; the painted top surface reaches `surf`
                -- back from that edge. Clear all of it, plus a little wall.
                local tail = math.max(0, surf - inset) + Screen:scaleBySize(8)
                local tile_h = math.floor(cover_h * 0.7)
                tile_h = math.max(1, math.min(tile_h, stand_h - tail))
                e._drawn_h = 0
                local cbs = opts.callbacks or {}
                local stack = VerticalGroup:new{ align = "center" }
                local head = stand_h - tail - tile_h
                if head > 0 then
                    stack[#stack + 1] = VerticalSpan:new{ width = head }
                end
                stack[#stack + 1] = require("lib/bookshelf_add_tile"):new{
                    width          = e.w,
                    height         = tile_h,
                    label          = e.book.label,
                    item           = e.book,
                    on_tap         = cbs.on_folder_tap,
                    on_hold        = cbs.on_folder_hold,
                    note_key_cell  = cbs.note_key_cell,
                    reserve_shadow = false,
                }
                stack[#stack + 1] = VerticalSpan:new{ width = tail }
                tile = stack
            elseif e.face_out then
                -- A face-out favourite IS a cover-grid book: reuse the cover
                -- tile wholesale (user ruling) so it carries every glyph,
                -- badge and pill the grid gives it -- bottom-aligned so it
                -- stands on the plank with its neighbours.
                local ok_sw, CoverTile = pcall(require, "lib/bookshelf_spine_widget")
                if ok_sw and CoverTile then
                    local VerticalGroup = require("ui/widget/verticalgroup")
                    local VerticalSpan  = require("ui/widget/verticalspan")
                    -- Face-outs sit a step FURTHER back on the shelf than the
                    -- spines (user ruling), and selection lifts them like any
                    -- other book -- never the cover grid's ring.
                    local push = inset
                    local lift = 0
                    if is_sel then
                        -- Clear the plank's top surface plus an air gap,
                        -- accounting for the extra push face-outs sit at.
                        lift = math.max(0, SpineShelf.plankLift(b) - push)
                               + Screen:scaleBySize(6)
                    end
                    local fo_stand = stand_h - push
                    local avail = math.min(e.h, fo_stand)
                    local depth = math.min(e.depth or 0, math.max(0, avail - 10))
                    -- The cover is its own height (the planner's face_h: the
                    -- front face this book shows either way round), NOT
                    -- "everything left after the page block". The difference
                    -- is what made a face-out overtop the spine beside it.
                    -- The slack this leaves at the top of the row is correct:
                    -- a face-out shows only its THICKNESS up there where a
                    -- spine-out shows its cover width, so its whole
                    -- silhouette really is shorter.
                    local cover_h = math.min(e.face_h or (avail - depth), avail - depth)
                    local natural_h = cover_h   -- before any shrink for a lift
                    -- A tall cover shrinks to make room for the lift rather
                    -- than losing the gap.
                    if lift > 0 and cover_h + depth + lift > fo_stand then
                        cover_h = math.max(Screen:scaleBySize(40),
                                           fo_stand - depth - lift)
                    end
                    -- The silhouette this actually draws, recorded for the
                    -- recess. A face-out is SHORTER than its slot -- it shows
                    -- only its thickness up top where a spine shows its full
                    -- width (see the comment above) -- so a shadow placed from
                    -- e.h hangs in the air above the cover instead of hugging
                    -- it. Recorded rather than recomputed: the height is four
                    -- clamped terms, and a second copy of that arithmetic is
                    -- exactly what drifts.
                    e._drawn_h = cover_h + depth
                    -- A source's folder record (issue 588) is a folder tile:
                    -- its taps drill in, as in covers view, and a double tap
                    -- does not "open" it as a book.
                    local cbs_fo = opts.callbacks or {}
                    local nav = e.book and e.book.is_opds_nav
                    local cover = CoverTile:new{
                        book          = e.book,
                        width         = e.w,
                        height        = cover_h,
                        on_tap        = nav and cbs_fo.on_opds_nav_tap or cbs_fo.on_book_tap,
                        on_hold       = nav and cbs_fo.on_opds_nav_hold or cbs_fo.on_book_hold,
                        on_double_tap = (not nav) and cbs_fo.on_book_open or nil,
                        show_progress = true,
                        -- The page block replaces the drop shadow: a shelved
                        -- book doesn't float. flat_thumb drops the shadow AND
                        -- its pixel reservation; badges and glyphs stay.
                        flat_thumb    = true,
                        -- A favourite keeps its heart facing out. It used to
                        -- be left off, facing out being the favourite marker
                        -- (e384c1ae), but a cover can face out for many
                        -- reasons now, and without the heart a finished or
                        -- unread favourite read as not one (maintainer, 5.4.4:
                        -- show it even when favourites are the only reason).
                        -- Top-RIGHT: the status glyphs have the top-left here,
                        -- and the "#N" pill that sits top-right is off.
                        favorite_top_right = true,
                        -- The height a standard 2:3 cover stands at on this
                        -- row (planner): marks are sized from that, not from
                        -- this cover's own shape (a wide one is shorter).
                        mark_ref_h = math.min(e.mark_ref_h or (avail - depth), fo_stand),
                        -- Same argument for the "#N" pill: the spines beside
                        -- it already number their series on the foot (user
                        -- ruling). Inside a box set there are no spines, every
                        -- book faces out, and covers can be identical (a
                        -- MangaDex volume's chapters share its cover): there
                        -- the pill is the number.
                        -- Unless the reader asked for it (Show series # >
                        -- Show on books facing out, issue 653): then it
                        -- follows the spine shelf switch and the series #
                        -- choice, Within series folder included.
                        suppress_number_badges  = not (opts.number_face_outs or opts.face_out_numbers),
                        series_num_surface = opts.face_out_numbers and "spines" or nil,
                        in_series = opts.number_face_outs and true or opts.in_series_view or nil,
                        -- The rest follow the "Show on spine shelves" switches
                        -- (issue 597). The "<n>p" pill is off until a reader
                        -- asks for it: a book's length is its width here.
                        marks_surface = "spines",
                        is_bulk_selected = is_bulk,
                        -- No frame around a face-out on this shelf, so the
                        -- bulk flag keeps its circle off the card's edges.
                        bulk_flag_inset  = Space.px(4),
                        -- The status glyphs' below-card dangle vanished
                        -- behind the lift shadow / plank here; they move to
                        -- the corner the heart vacated (user ruling).
                        glyphs_top_left = true,
                        -- flat_thumb normally means "list thumbnail" to the
                        -- opening effect and gets the flat squash; a shelf
                        -- face-out opens with the tilt instead (below).
                        spine_face_out = true,
                    }
                    -- Geometry the opening tilt needs (paintFaceOutTilt):
                    -- the page block sits directly above the cover card and
                    -- gets redrawn taller as the book tips forward; `below`
                    -- is the plank the cast shadow falls on -- push span +
                    -- surface strip + front face, cover foot to row bottom.
                    -- `lift` continues the selection lift while opening: a
                    -- standing book rises the full clearance, an already
                    -- lifted one stays put (the capture is at the lifted
                    -- position and the vacated strip below it -- lift
                    -- shadow, not plank -- can't be reproduced from here).
                    -- plank_b lets the painter refill the strip the rising
                    -- foot vacates with the plank's own banded surface.
                    local tilt_lift = 0
                    if lift == 0 then
                        tilt_lift = math.max(0, SpineShelf.plankLift(b) - push)
                                    + Screen:scaleBySize(6)
                    end
                    cover.faceout_fx = { depth = depth, look = e.look, binding = e.binding,
                                         rtl = e.rtl,
                                         below = push + inset + b,
                                         plank_b = b, plank_face = fh,
                                         -- The board's real depth. It used to
                                         -- be reconstructed as 3 * plank_b,
                                         -- which was the surface height back
                                         -- when that was what it meant.
                                         plank_surf = surf,
                                         lift = tilt_lift,
                                         -- How far a selection has already
                                         -- raised it: `below` is measured
                                         -- from the STANDING foot.
                                         raised = lift,
                                         -- the true thickness (the pose)
                                         thick = e.thick }
                    fx_here = cover.faceout_fx
                    local stack = VerticalGroup:new{ align = "center" }
                    local block = depth > 0 and FaceOutTopBlock:new{
                        dimen = Geom:new{ w = e.w, h = depth },
                        look  = e.look,
                        binding = e.binding,
                        rtl = e.rtl,
                        cover = cover,
                    } or nil
                    local feet = FaceOutFeet:new{
                        dimen  = Geom:new{ w = e.w, h = cover_h },
                        -- `lip` is the cover's foot to the plank's front edge:
                        -- a face-out is pushed back by `push`, and
                        -- then every book stands one inset behind
                        -- the lip. The contact strip needs it to
                        -- index the plank's bands the way the plank
                        -- itself did.
                        plank  = { b = b, inset = inset, surf = surf,
                                   lip = push + inset },
                        lifted = lift > 0 or nil,
                    }
                    -- The cover's corners come off the same way a spine's
                    -- do, standing OR lifted: the cut copies what is behind,
                    -- so it is the plank on the shelf and the page off it.
                    local face = OverlapGroup:new{
                        dimen = Geom:new{ w = e.w, h = cover_h },
                        cover,
                        feet,
                    }
                    -- arrange(l): the stack for a lift of l px -- the head
                    -- above shortened by it, and below the cover the lifted
                    -- book's shadow where it stood, or the push span.
                    local function arrange(l)
                        for i = #stack, 1, -1 do stack[i] = nil end
                        local head = fo_stand - cover_h - depth - l
                        if head > 0 then
                            stack[#stack + 1] = VerticalSpan:new{ width = head }
                        end
                        if block then stack[#stack + 1] = block end
                        stack[#stack + 1] = face
                        if push + l > 0 then
                            if l > 0 then
                                -- The lifted book's shadow where it stood.
                                stack[#stack + 1] = LiftShadow:new{
                                    dimen    = Geom:new{ w = e.w, h = push + l },
                                    shadow_h = l,
                                    plank    = { b = b, inset = inset, surf = surf },
                                }
                            else
                                stack[#stack + 1] = VerticalSpan:new{
                                    width = push + l,
                                }
                            end
                        end
                    end
                    arrange(lift)
                    -- Where it was painted (a VerticalGroup records no
                    -- position): the selection repaint's rect.
                    function stack.paintTo(self, target, x, y)
                        local sz = self:getSize()
                        self.dimen = Geom:new{ x = x, y = y, w = sz.w, h = sz.h }
                        return VerticalGroup.paintTo(self, target, x, y)
                    end
                    -- _setLifted(on) -> true when the stack now stands (or
                    -- is raised) as asked, in place: the selection repaint
                    -- flips a face-out like a spine's flag rather than
                    -- rebuilding every row and repainting the whole shelf
                    -- (a face-out tap on the PW5 was the full ~240 ms paint).
                    -- false when the lift needs a shorter cover (a tall one
                    -- shrinks to make room): that is a rebuild.
                    local lifted, raise = lift > 0, (lift > 0) and lift or tilt_lift
                    function stack._setLifted(_self, on)
                        on = on and true or false
                        if on == lifted then return true end
                        local l = on and raise or 0
                        -- Raised, it would need a shorter cover; set down
                        -- after a shrink, its full one: both are a rebuild.
                        if cover_h + depth + l > fo_stand or cover_h ~= natural_h then
                            return false
                        end
                        arrange(l)
                        feet.lifted = l > 0 or nil
                        cover.faceout_fx.raised = l
                        cover.faceout_fx.lift = (l == 0) and raise or 0
                        if stack.resetLayout then stack:resetLayout() end
                        lifted = on
                        return true
                    end
                    -- _liftRect() -> the part of the stack a lift changes:
                    -- from where the raised cover's head reaches down. The
                    -- empty span above that stays as it was, and the
                    -- selection repaint refreshing the whole stack flashed
                    -- it as a tall strip over the cover on a colour panel
                    -- (maintainer, Kobo Libra Colour).
                    function stack._liftRect(self)
                        local d = self.dimen
                        if not d then return nil end
                        local top = math.min(d.h, math.max(0,
                            fo_stand - cover_h - depth - raise))
                        return Geom:new{ x = d.x, y = d.y + top,
                                         w = d.w, h = d.h - top }
                    end
                    -- Mark the wrapper so the selection repaint can find it
                    -- (it has no .entry; flips fall back to a full swap).
                    stack.book = e.book
                    tile = stack
                end
            end
            if _tile_t0 then
                -- Face-out tile construction is where the cover pixels get
                -- loaded; accounted separately in the turn summary.
                SpineShelf._tile_ms = (SpineShelf._tile_ms or 0)
                                      + (_gettime() - _tile_t0) * 1000
                SpineShelf._tile_n = (SpineShelf._tile_n or 0) + 1
            end
            local lean_shape
            if not tile then
                tile = SpineBookSlot:new{
                    book        = e.book,
                    entry       = e,
                    width       = e.w,
                    height      = stand_h,
                    -- How far a selected book may rise above the shelf
                    -- before it has to shrink (see the lift in paintTo).
                    lift_headroom = opts.lift_headroom,
                    callbacks   = opts.callbacks,
                    show_author = opts.show_author,
                    is_selected = is_sel,
                    is_bulk_selected = is_bulk,
                    plank       = { b = b, inset = inset, face = fh, surf = surf },
                    -- How far left this spine's flush block begins: the shelf
                    -- a lifted spine copies into its gap is just left of that
                    -- (_liftFrom). Drawn mirrored, the block begins on its
                    -- right, as far.
                    flush_dx    = cursor - block_x0,
                    flush_right = mirrored or nil,
                }
                -- Its lean, read here, once: the plan sets e.lean on every
                -- plan, and the slot paints with what its row was built
                -- with. Its shadow's shape goes in its recess column below.
                local l = e.lean
                if l then
                    lean_layer = lean_layer or LeanLayer:new{
                        dimen = Geom:new{ w = opts.width, h = opts.height }, queue = {} }
                    -- The plan's angle is in shelf order (+ toward the next
                    -- book); drawn mirrored, the next book is to the left.
                    -- The slot leans as drawn, and everything that reads its
                    -- angle (its render, refresh, kept pixels, tilt) with it.
                    -- room: what lies between it and its support as laid
                    -- out (a bridged lean's gap is 0, its room the gap it
                    -- spans), the room it stands in the middle of lifted.
                    local deg = mirrored and -l.deg or l.deg
                    local ge = opts.plan.entries[math.max(i, l.support)]
                    tile.lean = { deg = deg, room = ge and (ge.gap_before or opts.gap) or 0 }
                    tile.lean_layer = lean_layer
                    lean_shape = _leanShape(drawnX(cursor, e.w), e.w, math.min(e.h, stand_h), deg)
                    lean_supports[#lean_supports + 1] = l.support
                end
            end
            tile_at[i] = tile
            -- Over a ground not the shelf's own (a micro-module's), the spine
            -- keeps what it is painted over, for its opening tilt.
            tile.keep_ground = opts.keep_ground or nil
            if e.stack and tile.registerSlots then
                -- Each book of a stack by its own stand-in, which the
                -- selection repaint slides out in place.
                tile:registerSlots(slots_by_fp)
            elseif e.book and e.book.filepath and tile then
                slots_by_fp[e.book.filepath] = tile
            end
            group[#group + 1] = tile
            -- Where this spine stands and how tall it is, for the recess
            -- below: its darkening follows the books' own silhouette rather
            -- than cutting a straight line above them.
            -- A SELECTED book rises off the plank (see the lift in
            -- _renderInto), and its shadow has to rise with it -- otherwise
            -- the head pokes out above its own shadow the moment it is
            -- picked. Same arithmetic as the lift itself, so the two cannot
            -- drift apart.
            -- A SELECTED item rises off the plank, and its shadow has to rise
            -- with it or the head pokes out above its own shadow the moment it
            -- is picked.
            --
            -- Two formulas, matching the two lifts: a spine clears the plank's
            -- surface (3b - inset), a face-out already sits an inset forward
            -- and so clears one less. Both then take the same air gap. Kept in
            -- step with _renderInto's `clear` and the face-out branch above --
            -- a shadow lifted by the wrong amount is worse than one that does
            -- not lift at all, because it detaches on one side only.
            local lift = 0
            if is_sel then
                local back = e.face_out and (SpineShelf.plankLift(b) - inset)
                                or SpineShelf.plankLift(b)
                lift = math.max(0, back) + Screen:scaleBySize(6)
            end
            -- _drawn_h when the item recorded one (face-outs do): the shadow
            -- follows what is on screen, not what the plan reserved.
            -- `foot` is how far ABOVE the row's foot line this item stands:
            -- a selection lift, plus the inset a face-out is pushed back by.
            -- The recess rakes the shadow's base to it, so the board's shadow
            -- follows the feet instead of squaring off at the tallest one.
            -- A LIFTED BOOK'S SHADOW DOES NOT LIFT WITH IT (maintainer ruling).
            --
            -- It used to: h carried + lift, so a selected book's occlusion
            -- rose with it. That is more literal, and worse on e-ink -- the
            -- shadow moving meant the books either side of the lifted one had
            -- to redraw too, and a partial update over several columns is
            -- visibly glitchy. Holding the shadow still makes the selection
            -- one clean slice: the book moves, nothing else does.
            --
            -- It also deletes a whole class of bug. The recess is per ROW and
            -- a selection flip does not rebuild it, so anything in here that
            -- depended on which book was selected had to be kept in step by
            -- hand, and twice was not.
            --
            -- The one exception is a stack's turned book (the maintainer's
            -- turn toward the viewer): its top edge moves, and a halo left
            -- where it was read as a dark band. The stack keeps its own
            -- columns (attachRecess), moves the ones the turned book tops to
            -- its turned skyline, paints their halo itself, and its refresh
            -- reaches the side wedges and as far out as the book turns.
            --
            -- Each where its entry is drawn (px); a stack's or a box's own
            -- columns left to right from there, as it is drawn (not mirrored).
            local px = drawnX(cursor, e.w)
            col_starts[#col_starts + 1] = #recess_cols + 1
            if e.series_box then
                local columns = require("lib/bookshelf_series_boxes").shadowColumns(e.series_box, px, inset)
                for _, col in ipairs(columns) do recess_cols[#recess_cols + 1] = col end
            elseif e.stack then
                -- The stack's skyline, a column per step of the pile, so each
                -- step casts its side shadow from its own top corner.
                local own = require("lib/bookshelf_flat_stack").shadowColumns(e.stack, px)
                for _, col in ipairs(own) do
                    recess_cols[#recess_cols + 1] = col
                end
                -- Its own columns, so a turned book's halo moves with it (the
                -- widget sets them to its turned skyline while one is out).
                if tile and tile.attachRecess then
                    tile:attachRecess(own, px)
                    if tile.readyRecess then recess_stacks[#recess_stacks + 1] = tile end
                end
            elseif e.shelf_module and SpineShelf._bareModule(e.shelf_module) then
                -- A module with no card (an ornament, a Shelf module) is see-
                -- through: the shelf's shading carries on behind it, where a
                -- solid column would leave a blank box round its drawing.
            else
                recess_cols[#recess_cols + 1] = {
                    x = px, w = e.w,
                    h = (e._drawn_h or e.h or 0),
                    foot = ((e.face_out or e.shelf_module) and inset or 0),
                    fp = e.book and e.book.filepath or nil,
                    -- A leaning book's shadow (lean, set each paint while it
                    -- leans: the recess paints before the books).
                    lean_shape = lean_shape, slot = lean_shape and tile or nil,
                }
            end
            -- The opening pose draws the shelf as if this book were gone:
            -- it hides the widget and zeroes this column for one paint.
            if fx_here then
                fx_here.item = tile
                fx_here.col = recess_cols[#recess_cols]
                faceout_fxs[#faceout_fxs + 1] = fx_here
            end
            cursor = cursor + e.w
        end
    end
    -- Mirrored, the entries' columns came in from the right: the painter
    -- takes them left to right (each one's neighbours, the row's ends), so
    -- the entries go last first, each entry's own columns in their order (a
    -- stack or a box is drawn as it is, not mirrored).
    if mirrored and #col_starts > 1 then
        local out = {}
        for s_ = #col_starts, 1, -1 do
            for k = col_starts[s_], (col_starts[s_ + 1] or (#recess_cols + 1)) - 1 do
                out[#out + 1] = recess_cols[k]
            end
        end
        recess_cols = out
    end
    -- The books leaning books rest on: lifted, each paints after the book
    -- leaning on it (a spine; a face-out lifts inside its own stack).
    for _i, si in ipairs(lean_supports) do
        local st = tile_at[si]
        if st and st._leaning then st.leaned_on, st.lean_layer = true, lean_layer end
    end
    -- The row's end piece, when its shelf's turn came round: dealt by the
    -- plan (lib/bookshelf_ornament_deck), which gave up exactly its width,
    -- so it stands in room the books already left.
    local ornament
    pcall(function()
        local pl = opts.row and opts.row.ornament
        if not pl then return end
        local Orn    = require("lib/bookshelf_ornaments")
        local margin = SpineShelf.endMargin(opts.height)
        local pad    = math.max(opts.gap or 0, b)
        local x
        if pl.side == "left" then
            x = lead - SpineShelf.ornPad(pad, pl) - pl.w
        else
            x = lead + content_w + SpineShelf.ornPad(pad, pl)
        end
        x = math.max(margin, math.min(x, opts.width - margin - pl.w))
        local w_ = Orn.Ornament:new{ placement = pl, night = _nightMode() }
        w_.overlap_offset = { x, SpineShelf.ornamentY(pl, stand_h, opts) }
        -- Before the row's first item, or after its last, as it stands.
        pcall(function()
            if pl.side == "left" then
                if not opts.no_pin then w_.pin_after_idx = SpineShelf.pinAfter(opts.plan.entries, opts.row.first, "before") end
            else
                if not opts.no_pin then w_.pin_after_idx = SpineShelf.pinAfter(opts.plan.entries, opts.row.last, "after") end
            end
        end)
        SpineShelf._noteKeyOrn(opts, w_)
        local part
        if SpineShelf.behindAbove(pl, w_.overlap_offset[2], opts) then
            hanging[#hanging + 1] = w_
            part = SpineShelf.ownRowPart(w_, Orn)
            ornament = part
        else ornament = w_ end
        SpineShelf.noteOrn(orn_list, w_, opts, part)
    end)
    -- ── Shelf recess ──────────────────────────────────────────────
    --
    -- A cover gets a drop shadow to lift it off the page; a spine had nothing,
    -- and over a picture the books sat ON the wallpaper rather than IN a
    -- shelf. On a real shelf the back of the recess is the darkest thing in
    -- view -- light does not reach behind the books.
    --
    -- So: darken the ground just behind where the books stand, strongest at
    -- their feet and fading up. Banded rather than a true gradient, the same
    -- trick the tilt's cast shadow uses -- a handful of rects cost nothing on
    -- e-ink, and 16 greys cannot show a smooth ramp anyway.
    --
    -- Painted between the plank and the books, so the books cover most of it
    -- and what shows is the gaps between them and the air above -- which is
    -- exactly where a shelf reads as deep.
    --
    -- On EVERY ground, not just a picture. This was wallpaper-only, on the
    -- reasoning that a plain page separates the books well enough on its own
    -- and a wash behind them would change everyone's shelf to solve a problem
    -- they did not have. It reads better than that: the depth is what makes
    -- the shelf a shelf, and it is just as welcome on a plain background
    -- (maintainer, comparing the two side by side). Wallpaper.shadeRect never
    -- needed a picture anyway -- it is a darken on whatever pixels are there.
    --
    -- The escape hatch is Advanced > Performance tweaks > "Disable spine mode
    -- shadows": the painter issues a band per column per slot, and a device
    -- whose blitter cannot keep up now meets it on shelves that used to be
    -- exempt. shadeRect already refuses a buffer with no C blitter, so this
    -- is for the ones that are merely slow.
    local recess
    do
        local ok_wp, Wallpaper = pcall(require, "lib/bookshelf_wallpaper")
        if ok_wp and SpineShelf.shadowsEnabled()
                and Wallpaper.shadeRect and #recess_cols > 0 then
            local night = _nightMode()
            local cols  = recess_cols
            local halo = Screen:scaleBySize(RECESS_HALO_DP)
            local side = Screen:scaleBySize(RECESS_SIDE_DP)
            recess = Widget:extend{}
            local assets = SpineShelf.shadowAssets()
            -- How far past the row's box the recess paints: above it, the
            -- halo over a book as tall as the row stands (and a side wedge's
            -- lip over that book's top); past either end, a side wedge at
            -- most. Generous on purpose: the box only has to hold every
            -- pixel the recess can lay. Worked out on the first clipped
            -- paint, so a row only ever painted whole never reads it.
            local reach
            function recess:paintTo(bb, x, y)
                -- A clipped repaint (a book lifted on another row) none of
                -- whose rects meets this row's recess would cut every one of
                -- its blits to nothing: skipped, the same pixels, without
                -- the work. That is about 40 blits a leaning book, and the
                -- upright row's own Lua, for each row it misses. A real
                -- blitbuffer is an ffi cdata, not a table: rawget on it
                -- throws (ClipBB.real's own guard).
                local rects = type(bb) == "table" and rawget(bb, "_is_clip") and rawget(bb, "_rects")
                if rects then
                    reach = reach or halo + math.max(side, SpineShelf.recessSideReach())
                    local x0, y0 = x - reach, y - reach
                    local x1, y1 = x + opts.width + reach, y + opts.height + reach
                    local meets = false
                    for _, c in ipairs(rects) do
                        if c.x < x1 and c.x + c.w > x0 and c.y < y1 and c.y + c.h > y0 then
                            meets = true
                            break
                        end
                    end
                    if not meets then return end
                end
                -- A twisted stack's columns follow its spines as built: on
                -- the row's first paint (and after a night or ground
                -- change) the stack builds them now, before they are read,
                -- not after, when its own paint would.
                for _, st in ipairs(recess_stacks) do st:readyRecess() end
                -- A leaning book's column carries its shape while it leans;
                -- lifted or opening it stands upright, and so does its
                -- shadow (ShadowAssets.paintRow).
                --
                -- Over a plain page no book's halo shows: its slot's page
                -- white covers it, as above every short spine. A leaning
                -- book's would show only where its top reaches past its
                -- slot, a grey tab in the air beside it (rig), so there it
                -- has none.
                local opaque
                for _, c in ipairs(recess_cols) do
                    if c.lean_shape then
                        -- Standing upright it stands in the middle of its
                        -- room (_standDx), its column with it.
                        c.x0 = c.x0 or c.x
                        local L = c.slot:_leaning() and c.lean_shape or nil
                        c.x = c.x0 + (L and 0 or c.slot:_standDx())
                        if L then
                            if opaque == nil then opaque = not SpineShelf.seeThrough() end
                            if opaque then
                                c.lean_bare = c.lean_bare or { dir = L.dir, shear = L.shear,
                                    near_h = L.near_h, far_h = L.far_h, halo = {} }
                                L = c.lean_bare
                            end
                        end
                        c.lean = L
                    end
                end
                -- A stack with a book turned out stands its columns in for
                -- the ones it has (replace; ShadowAssets.flatten's rule).
                cols = recess_cols
                for _, c in ipairs(recess_cols) do
                    if c.replace then
                        cols = {}
                        for _, c2 in ipairs(recess_cols) do
                            if c2.replace then
                                for _, r in ipairs(c2.replace) do cols[#cols + 1] = r end
                            else
                                cols[#cols + 1] = c2
                            end
                        end
                        break
                    end
                end
                if assets and SpineShelf.paintShadowAssets(bb, x, y, cols, {
                            stand_h = stand_h, width = opts.width,
                            below = opts.height - stand_h - fh, night = night,
                            wall = surf - inset,
                        }) then
                    return
                end
                pcall(function()
                    -- Strongest at the plank's back edge, fading to nothing by
                    -- the top. plankBandT is 0 at that back edge -- its least
                    -- lit band -- so the shadow is darkest exactly where the
                    -- plank is, and the join does not read as an edge.
                    -- Two ramps, because they cover very different heights.
                    --
                    -- The BODY runs from the plank's back edge up to the
                    -- spine's shoulder -- hundreds of pixels, and mostly
                    -- hidden behind the book. plankBandT is 0 at that back
                    -- edge, its least lit band, so starting at full strength
                    -- there joins the shadow to the plank with no step.
                    --
                    -- The HALO is the handful of pixels clear of the spine,
                    -- and it is the only part a packed shelf shows. Banded on
                    -- its own height rather than the column's: sharing the
                    -- body's bands put the whole halo inside band 0 at one
                    -- flat strength, which gave it a hard top edge.
                    -- ease > 1 bends the ramp so it stays faint for most of
                    -- its run and only climbs near the end. The halo uses it:
                    -- a straight line reached a quarter strength within a few
                    -- pixels of the top edge, which read as the shadow
                    -- starting abruptly rather than fading in out of nothing.
                    local function ramp(bx, bw, top, bottom, from, to, n, ease)
                        if bw <= 0 or bottom <= top then return end
                        local h    = bottom - top
                        n = math.max(1, math.min(n, h))
                        local step = math.max(1, math.floor(h / n))
                        for k = 0, n - 1 do
                            local t = (k + 1) / n
                            if ease and ease ~= 1 then t = t ^ ease end
                            local f  = from + (to - from) * t
                            local by = top + k * step
                            local bh = (k == n - 1) and (bottom - by) or step
                            if bh > 0 and f > 0 then
                                Wallpaper.shadeRect(bb, x + bx, y + by, bw, bh, f, night)
                            end
                        end
                    end
                    -- mult scales the whole column. The wedge uses it to fade
                    -- with DISTANCE as well as height: without it the wedge's
                    -- bottom stayed at full strength across its entire reach,
                    -- which is the square block sitting on the shelf line.
                    -- halo_only: the strip is an ITEM's own column, so the
                    -- body below its shoulder is covered by the item standing
                    -- in front of it -- every band there is a full-height
                    -- blend for pixels nobody can see. Measured at 423 blends
                    -- a row before this; the body bands were the largest
                    -- rects in that count.
                    --
                    -- Gaps and wedges still paint theirs: those ARE open to
                    -- the plank.
                    local function column(bx, bw, top, shoulder, mult, bottom,
                                          halo_only)
                        if bw <= 0 then return end
                        if top < 0 then top = 0 end
                        if shoulder < top then shoulder = top end
                        mult = mult or 1
                        if mult <= 0 then return end
                        local peak = RECESS_MAX * mult
                        local mid  = peak * RECESS_TOP_FRAC
                        ramp(bx, bw, top, shoulder, 0, mid, RECESS_HALO_BANDS,
                             RECESS_HALO_EASE)
                        if halo_only then return end
                        ramp(bx, bw, shoulder, bottom or stand_h, mid, peak,
                             RECESS_BANDS)
                    end
                    -- The silhouette, DILATED by the halo: each strip takes the
                    -- tallest book within a halo of it, so the shadow clears a
                    -- spine's shoulders by the same margin on every side.
                    -- Strips are disjoint -- these blends compound, and an
                    -- overlap would show as a darker seam down every gap.
                    -- An item's own height, NOT its neighbourhood's.
                    --
                    -- This used to take the tallest of the column and its two
                    -- neighbours, to approximate a horizontal spread. Between
                    -- spines of similar height that is invisible; put a
                    -- face-out cover among them and the shadow stops hugging
                    -- anything -- a short spine beside a tall cover gets the
                    -- cover's shadow height, and the cover's own outline stops
                    -- reading. The GAPS still bridge to the taller neighbour,
                    -- which is where a spread actually belongs.
                    local function place(bx, bw, tall, halo_only)
                        local shoulder = stand_h - math.min(tall, stand_h)
                        local top      = stand_h - math.min(tall + halo, stand_h)
                        -- One row PAST the book's top edge for its own column.
                        -- The head leaves that row to the shadow -- the boards
                        -- rise a pixel above the paper and only their inner
                        -- pixels are drawn -- so the ramp has to reach it, or
                        -- the nick and the gap between the boards come out
                        -- bright while a gradient sits right above them
                        -- (maintainer: "it should be the same shadow that we
                        -- can see as a gradient above the spine top box").
                        -- The board pixels are painted over it either way.
                        if halo_only then
                            shoulder = shoulder + Screen:scaleBySize(1)
                        end
                        column(bx, bw, top, shoulder, nil, nil, halo_only)
                    end
                    -- strip(bx, bw, own_h, tall): one slice of a raked span.
                    --
                    -- `tall` is where the SHADOW stands (the horizon) and
                    -- `own_h` is how far up the BOOK reaches. They differ
                    -- wherever a taller neighbour leans over this one, and
                    -- the band between them is open wallpaper -- so it takes
                    -- the body ramp, not the halo-only shortcut. Where they
                    -- are equal the body is empty and this is exactly what
                    -- place() did.
                    local function strip(bx, bw, own_h, tall, foot)
                        if bw <= 0 then return end
                        local shoulder = stand_h - math.min(tall, stand_h)
                        local top      = stand_h - math.min(tall + halo, stand_h)
                        -- The base stops at whichever is higher: the book
                        -- standing here, or the raked foot line. foot 0 makes
                        -- this exactly what it was.
                        local bottom   = stand_h - math.max(foot or 0,
                                                    math.min(own_h, stand_h))
                        column(bx, bw, top, shoulder, nil, bottom,
                               bottom <= shoulder)
                    end
                    -- paintSpan(sx, sw, own_h): a book's column or the gap
                    -- after it, raked to the 45-degree horizon.
                    --
                    -- Sliced ONLY where the horizon actually varies across
                    -- the span. On a shelf of similar spines it does not, so
                    -- this emits the single strip it always did; the slicing
                    -- cost is paid per height step, which in practice means
                    -- per face-out.
                    local rake_min = Screen:scaleBySize(RECESS_RAKE_MIN_DP)
                    local function paintSpan(sx, sw, own_h)
                        if sw <= 0 then return end
                        local base = math.max(own_h or 0, 0)
                        -- `side` is the end wedge's reach; one distance for
                        -- every direction a shadow leaves a run.
                        local function hz(px)
                            return math.max(base,
                                       SpineShelf.recessHorizon(cols, px, "h", side))
                        end
                        local function ft(px)
                            return SpineShelf.recessHorizon(cols, px, "foot", side)
                        end
                        local hl, hr = hz(sx), hz(sx + sw - 1)
                        local fl, fr = ft(sx), ft(sx + sw - 1)
                        -- One strip unless something actually varies across
                        -- the span. A shelf of similar spines varies in
                        -- neither, so it paints exactly what it always did.
                        if math.abs(hl - hr) <= rake_min
                                and math.abs(hl - base) <= rake_min
                                and fl == fr then
                            strip(sx, sw, own_h, math.max(hl, hr), fl)
                            return
                        end
                        -- Slice finely enough to DRAW the ramp. Its slope is
                        -- one pixel per pixel, so a drop of d needs about d
                        -- slices or the diagonal comes out as a stair -- and
                        -- the foot ramp is only a few pixels tall, sitting on
                        -- the plank where a stair is the most obvious.
                        local need = math.max(math.abs(hl - hr),
                                              math.abs(fl - fr),
                                              RECESS_RAKE_SLICES)
                        local n = math.max(1, math.min(sw, need,
                                                       RECESS_RAKE_MAX_SLICES))
                        -- Spread the remainder across every slice rather than
                        -- dumping it on the last one: a floor(sw/n) step left
                        -- the final strip holding all the slack, which on a
                        -- 13px gap was six 1px slices and then one 7px block
                        -- sitting exactly where the ramp was.
                        for k = 0, n - 1 do
                            local x0 = sx + math.floor(k * sw / n)
                            local x1 = sx + math.floor((k + 1) * sw / n)
                            local w0 = x1 - x0
                            if w0 > 0 then
                                local mid = x0 + math.floor(w0 / 2)
                                strip(x0, w0, own_h, hz(mid), ft(mid))
                            end
                        end
                    end
                    -- Past the ENDS of the run, where the backboard is open
                    -- and the shadow actually has somewhere to fall. Without
                    -- these the run's outermost spines have shadow above them
                    -- and none beside them, which reads as a band rather than
                    -- as two books standing in front of something.
                    -- wedge(bx, bw, tall, near): the shadow past the END of a
                    -- run, raked away to the backboard instead of stopping at
                    -- a square edge.
                    --
                    -- A rectangle here reads as a block bolted to the last
                    -- spine. Light passing the end of a run does not stop
                    -- dead -- the shadow shortens as it goes, so the top edge
                    -- slopes down and meets the plank. Sliced into narrow
                    -- columns whose tops descend: on a 16-grey panel a
                    -- stepped diagonal is a diagonal.
                    --
                    -- near = "left" when the books are to the LEFT of this
                    -- strip (the right-hand end of the run), so the tall side
                    -- is whichever side the books are on.
                    -- `foot` lifts the whole wedge: a face-out stands a few
                    -- pixels further back than a spine, so the shadow beside
                    -- it has to start where ITS feet are, not where a spine's
                    -- would be (maintainer). Zero for a spine, which is what
                    -- every other caller passes.
                    local function wedge(bx, bw, tall, near, foot)
                        if bw <= 0 then return end
                        foot = math.max(0, math.floor(tonumber(foot) or 0))
                        -- No more slices than px: past that each slice kept
                        -- a px of its own and ran on past the wedge, into
                        -- the book beside it (the few px a lifted leaner
                        -- leaves beside it in its room, _standDx).
                        local n    = math.min(RECESS_WEDGE_SLICES, bw)
                        local step = math.max(1, math.floor(bw / n))
                        local full = stand_h - math.min(tall + halo, stand_h)
                        for k = 0, n - 1 do
                            local sx = bx + k * step
                            local sw = (k == n - 1) and (bx + bw - sx) or step
                            -- 0 at the book, 1 at the far edge.
                            local away = (near == "left") and ((k + 1) / n)
                                                          or (1 - k / n)
                            local top  = full + (stand_h - full) * away
                            local sh   = stand_h - math.min(tall + halo, stand_h)
                            -- BOTTOM lifts one px per px travelled: the
                            -- shadow's lower edge leaves the spine's foot at
                            -- 45 degrees and runs back to the wall, instead of
                            -- squaring off along the plank line. That flat
                            -- full-strength base was the block on the shelf.
                            local dist = away * bw
                            local bot  = stand_h - foot - math.floor(dist)
                            if sw > 0 and top < bot then
                                -- Fades with distance as well as shortening:
                                -- a shadow thrown past the end of a run gets
                                -- weaker as it goes, it does not simply get
                                -- shorter at full strength.
                                column(sx, sw, top, math.max(top, sh),
                                       1 - away * RECESS_WEDGE_FADE, bot)
                            end
                        end
                    end
                    local first, last = cols[1], cols[#cols]
                    if first and side > 0 then
                        local lx = math.max(0, first.x - side)
                        wedge(lx, first.x - lx, first.h, "right", first.foot)
                    end
                    -- The wedge is for OPEN SHELF beside a book -- past the
                    -- ends of a run, or across a gap wide enough for an
                    -- ornament. It slopes its top down, lifts its base and
                    -- fades with distance, which is right when the shadow has
                    -- somewhere to go and wrong between two books: tried
                    -- there, it replaced the shorter neighbour's own shadow
                    -- with a fading one, and a lifted book took half the
                    -- shadow off the books either side of it (maintainer).
                    -- Book-to-book steps take the horizon rake instead, which
                    -- keeps both books' shadows at full strength.
                    for i = 1, #cols do
                        local c = cols[i]
                        -- A book's own column, at its OWN height and nothing
                        -- else. It used to take the 45-degree horizon, so a
                        -- taller neighbour leaned over it and left a spike
                        -- rising off its near edge -- visible on any short
                        -- book standing beside a tall one (maintainer). The
                        -- horizon was there to smooth the step between two
                        -- books; with the book gap at zero there is no step
                        -- to smooth, because the books touch and the join is
                        -- behind them. What is left above them should follow
                        -- each book's own top, which is what a real shelf
                        -- does. Every shadow that shows is now one of two
                        -- shapes: this halo, or a wedge into open shelf.
                        local L = c.lean
                        if L then
                            -- Leaning: the halo over its sloped top, run by
                            -- run, and the sliver of its slot the lean
                            -- uncovers on the far side shaded as open shelf
                            -- (the book paints over the rest of the strip).
                            for _k, r in ipairs(L.halo) do place(r.x, r.w, r.h, true) end
                            local top = stand_h - math.min(L.far_h, stand_h)
                            local uw = math.min(c.w, math.ceil(L.far_h * math.abs(L.shear)))
                            column((L.dir == "right") and c.x or (c.x + c.w - uw), uw, top, top)
                        else
                            place(c.x, c.w, c.h, true)
                        end
                        local nxt = cols[i + 1]
                        if nxt then
                            local gx, gw = c.x + c.w, nxt.x - (c.x + c.w)
                            -- EVERY GAP IS TWO RUN ENDS. Neighbouring
                            -- spines touch now, so a gap only exists where
                            -- something deliberately separates books: a group
                            -- break, the air either side of a face-out, the
                            -- space an ornament stands in. All of those are
                            -- open shelf, and the books facing them want what
                            -- the outermost books of a run get -- the wedge:
                            -- top sloping down to the plank, base lifting
                            -- away, fading as it goes (maintainer ruling).
                            --
                            -- This used to be gated on the gap being wide,
                            -- because a 2dp gap between two spines is not
                            -- open shelf and wedging it took shadow away from
                            -- both. With the book gap at zero that case no
                            -- longer exists and the gate goes with it.
                            --
                            -- Each wedge is capped at half the gap so the two
                            -- cannot overlap: these blends compound, and an
                            -- overlap shows as a darker seam down the middle.
                            -- Anything left between them is further from
                            -- either book than a shadow reaches.
                            if gw > 0 then
                                local ww = math.min(side, math.floor(gw / 2))
                                if ww > 0 then
                                    wedge(gx, ww, c.h, "left", c.foot)
                                    wedge(gx + gw - ww, ww, nxt.h, "right",
                                          nxt.foot)
                                else
                                    paintSpan(gx, gw, 0)
                                end
                            end
                        end
                    end
                    if last and side > 0 then
                        local rx = last.x + last.w
                        local rw = math.min(side, math.max(0, opts.width - rx))
                        wedge(rx, rw, last.h, "left", last.foot)
                    end
                end)
            end
            recess = recess:new{ dimen = Geom:new{ w = opts.width, h = opts.height } }
        end
    end
    -- Plank, a pack's plank design, the recess, the books. The recess DARKENS
    -- what is under it (Wallpaper.shadeRect), so a design painted before it
    -- keeps the books' shadows; the design's top band (drifts up the back)
    -- still stands behind the books.
    local children = { dimen = dimen, plank }
    if recess then children[#children + 1] = recess end
    -- The pieces BEFORE the books: a piece tightened with negative padding
    -- goes behind the books beside it (maintainer). After the recess, so the
    -- shelf's shading does not fall on them.
    for _i = 1, #gap_ornaments do
        children[#children + 1] = gap_ornaments[_i]
    end
    if ornament then children[#children + 1] = ornament end
    children[#children + 1] = group
    if lean_layer then children[#children + 1] = lean_layer end
    -- plank_label: one label for the whole row, hung on its plank where a
    -- section's badge would be (the Shelf micro-module's heading). Only on a
    -- row with no section badges of its own.
    if opts.plank_label and opts.plank_label ~= "" and #badge_spans == 0 and cursor > lead then
        badge_spans[1] = { x = lead, w = cursor - lead, label = opts.plank_label }
    end
    local badges
    if #badge_spans > 0 then
        badges = ShelfBadges:new{
            dimen    = Geom:new{ w = opts.width, h = opts.height },
            spans    = badge_spans,
            deferred = opts.defer_badges or nil,
        }
        children[#children + 1] = badges
    end
    local row_group = OverlapGroup:new(children)
    -- The shelf collects these for its overlay; it still paints as a child
    -- here, which is how it learns where it sits.
    -- Slots by filepath, so a selection change can reach the ONE book that
    -- moved instead of rebuilding the row. A spine selects by LIFTING, and
    -- the slot bakes is_selected into its render key -- so flipping the field
    -- and repainting that rect is the whole job (maintainer: "just build the
    -- bit that needs to move"; the row rebuild this replaced is what the v5
    -- pass removed from paging).
    row_group._slots_by_fp = slots_by_fp
    row_group._shelf_badges = badges
    row_group._hanging, row_group._orn_list = hanging, orn_list
    -- Where the row was last painted ON SCREEN (the group records no
    -- position of its own): the face-out opening pose repaints it there.
    -- Offscreen paints (a page-turn wipe's scratch) would record the wrong
    -- place, so only the screen's own buffer counts.
    --
    -- keep_ground (a Shelf module): what is behind the row is the module's,
    -- not the shelf's page, so the row copies it before it paints, as its
    -- spines do, for the pose to put back. Wallpaper.restore knows only the
    -- shelf's page, and filled a module's row with the library's wallpaper
    -- when a book opened from it inside a book (maintainer, PW5).
    if #faceout_fxs > 0 then
        local paint = row_group.paintTo
        local keep_ground = opts.keep_ground
        function row_group:paintTo(bb, x, y)
            local on_screen = require("lib/bookshelf_clip_bb").real(bb) == Screen.bb
            if on_screen then self._screen_x, self._screen_y = x, y end
            if keep_ground and on_screen then
                pcall(function()
                    local w, h = self.dimen.w, self.dimen.h
                    local g = self._ground
                    if not (g and g:getWidth() == w and g:getHeight() == h) then
                        if g then g:free() end
                        self._ground = Blitbuffer.new(w, h, bb:getType())
                    end
                    self._ground:blitFrom(require("lib/bookshelf_clip_bb").real(bb), 0, 0, x, y, w, h)
                end)
            end
            return paint(self, bb, x, y)
        end
        for _i, fx in ipairs(faceout_fxs) do fx.row = row_group end
    end
    return row_group
end

-- The tilt's lighting, matched to the PLANK's: the plank paints as if lit
-- from the camera -- its front face and front-top edge are the bright
-- parts -- so a book tipping forward turns its TOP toward that light (the
-- pages LIGHTEN) while its face turns away and down (darkens, most at the
-- foot, where the plank's shadow zone eats the global light too). And a
-- leaning book shades the shelf it leans over: a cast band grows down
-- from its feet across the plank's surface strip and front face. The
-- first two attempts -- a flat wash, then a head-dark gradient -- both
-- read wrong against this light (user reports). Banded blends: a handful
-- of rects cost nothing on a one-shot frame and e-ink's 16 greys can't
-- show finer steps anyway. Every blend flips black/white in night
-- (pre-invert space reverses which paint direction displays darker).
local TILT_FACE_HEAD   = 0.08   -- face darken at the head...
local TILT_FACE_FOOT   = 0.40   -- ...growing toward the shelf
local TILT_TOP_LIGHT   = 0.18   -- pages lighten, tipped into the light
local TILT_CAST_NEAR   = 0.35   -- cast shadow right under the feet...
local TILT_CAST_FAR    = 0.10   -- ...fading down the plank's front
local TILT_SHADE_BANDS = 12

local function _shadeRect(bb, x, y, w, h, by, night)
    if night then bb:lightenRect(x, y, w, h, by)
    else bb:darkenRect(x, y, w, h, by) end
end

local function _lightRect(bb, x, y, w, h, by, night)
    if night then bb:darkenRect(x, y, w, h, by)
    else bb:lightenRect(x, y, w, h, by) end
end

local function _gradeRect(bb, x, y, w, h, from, to, night)
    if not (w and h and w > 0 and h > 0) then return end
    local bands = math.min(TILT_SHADE_BANDS, h)
    for i = 0, bands - 1 do
        local y0 = y + math.floor(h * i / bands)
        local y1 = y + math.floor(h * (i + 1) / bands)
        if y1 > y0 then
            local t = (i + 0.5) / bands
            _shadeRect(bb, x, y0, w, y1 - y0, from + (to - from) * t, night)
        end
    end
end

local function _shadeTiltFace(bb, x, y, w, h, night)
    _gradeRect(bb, x, y, w, h, TILT_FACE_HEAD, TILT_FACE_FOOT, night)
end

local function _shadeTiltCast(bb, x, y, w, h, night)
    _gradeRect(bb, x, y, w, h, TILT_CAST_NEAR, TILT_CAST_FAR, night)
end

-- paintOpeningTilt(slot) — one-frame "book coming off the shelf" feedback,
-- painted straight onto the framebuffer like the cover grid's flex (e-ink
-- cannot animate through the blocking document open). The slot re-renders
-- itself with the tilt overrides -- foreshortened toward its feet, top
-- edge grown -- into a scratch buffer that is blitted over its on-screen
-- rect; the render cache is bypassed so the frame is never served later.
-- Returns the affected region (x, y, w, h) for the caller's refresh union,
-- or nothing when the slot has no usable geometry.
function SpineShelf.paintOpeningTilt(slot)
    -- A book lying in a stack opens untilted, its own way
    -- (lib/bookshelf_flat_stack_widget).
    if slot and slot.paintOpenFlat then return slot.paintOpenFlat() end
    local d = slot and slot.dimen
    if not (d and d.x and d.w and d.w > 4 and d.h > 8) then return end
    local bb = Screen.bb
    if not bb then return end
    local night = _nightMode()
    -- A leaning book stands upright to tip off the shelf. What its lean
    -- covered on screen was kept when it painted (_paintLeaned): it goes
    -- back first, the room it leaned over included. Over a wallpaper or a
    -- plank design its slot's part is the ground the tilt is laid on, as a
    -- kept ground is; over a plain page the slot's ground is page white, as
    -- for any book (what was kept there is the recess its white covered).
    local under = slot._under_at and slot._under
    local u = under and slot._under_at
    -- And it tips from where it stands lifted, the middle of its room
    -- (_standDx), not from its slot: the tilt goes on from the lift.
    local lx = d.x + (slot._standDx and slot:_standDx() or 0)
    local ok = pcall(function()
        if under then bb:blitFrom(under, u.x, u.y, 0, 0, u.w, u.h) end
        local c = Blitbuffer.new(slot.width, slot.height, bb:getType())
        -- Same page ground the cached render starts from, so the strip the
        -- shrinking spine vacates reads as the shelf background behind it.
        --
        -- Over a wallpaper that ground is a photograph, not a colour, so the
        -- picture's own pixels go in instead -- Wallpaper.patch, because this
        -- buffer is slot-sized and restore only serves screen-sized targets.
        -- Unlike the cached render this frame cannot alphablit its way out of
        -- the problem: the screen still holds the UNtilted spine, which would
        -- show through the strip the tilt vacates. Same fall-through as the
        -- plank's bevel cut -- no wallpaper, or an unusable one, and the white
        -- ground is still correct.
        local Wallpaper = SpineShelf.has_wallpaper
                          and select(2, pcall(require, "lib/bookshelf_wallpaper"))
                          or nil
        -- A spine that kept its ground (in a micro-module) has the real one.
        local kept = slot._ground and slot._ground:getWidth() == slot.width
                     and slot._ground:getHeight() == slot.height
        if kept then
            c:blitFrom(slot._ground, 0, 0, 0, 0, slot.width, slot.height)
        elseif under and SpineShelf.seeThrough() and lx >= u.x and lx + slot.width <= u.x + u.w then
            c:blitFrom(under, 0, 0, lx - u.x, d.y - u.y, slot.width, slot.height)
            kept = true
        end
        local patched = not kept and Wallpaper and Wallpaper.patch
            and Wallpaper.patch(c, 0, 0, lx, d.y, slot.width, slot.height)
        if kept then
            -- Put back exactly; the recess is already in it.
        elseif patched then
            -- patch() restores the RAW picture, which is a step brighter than
            -- the shelf around it: the recess shadow painted over this slot
            -- during the row's own paint is not in the backdrop. Put an
            -- equivalent back, or the book tilts forward out of a bright hole.
            --
            -- RAMPED, not flat. Flat was chosen because this is one
            -- transient frame and the slot is mostly covered by the tilting
            -- book -- but the part that is NOT covered is the strip above it,
            -- which is exactly where a uniform rectangle reads as a block
            -- pasted over the shelf (maintainer). The real recess fades in
            -- from nothing at the top, so fade this in too: same bands, same
            -- ease, same peak.
            pcall(function()
                local peak = RECESS_MAX * RECESS_TOP_FRAC
                local n    = RECESS_HALO_BANDS
                local step = math.max(1, math.floor(slot.height / n))
                for k = 0, n - 1 do
                    local t  = ((k + 1) / n) ^ RECESS_HALO_EASE
                    local by = k * step
                    local bh = (k == n - 1) and (slot.height - by) or step
                    if bh > 0 then
                        Wallpaper.shadeRect(c, 0, by, slot.width, bh, peak * t, night)
                    end
                end
            end)
        else
            c:paintRectRGB32(0, 0, slot.width, slot.height,
                             Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF))
        end
        slot._tilt = true
        slot:_renderInto(c, night)
        slot._tilt = nil
        -- The lighting split (see the constants above): pages tip INTO the
        -- front light, the face away from it, foot-dark.
        local r = slot._render_spine_rect
        if r then
            local edge = r.edge or 0
            if edge > 0 then
                _lightRect(c, r.x, r.y, r.w, edge, TILT_TOP_LIGHT, night)
            end
            _shadeTiltFace(c, r.x, r.y + edge, r.w, r.h - edge, night)
        end
        bb:blitFrom(c, lx, d.y, 0, 0, slot.width, slot.height)
        -- The tilt lifts the book too, and renders into a buffer of its own.
        SpineShelf.finishSlot(bb, lx, d.y, slot._paint_after,
                              slot._liftFrom and slot:_liftFrom(d.x) or (d.x - 1))
        c:free()
    end)
    slot._tilt = nil
    if not ok then
        logger.dbg("[bookshelf] spine opening tilt failed; skipping")
        return
    end
    -- The leaning book shades the plank in front of it: a cast band from
    -- its feet down over the surface strip and the front face (the slot
    -- ends one inset above the front-top edge; plank geometry from the
    -- descriptor the row hands every slot).
    local pk = slot.plank
    local band = pk and ((pk.face or pk.b) + pk.inset) or Screen:scaleBySize(8)
    pcall(function()
        _shadeTiltCast(bb, lx, d.y + d.h, d.w, band, _nightMode())
    end)
    -- The slot, where the book tips, and the room the lean reached into,
    -- put back above.
    local x0, x1 = math.min(d.x, lx), math.max(d.x, lx) + d.w
    if u then
        local y0 = math.min(d.y, u.y)
        x0, x1 = math.min(x0, u.x), math.max(x1, u.x + u.w)
        local y1 = math.max(d.y + d.h + band, u.y + u.h)
        return x0, y0, x1 - x0, y1 - y0
    end
    return x0, d.y, x1 - x0, d.h + band
end

-- paintFaceOutTilt(tile) — the face-out cover's opening feedback, matching
-- the spine tilt's perspective rather than the cover grid's straight-on
-- flex (user report: the flex reads wrong on this shelf, where the viewer
-- is slightly ABOVE the books -- the page block on top says so). The
-- cover foreshortens toward its feet and the page block grows down into
-- the freed strip: the book tipping forward off the shelf. The squashed
-- pixels come from the framebuffer capture; the block is REDRAWN taller
-- through FaceOutTopBlock's own painter, so tipping shows more page
-- lines rather than stretched ones. tile is the face-out CoverTile
-- (carries faceout_fx from rowWidget and _cover_card from its render).
-- Returns the affected region for the caller's refresh, or nothing.
function SpineShelf._paintFaceOutTip(tile)
    local fx = tile and tile.faceout_fx
    local card = tile and tile._cover_card
    local rect = card and card.dimen
    if not (fx and rect and rect.x and rect.w and rect.w > 8 and rect.h > 16) then
        return
    end
    local bb = Screen.bb
    if not bb then return end
    local depth = fx.depth or 0
    local freed = rect.h - math.floor(rect.h * SpineShelf.TILT_FACE_SCALE)
    if freed < 2 then return end
    -- Face and top from the module's one 2.5D model (see TILT_FACE_SCALE):
    -- the standing block is the book's thickness at the resting view
    -- angle, so tipping scales it by TILT_TOP_SCALE -- a doorstop tips to
    -- show a broad top, a novella barely any. Capped by `freed` so the
    -- block can never rise above its standing top edge (and the refresh
    -- rect).
    local grow = math.min(math.floor(depth * (SpineShelf.TILT_TOP_SCALE - 1)),
                          freed)
    -- The opening tilt continues the selection lift (user ruling): the
    -- standing book rises the same clearance a selection would give it as
    -- it tips (fx.lift; zero when the wrapper was built already lifted --
    -- the capture is at the lifted position and what sits under it is the
    -- lift shadow, which this painter cannot reproduce).
    local lift  = fx.lift or 0
    local ny    = rect.y + freed - lift             -- squashed cover top
    local block_y = ny - (depth + grow)             -- tipped block top
    local top0  = rect.y - depth                    -- standing silhouette top
    local ok = pcall(function()
        -- Squash the cover toward its (raised) feet.
        local src = Blitbuffer.new(rect.w, rect.h, bb:getType())
        src:blitFrom(require("lib/bookshelf_clip_bb").real(bb), 0, 0, rect.x, rect.y, rect.w, rect.h)
        local scaled = require("lib/bookshelf_scale").nearest(src, rect.w, rect.h - freed)
        local dy, sy, hh = ny, 0, rect.h - freed
        if dy < 0 then sy = -dy; hh = hh + dy; dy = 0 end
        if hh > 0 then
            bb:blitFrom(scaled, rect.x, dy, 0, sy, rect.w, hh)
        end
        src:free()
        scaled:free()
        -- The ground over whatever the rising silhouette no longer covers
        -- above the block, then the block, dropped/risen to meet the squashed
        -- cover's top.
        --
        -- Over a wallpaper that ground is the PICTURE, put back from the
        -- backdrop we already hold. A flat 0xFF here is the page colour in
        -- pre-invert space -- correct on paper, and a white hole by day or a
        -- black one at night over a picture, exactly the size of the gap the
        -- book vacates as it tilts. restore() takes screen coordinates and
        -- this paints straight to the framebuffer, so it is the plain
        -- restore, not the offscreen patch.
        if block_y > top0 then
            local wp_ok = false
            local ok_wp, Wallpaper = pcall(require, "lib/bookshelf_wallpaper")
            if ok_wp and Wallpaper.restore then
                wp_ok = Wallpaper.restore(bb, rect.x, top0, rect.w,
                                          block_y - top0)
                -- Same as the spine tilt: restore() brings back the bare
                -- picture, without the recess shadow that was over it.
                -- Ramped, for the same reason as the spine tilt: this strip
                -- is the part NOT covered by the tipping book, so a flat
                -- shade over it reads as a block pasted on the shelf.
                if wp_ok and Wallpaper.shadeRect then
                    pcall(function()
                        local h_    = block_y - top0
                        local peak  = RECESS_MAX * RECESS_TOP_FRAC
                        local n     = RECESS_HALO_BANDS
                        local step  = math.max(1, math.floor(h_ / n))
                        local night_ = _nightMode()
                        for k = 0, n - 1 do
                            local t  = ((k + 1) / n) ^ RECESS_HALO_EASE
                            local by = top0 + k * step
                            local bh = (k == n - 1) and (top0 + h_ - by) or step
                            if bh > 0 then
                                Wallpaper.shadeRect(bb, rect.x, by, rect.w, bh,
                                                    peak * t, night_)
                            end
                        end
                    end)
                end
            end
            if not wp_ok then
                bb:paintRectRGB32(rect.x, top0, rect.w, block_y - top0,
                                  Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF))
            end
        end
        local block = FaceOutTopBlock:new{
            dimen = Geom:new{ w = rect.w, h = depth + grow },
            look  = fx.look,
            binding = fx.binding,
        }
        block:paintTo(bb, rect.x, block_y)
        -- The strip the rising foot vacates: the plank's own banded
        -- surface, reproduced the way the spine's lifted under-strip
        -- does it (fx tells us where the surface starts).
        if lift > 0 then
            local pb = fx.plank_b or Screen:scaleBySize(6)
            local pf = fx.plank_face or pb
            -- The board's own depth, passed through. Reconstructing it as
            -- 3 * pb was right only while the surface WAS three edge units;
            -- once the board was deepened to match the books this refilled
            -- the vacated strip with a shelf less than half the right size.
            local ps = fx.plank_surf or (3 * pb)
            local surf_top = rect.y + rect.h + (fx.below or 0) - (ps + pf)
            for yy = rect.y + rect.h - lift, rect.y + rect.h - 1 do
                if yy >= surf_top then
                    bb:paintRectRGB32(rect.x, yy, rect.w, 1,
                                      _plankRowAt(yy - surf_top, ps))
                else
                    bb:paintRectRGB32(rect.x, yy, rect.w, 1,
                                      Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF))
                end
            end
        end
    end)
    if not ok then
        logger.dbg("[bookshelf] face-out opening tilt failed; skipping")
        return
    end
    -- Re-crisp the corner status glyphs at the squashed cover's new top:
    -- the capture carries their squashed ghosts, and the block redraw
    -- erased their above-card overhang; a full repaint shifted with the
    -- cover rides them along.
    if tile._overhang_glyph_widgets then
        for _i, gw in ipairs(tile._overhang_glyph_widgets) do
            local gd = gw.dimen
            if gd and gd.x and gd.w and gd.w > 0 then
                pcall(function() gw:paintTo(bb, gd.x, gd.y + freed - lift) end)
            end
        end
    end
    -- The lighting split (see the constants above): the page block tips
    -- INTO the front light and brightens; the cover face -- glyphs
    -- included, they sit on it -- darkens toward the shelf; and the
    -- hovering book casts down from its raised feet, over the strip it
    -- vacated and the plank in front.
    local band = fx.below or Screen:scaleBySize(10)
    pcall(function()
        local night = _nightMode()
        _lightRect(bb, rect.x, block_y, rect.w, depth + grow,
                   TILT_TOP_LIGHT, night)
        _shadeTiltFace(bb, rect.x, ny, rect.w, rect.h - freed, night)
        _shadeTiltCast(bb, rect.x, rect.y + rect.h - lift, rect.w,
                       lift + band, night)
    end)
    local top_all = math.min(top0, block_y)
    return rect.x, top_all, rect.w,
           (rect.y + rect.h + band) - top_all
end

-- paintFaceOutTilt(tile) -- the face-out's opening frame: the book pulled
-- off the shelf by an invisible hand on its right edge -- tipped forward,
-- turned so its fore-edge shows, lifted, and drawn a little toward you
-- (maintainer, 2026-10-04; the pose maths is lib/bookshelf_faceout_pose).
-- One frame, painted straight to the screen like the tilt it replaces.
--
--   1. The cover alone, painted into its own buffer: the favourite and
--      bookmark glyphs sit on the tile over the card, and are left behind.
--   2. The shelf as if the book were gone: its widget hidden and its recess
--      column zeroed for one paint of the row, over the page put back -- so
--      the neighbours' wedges reach into the gap, the plank is the plank,
--      and nothing of the standing book is left (the row repaint, not a
--      patch-up: four rounds of patching left a bright hole).
--   3. A soft contact shadow on the plank under the lifted book.
--   4. The fore-edge and top as page blocks between the cover boards, per
--      pixel through each face's inverse so the page lines follow the turn,
--      then the cover, per pixel through its inverse (one source column per
--      screen column smeared along the slanted edge), shaded as it turns
--      away from the light.
-- Falls back to the tip-forward tilt (_paintFaceOutTip) when the row did not
-- wire it up. Returns the region to refresh.
function SpineShelf.paintFaceOutTilt(tile)
    local fx = tile and tile.faceout_fx
    local card = tile and tile._cover_card
    local rect = card and card.dimen
    local row = fx and fx.row
    if not (fx and rect and rect.x and rect.w and rect.w > 8 and rect.h > 16
            and row and row._screen_x and row.dimen and fx.item and fx.col) then
        return SpineShelf._paintFaceOutTip(tile)
    end
    local bb = Screen.bb
    if not bb then return end
    local Pose = require("lib/bookshelf_faceout_pose")
    local night = _nightMode()
    local W, H = rect.w, rect.h
    local T = fx.thick or ((fx.depth or 0) / SpineShelf.VIEW_SIN)
    if T < 2 then T = 2 end
    local gap = math.floor(Screen:scaleBySize(SpineShelf.FACE_GAP_DP) * 0.8)
    -- Bound on the right (manga): the hand takes the LEFT edge, the
    -- fore-edge shows on the left (Pose's mirror), and the cover is read
    -- from its own right edge, its spine.
    local rtl = fx.rtl and true or false
    local P, info = Pose.pose(W, H, T, { x = rect.x, base_y = rect.y + rect.h, gap = gap, mirror = rtl })
    local rx, ry, rw, rh = row._screen_x, row._screen_y, row.dimen.w, row.dimen.h
    local function pt(x, y, z) local a, b = P(x, y, z); return { a, b } end
    local function tone(v)
        if night then v = 255 - v end
        return Blitbuffer.ColorRGB32(v, v, v, 0xFF)
    end
    local foot   -- the rect behind the book that step 2 puts back
    local src    -- the cover's copy, freed however the pose ends
    -- Every span on the screen: a lifted book can reach past its edge.
    local clip = { w = bb:getWidth(), h = bb:getHeight() }
    local ok, err = pcall(function()
        -- 1. The cover alone.
        src = Blitbuffer.new(W, H, bb:getType())
        src:blitFrom(require("lib/bookshelf_clip_bb").real(bb), 0, 0, rect.x, rect.y, W, H)
        local cx0, cy0 = card.dimen.x, card.dimen.y
        pcall(function() card:paintTo(src, 0, 0) end)
        card.dimen.x, card.dimen.y = cx0, cy0
        -- 2. The shelf as if the book were gone.
        local col, item = fx.col, fx.item
        local saved_h, saved_paint = col.h, rawget(item, "paintTo")
        col.h = 0
        item.paintTo = function() end
        -- Only where the book stands and tips, across the row's height (and
        -- its own shadow beside it): the whole row was put back and painted
        -- again to open one book (maintainer, PW5). The row paints through a
        -- clip, at its real place; a paint the clip can't take does the row.
        local ClipBB = require("lib/bookshelf_clip_bb")
        local margin = Screen:scaleBySize(8)
        local fx0 = math.max(rx, math.floor(math.min(rect.x, info.minx)) - margin)
        local fx1 = math.min(rx + rw, math.ceil(math.max(rect.x + rect.w, info.maxx)) + margin)
        -- From just above the book's top (its page block, which sits on the
        -- cover, and its selection ring included), not the row's: a plank design's drop (its shadow, an apron) from the
        -- row above reaches into this row's top, and only that row paints
        -- it. Put back from the row's top, it went missing behind the book
        -- (maintainer, PW5). The book never drew above its own top.
        local fy0 = math.max(ry, rect.y - math.ceil(fx.depth or 0) - margin)
        foot = { x = fx0, y = fy0, w = math.max(1, fx1 - fx0), h = math.max(1, ry + rh - fy0) }
        local function ground(r)
            -- A row in a Shelf module kept its own ground (rowWidget).
            local g = row._ground
            local ok_wp, Wallpaper = pcall(require, "lib/bookshelf_wallpaper")
            if g and g:getWidth() == rw and g:getHeight() == rh then
                bb:blitFrom(g, r.x, r.y, r.x - rx, r.y - ry, r.w, r.h)
            elseif not (ok_wp and Wallpaper.restore(bb, r.x, r.y, r.w, r.h)) then
                bb:paintRectRGB32(r.x, r.y, r.w, r.h, Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF))
            end
        end
        local ok_r, err_r = pcall(function()
            ground(foot)
            local ok_c = pcall(function() row:paintTo(ClipBB.new(bb, { foot }), rx, ry) end)
            if not ok_c then
                foot = { x = rx, y = ry, w = rw, h = rh }
                ground(foot)
                row:paintTo(bb, rx, ry)
            end
        end)
        item.paintTo = saved_paint
        col.h = saved_h
        if not ok_r then error(err_r, 0) end
        -- 3. The contact shadow on the plank surface, under the footprint.
        -- From where the book STANDS: a selected one is already raised, and
        -- `below` is measured from the standing foot, so measuring from the
        -- raised one put the shadow's top on the wall, its darkest edge a
        -- hard line where the lifted foot had been.
        do
            local pb = fx.plank_b or Screen:scaleBySize(6)
            local pf = fx.plank_face or pb
            local ps = fx.plank_surf or (3 * pb)
            local foot = rect.y + rect.h + (fx.raised or 0)
            local surf_top = foot + (fx.below or 0) - (ps + pf)
            local bl, br = P(0, 0, 0), P(W, 0, 0)
            local bbl, bbr = P(0, 0, -T), P(W, 0, -T)
            local xl = math.floor(math.min(bl, bbl)) - 2
            local xr = math.ceil(math.max(br, bbr)) + 2
            local mid, hw = (xl + xr) / 2, math.max(1, (xr - xl) / 2)
            local y_top, y_bot = surf_top + 1, foot + math.floor(pf * 0.6)
            local rows = math.max(1, y_bot - y_top)
            for yy = y_top, y_bot - 1, 2 do
                local fy = 1 - ((yy - y_top) / rows) ^ 1.5
                for x2 = xl, xr - 1, 2 do
                    local d2 = (x2 + 1 - mid) / hw
                    local f = 0.50 * (1 - d2 * d2) * fy
                    if f > 0.01 then _shadeRect(bb, x2, yy, 2, 2, f, night) end
                end
            end
        end
        -- 4. The faces.
        local skin = BookBinding.skin(fx.binding)
        local board = fx.look and (skin and _tintColor(fx.look, 0.8, night)
            or _boardColor(fx.look, night)) or tone(0x55)
        local bfrac = skin and math.max(1 / T, 0.025) or math.max(2 / T, 0.08)
        local function shadeFace(q, inv, colourAt)
            Pose.spansV(q, function(x, y0, y1)
                local run_y, run_c = y0, nil
                for y = y0, y1 do
                    local c = (y < y1) and colourAt(inv(x + 0.5, y + 0.5)) or false
                    -- rawequal: a Blitbuffer colour is cdata with an __eq
                    -- that LuaJIT calls against false too, and it indexes
                    -- the other side. The colours here are cached objects,
                    -- so identity is the right test anyway.
                    if not rawequal(c, run_c) then
                        if run_c then bb:paintRectRGB32(x, run_y, 1, y - run_y, run_c) end
                        run_y, run_c = y, c
                    end
                end
            end, clip)
        end
        local tones = {}
        local function cached(v)
            local c = tones[v]
            if not c then c = tone(v); tones[v] = c end
            return c
        end
        -- the fore-edge: u = 0 at the front board, 1 at the back
        local f0, f1, f2, f3 = pt(W, 0, 0), pt(W, 0, -T), pt(W, H, -T), pt(W, H, 0)
        local nf = Pose.stripes(pt(W, H / 2, 0), pt(W, H / 2, -T))
        shadeFace({ f0, f1, f2, f3 }, Pose.inverse(f0, f1, f2, f3), function(u, _v)
            local v = Pose.page(u, nf, bfrac)
            if v == "board" then return board end
            return cached(math.floor(v * (1 - 0.12 * math.max(0, math.min(1, u)))))
        end)
        -- the top: v = 0 at the front board, 1 at the back; the spine at u = 0
        local t0, t1, t2, t3 = pt(0, H, 0), pt(W, H, 0), pt(W, H, -T), pt(0, H, -T)
        local nt = Pose.stripes(pt(W / 2, H, 0), pt(W / 2, H, -T))
        shadeFace({ t0, t1, t2, t3 }, Pose.inverse(t0, t1, t2, t3), function(u, v)
            if u < 0.025 then return board end
            local p = Pose.page(v, nt, bfrac)
            if p == "board" then return board end
            return cached(math.min(255, p + 8))      -- tipped into the light
        end)
        -- the cover: each pixel from its own source pixel
        local q00, q10, q11, q01 = pt(0, 0, 0), pt(W, 0, 0), pt(W, H, 0), pt(0, H, 0)
        local cin = Pose.inverse(q00, q10, q11, q01)
        -- Raw memory copy when it is safe (an unrotated buffer of a byte-wide
        -- or wider type, which src shares); the converting accessors else.
        local raw = (not bb.getRotation or bb:getRotation() == 0)
                    and bb:getType() ~= Blitbuffer.TYPE_BB4
        Pose.spansV({ q00, q10, q11, q01 }, function(x, y0, y1)
            for y = y0, y1 - 1 do
                local u, v = cin(x + 0.5, y + 0.5)
                local su, sv = math.floor(u * W), math.floor((1 - v) * H)
                if rtl then su = W - 1 - su end
                if su < 0 then su = 0 elseif su > W - 1 then su = W - 1 end
                if sv < 0 then sv = 0 elseif sv > H - 1 then sv = H - 1 end
                if raw then
                    bb:getPixelP(x, y)[0] = src:getPixelP(su, sv)[0]
                else
                    bb:setPixel(x, y, src:getPixel(su, sv))
                end
            end
            -- turned away from the light, darker toward the foot
            local h = y1 - y0
            for k = 0, 3 do
                local by0 = y0 + math.floor(h * k / 4)
                local by1 = y0 + math.floor(h * (k + 1) / 4)
                if by1 > by0 then
                    _shadeRect(bb, x, by0, 1, by1 - by0, 0.10 + 0.22 * ((k + 0.5) / 4), night)
                end
            end
        end, clip)
    end)
    if src then src:free() end
    if not ok then
        logger.dbg("[bookshelf] face-out opening pose failed, tipping instead:", err)
        return SpineShelf._paintFaceOutTip(tile)
    end
    -- The footprint was repainted, and the pose may rise above the row.
    foot = foot or { x = rx, y = ry, w = rw, h = rh }
    local x0 = math.min(foot.x, math.floor(info.minx))
    local y0 = math.min(foot.y, math.floor(info.miny))
    local x1 = math.max(foot.x + foot.w, math.ceil(info.maxx))
    local y1 = math.max(foot.y + foot.h, math.ceil(info.maxy))
    return x0, y0, x1 - x0, y1 - y0
end

-- drainTileStats() -> ms, n since the last drain: face-out tile build cost
-- (cover load included). Logged by the widget's spine turn summary.
function SpineShelf.drainTileStats()
    local ms, n = SpineShelf._tile_ms or 0, SpineShelf._tile_n or 0
    SpineShelf._tile_ms, SpineShelf._tile_n = 0, 0
    return ms, n
end

-- drainRenderStats() -> n, ms since the last drain: how many slot renders
-- (cache misses) a paint pass cost. Logged by the widget's perf lines.
function SpineShelf.drainRenderStats()
    local n, ms = SpineShelf._renders or 0, SpineShelf._render_ms or 0
    local samples = SpineShelf._samples or 0
    SpineShelf._renders, SpineShelf._render_ms, SpineShelf._samples = 0, 0, 0
    return n, ms, samples
end

SpineShelf._SpineBookSlot = SpineBookSlot  -- for tests and series boxes
SpineShelf._itemCallback = _itemCallback    -- a stack's books dispatch as spines
SpineShelf.boardColor = _boardColor

return SpineShelf
