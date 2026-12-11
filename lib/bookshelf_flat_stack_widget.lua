-- lib/bookshelf_flat_stack_widget.lua
-- Lay flat: a stack of books lying on their sides on a Spines shelf, drawn
-- from a stack entry (lib/bookshelf_flat_stack's fold). Bottom book on the
-- plank, each book centred on the longest; each one's standing spine
-- (SpineShelf.renderSpineFace, the spine painter and its cache) turned so
-- its title reads left to right, then its own top face: its cover seen from
-- above at the shelf camera's angle, or its spine colour when it has none.
-- The book above paints over it, so a lower book's face shows only where it
-- is longer than the book on it (FlatStack.faces).
--
-- A flat box set (Series boxes: Lay flat; entry.series_box.style "flat")
-- is drawn the same way from its members (series_boxes.flatGeometry), on a
-- band at the foot carrying the series name, the box's own cover on the top
-- face, and every tap drills into the box as other box styles do.
--
-- The turned spines are made once and kept on the widget (for the night
-- state and ground they were made on). The mapped faces live in a small
-- module cache, so a page turn, which builds new widgets, does not decode
-- the covers again.
local InputContainer = require("ui/widget/container/inputcontainer")
local Geom           = require("ui/geometry")
local GestureRange   = require("ui/gesturerange")
local Blitbuffer     = require("ffi/blitbuffer")
local Screen         = require("device").screen
local FlatStack      = require("lib/bookshelf_flat_stack")
local SpineLayout    = require("lib/bookshelf_spine_layout")
local logger         = require("logger")

local function _shelf() return require("lib/bookshelf_spine_shelf") end

local function _night()
    local ok, on = pcall(function()
        return require("lib/bookshelf_night_mode_sync").active()
    end)
    return ok and on or false
end

local function _free(bb)
    if bb and bb.free then pcall(bb.free, bb) end
end

-- standHeight(L, aspect, no_top_edge) -> h: the standing height whose front
-- face (h less the page block renderSpineFace cuts off) is L, so a book lies
-- as long as the plan made it. Within a pixel where the block's rounding
-- steps over L.
local function _standHeight(L, aspect, no_top_edge)
    local SpineShelf = _shelf()
    local h = L
    for _ = 1, 6 do
        local nh = L + SpineShelf.carvedTopEdge(h, aspect, no_top_edge)
        if nh == h then break end
        h = nh
    end
    return h
end

-- ── Mapped faces, across rebuilds ───────────────────────────────────────────
-- Keyed by book, length, face height, turn and night; FIFO-bounded, the
-- cache owns the buffers and frees what it evicts. A widget looks its faces
-- up at paint time and blits at once, so an eviction never pulls a buffer
-- out from under it.
local FACE_CACHE_MAX = 24
local _faces, _face_order = {}, {}

local function _faceDrop(key)
    local bb = _faces[key]
    _faces[key] = nil
    _free(bb)
end

local function _facePut(key, bb)
    if _faces[key] then
        _faceDrop(key)
        for i = #_face_order, 1, -1 do
            if _face_order[i] == key then table.remove(_face_order, i) end
        end
    end
    _faces[key] = bb
    _face_order[#_face_order + 1] = key
    while #_face_order > FACE_CACHE_MAX do
        _faceDrop(table.remove(_face_order, 1))
    end
end

-- ── A twist's parts, across rebuilds ────────────────────────────────────────
-- A page turn builds new widgets, and a twisted stack's every book makes
-- its parts again (its sheared cover J and its edges, its end face, its
-- spine's runs), though none of them depends on the widget: only on the
-- book's cover and tone, its size and twist, the book on it (its clip),
-- night and ground. Kept here under all of that (_twistKey), FIFO-bounded;
-- the cache owns the buffers (a widget's own copy of the spine, rec.bb, is
-- never in it: the spine's runs are, and paint reads the widget's spine).
-- An evicted entry is marked dead before its buffers are freed, and a
-- widget that kept its parts makes them again (_turnedParts checks), so
-- an eviction never pulls a buffer out from under a paint.
local TWIST_PARTS_MAX = 48
local _twparts, _twparts_order = {}, {}

local function _twistDrop(key)
    local e = _twparts[key]
    _twparts[key] = nil
    if not e then return end
    e.dead = true
    if e.top then _free(e.top.buf) end
    if e.ends then _free(e.ends.buf) end
end

local function _twistPut(key, e)
    if _twparts[key] then
        _twistDrop(key)
        for i = #_twparts_order, 1, -1 do
            if _twparts_order[i] == key then table.remove(_twparts_order, i) end
        end
    end
    _twparts[key] = e
    _twparts_order[#_twparts_order + 1] = key
    while #_twparts_order > TWIST_PARTS_MAX do
        _twistDrop(table.remove(_twparts_order, 1))
    end
end

-- The darker edge round each face's visible part: what the face shows there,
-- darkened (lightened in a night frame, whose invert turns it dark), 1px.
local EDGE_STRENGTH = 0.45

local function _edgePx() return math.max(1, Screen:scaleBySize(1)) end

-- _edgeTone(fill, night) -> ColorRGB32: a face's own colour darkened by hand
-- (lightened in a night frame, whose invert turns it dark), as the edge is
-- where there is no blender: a coverless square face's, and every twisted
-- face drawn in its tone.
local function _edgeV(v, night)
    if night then return math.floor(v + (255 - v) * EDGE_STRENGTH) end
    return math.floor(v * (1 - EDGE_STRENGTH))
end
local function _edgeTone(fill, night)
    return Blitbuffer.ColorRGB32(_edgeV(fill.r, night), _edgeV(fill.g, night), _edgeV(fill.b, night), 0xFF)
end

-- _shadeEdges(bb, rects, night, fill): darken each { x, y, w, h } of an edge.
local function _shadeEdges(bb, rects, night, fill)
    local ok_w, Wallpaper = pcall(require, "lib/bookshelf_wallpaper")
    for _, r in ipairs(rects) do
        local done = ok_w and Wallpaper and Wallpaper.shadeRect
                     and Wallpaper.shadeRect(bb, r[1], r[2], r[3], r[4], EDGE_STRENGTH, night)
        if not done and fill and fill.r then
            -- No blender: a coverless face's own colour, darkened by hand.
            bb:paintRectRGB32(r[1], r[2], r[3], r[4], _edgeTone(fill, night))
        end
    end
end

local function _edge(bb, x, y, w, h, night, fill)
    local px = _edgePx()
    if w < 1 or h < 1 then return end
    local rects = { { x, y, w, math.min(px, h) } }
    if h > px then rects[#rects + 1] = { x, y + h - px, w, px } end
    if h > 2 * px then
        rects[#rects + 1] = { x, y + px, math.min(px, w), h - 2 * px }
        if w > px then rects[#rects + 1] = { x + w - px, y + px, px, h - 2 * px } end
    end
    _shadeEdges(bb, rects, night, fill)
end

local Stack = InputContainer:extend{
    entry     = nil,   -- the stack entry (FlatStack.fold), or a flat box's
                       -- (its series_box carries the stack)
    width     = nil,   -- px, the entry's width
    height    = nil,   -- px, the row's standing height; books stand on its foot
    callbacks = nil,
    selected_filepath = nil,
    selection = nil,
    plank     = nil,
    show_author = nil,
    room_left  = nil,  -- px of free row left of the stack (the empty part of
                       -- the gap before it, the margin at a row's start): a
                       -- turned book may reach that far, never further
    room_right = nil,  -- the same right of it (nil, either: no limit)
    twist      = nil,  -- true: a loose stack rests untidy, each book a
                       -- little turned and slid (FlatStack.twistOf); never
                       -- a box set
    twist_room_left  = nil,  -- the room a resting twist may reach into
    twist_room_right = nil,  -- either side (nil: room_left, room_right)
}

-- A turned book casts no shadow (the shelf under and beside it is as where
-- no book lies: _syncRecess); DROP_DP is the margin the refresh keeps below
-- its lowest corner.
local DROP_DP = 6
-- ShadowAssets' dp layout (halo above a book, side wedge past its end),
-- read without loading the masks; the shipped values if it cannot load.
local function _shadowDP()
    local ok, SA = pcall(require, "lib/bookshelf_shadow_assets")
    return (ok and type(SA) == "table" and SA.DP) or { halo = 6, side = 16 }
end

function Stack:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    local sb = self.entry and self.entry.series_box
    if sb and sb.style == "flat" then
        -- A box set laid flat: the box, which every tap drills into, and the
        -- band its books stand on.
        self._box = self.entry.book
        self._band = sb.band_h or 0
    else
        self._band = 0
        -- The top book, for a tap on the wall above. Not .book: tree walks
        -- that find a book's tile by .book (BookshelfWidget:_shelfSlotRect)
        -- take every book of a stack from the row's registry, turn and all.
        self._top = self.entry and self.entry.book
    end
    self._drop = math.max(1, Screen:scaleBySize(DROP_DP))
    self._side = Screen:scaleBySize(_shadowDP().side or 16)
    -- The widget and what a turned or twisted book reaches past it: its page
    -- block and cover out to either side, a bottom book's forward end below,
    -- the side wedges either side. What the selection repaint refreshes (the
    -- proxies' dimen), the same for every book of the stack, so a repaint
    -- that sets one down and turns another covers both.
    local left, right, below = 0, 0, 0
    if not self._box and self:_stack() then
        for i, p in ipairs(self:_layout().books) do
            for _, pose in ipairs({ self:_poseOf(i) or false, self:_twistOf(i) or false }) do
                if pose then
                    left = math.max(left, math.ceil(-(p.x + pose.dx + pose.xl)))
                    right = math.max(right, math.ceil(p.x + pose.dx + pose.xr - self.width))
                    if i == 1 then below = math.max(below, math.ceil(pose.below)) end
                end
            end
        end
        left, right, below = left + self._side, right + self._side, below + self._drop
    end
    self._left, self._right = left, right
    self._reach = Geom:new{ w = self.width + left + right, h = self.height + below }
    -- A twisted stack's books reach past its box as they rest, so taps
    -- there are asked too (and fall through off the books: _hit).
    local function range()
        if self._swung_fp or self:_twisted() then return self._reach end
        return self.dimen
    end
    self.ges_events = {
        Tap       = { GestureRange:new{ ges = "tap",        range = range } },
        Hold      = { GestureRange:new{ ges = "hold",       range = range } },
        DoubleTap = { GestureRange:new{ ges = "double_tap", range = range } },
    }
    local sel = self.selected_filepath
    if sel and not self._box and self:_indexOf(sel) then self._swung_fp = sel end
end

function Stack:getSize() return self.dimen end

-- _stack() -> the stack drawn: a loose stack's, or a flat box's.
function Stack:_stack()
    local e = self.entry
    return e and (e.stack or (e.series_box and e.series_box.stack))
end

-- _twisted() -> true for a loose stack resting untidy (twist; never a box
-- set): every book posed at its twist.
function Stack:_twisted()
    return (self.twist and not self._box) and true or false
end

-- _lieOf(i) -> L, t, fh, D, x | nil: book i as it lies, for a pose: its
-- length and thickness as painted (its drawn spine once built), its face
-- height, the cover depth its face is drawn at, and its x in the widget (the
-- built one, re-centred on its drawn spine, once built). nil when there is
-- no such book or too little of it to turn.
function Stack:_lieOf(i)
    local st = self:_stack()
    if not (st and i and st.books and st.books[i]) then return nil end
    local rec = self._built and self._built.books[i]
    local L = (rec and rec.bb and rec.bb:getWidth()) or (st.lengths and st.lengths[i]) or 0
    local t = (rec and rec.bb and rec.bb:getHeight()) or (st.thick and st.thick[i]) or 0
    local fh = (st.face_hs and st.face_hs[i]) or (i == #st.books and st.face_h) or 0
    local D = (fh > 0) and (fh / SpineLayout.VIEW_SIN)
              or (st.depths and st.depths[i]) or L
    if L < 2 or t < 1 then return nil end
    local x = (rec and rec.x) or self:_layout().books[i].x
    return L, t, fh, D, x
end

-- _poseOf(i, deg) -> FlatStack.turnPose | nil: book i turned by deg
-- (default TURN_DEG), as painted (its drawn spine once built), its cover's
-- depth the one its face is drawn at. Kept per book and turn.
function Stack:_poseOf(i, deg)
    local L, t, fh, D, x = self:_lieOf(i)
    if not L then return nil end
    deg = deg or FlatStack.TURN_DEG
    self._poses = self._poses or {}
    local key = table.concat({ i, deg, L, t, fh, x }, ":")
    local P = self._poses[key]
    if not P then
        P = FlatStack.fitPose(L, t, D, deg, x, self.width, self.room_left, self.room_right)
        P.fh = fh
        self._poses[key] = P
    end
    return P
end

-- _twistOf(i) -> FlatStack.twistPose | nil: book i resting twisted on an
-- untidy stack: its own twist and slide (FlatStack.twistOf, from its pose
-- key), kept to the twist room. nil unless the stack is twisted (never a box
-- set) and book i can be posed. A book fitted square and unslid still gets
-- its pose, so its whole face is drawn under a twisted or slid book. Its
-- clip cuts its face and end rows that rise above the book on it, over
-- that book's twisted outline: square paint shows none of them there, and
-- taps agree. Worked out from the built spines once built; kept per book
-- while it and the book on it lie as they did (a build that draws them
-- as laid out keeps init's).
function Stack:_twistOf(i)
    if not self:_twisted() then return nil end
    local L, t, fh, D, x = self:_lieOf(i)
    if not L then return nil end
    self._twists = self._twists or {}
    local st = self:_stack()
    -- The book on it, whose outline clips this one.
    local nL, nt, nfh, nx
    if i < #st.books then nL, nt, nfh, nx = self:_lieOf(i + 1) end
    local got = self._twists[i]
    if got and got.L == L and got.t == t and got.fh == fh and got.x == x
            and got.nL == nL and got.nt == nt and got.nfh == nfh and got.nx == nx then
        return got.pose
    end
    local deg, slide_dp = FlatStack.twistOf(_shelf().poseKey(st.books[i].book))
    if not deg then deg, slide_dp = 0, 0 end
    -- scaleBySize rounds up: scaled unsigned, so a slide either way is as
    -- long.
    local slide = (slide_dp < 0 and -1 or 1) * Screen:scaleBySize(math.abs(slide_dp))
    local room_l, room_r = self.twist_room_left, self.twist_room_right
    if room_l == nil then room_l = self.room_left end
    if room_r == nil then room_r = self.room_right end
    local P = FlatStack.twistPose(L, t, D, deg, slide, x, self.width, room_l, room_r)
    P.fh = fh
    local Q = (i < #st.books) and self:_twistOf(i + 1)
    if Q then
        -- The book on it, in this book's frame: its twisted outline, its
        -- face top over its thickness.
        local _, _, fh_n, _, x_n = self:_lieOf(i + 1)
        local base = x + P.dx
        P.clip = { y = -((st.thick and st.thick[i + 1] or 0) + fh_n),
                   x0 = math.floor(x_n + Q.dx + Q.xl - base),
                   x1 = math.ceil(x_n + Q.dx + Q.xr - base) }
    end
    self._twists[i] = { L = L, t = t, fh = fh, x = x, nL = nL, nt = nt, nfh = nfh, nx = nx, pose = P }
    return P
end

-- _posesNow() -> { [i] = pose }: every book drawn posed now: the one turned
-- out (_turned) with its turn, every other book of a twisted stack with its
-- twist. Empty for a square stack with nothing turned.
function Stack:_posesNow()
    local out = {}
    local ti, tpose = self:_turned()
    if self:_twisted() then
        local st = self:_stack()
        for i = 1, #((st and st.books) or {}) do
            if i ~= ti then out[i] = self:_twistOf(i) end
        end
    end
    if ti then out[ti] = tpose end
    return out
end

-- _turned() -> i, pose | nil: the book drawn turned and its pose: the one
-- opening (the opening's turn, _paintOpen) or else the selected one.
function Stack:_turned()
    local fp = self._opening or self._swung_fp
    local i = fp and self:_indexOf(fp)
    if not i then return nil end
    local pose = self:_poseOf(i)
    if not pose then return nil end
    if self._opening then
        -- The same turn and place, slid out toward the viewer.
        local slid = setmetatable({}, getmetatable(pose))
        for k, val in pairs(pose) do slid[k] = val end
        slid.dy = self:_slideOf(i, pose)
        pose = slid
    end
    return i, pose
end

-- _slideOf(i, pose) -> px: how far down the opening slides book i toward
-- the viewer: FlatStack.OPEN_SLIDE_DP, every book, the bottom one over the
-- plank's edge and front face too. One frame before the reader opens; the
-- shelf paints everything again when it comes back.
function Stack:_slideOf(_i, _pose)
    return math.max(0, Screen:scaleBySize(FlatStack.OPEN_SLIDE_DP))
end

-- _turnMap() -> { [i] = pose }: every book drawn posed now (_posesNow), as
-- FlatStack.bookAt takes it, so a tap finds each where it is drawn.
function Stack:_turnMap()
    return self:_posesNow()
end

-- _indexOf(fp) -> i | nil: where a book lies in the stack, bottom first.
function Stack:_indexOf(fp)
    local st = self:_stack()
    for i, be in ipairs((st and st.books) or {}) do
        if be.book and be.book.filepath == fp then return i end
    end
end

-- ── Taps ────────────────────────────────────────────────────────────────────
-- Each lying book answers as its spine would (SpineBookSlot's onTap, onHold,
-- onDoubleTap): the book under the finger, found from the tap's height.

-- _hit(ges) -> book | nil: the book a gesture lands on: only where that book
-- is drawn as it now lies (its spine, the cover showing on top, a turned
-- book's page block; FlatStack.bookAt, strict). Nil anywhere else in or
-- round the stack (the wall above it, beside a shorter book, the halo), so
-- the gesture is the shelf's: a tap there puts a selected book back, as a
-- tap on empty shelf does, or does nothing.
function Stack:_hit(ges)
    local st = self:_stack()
    if not st then return self._top end
    local d = self.dimen
    if not (ges and ges.pos) then return self._top end
    -- bookAt measures from the top of the top book's face; a lower book's
    -- face can rise above it (y < 0 there).
    local sum_t = 0
    for _, tt in ipairs(st.thick or {}) do sum_t = sum_t + tt end
    local n = #(st.thick or {})
    local face = (st.face_hs and st.face_hs[n]) or st.face_h or 0
    local foot = (d.y or 0) + self.height - (self._band or 0)
    local y = ges.pos.y - (foot - sum_t - face)
    local x = ges.pos.x - (d.x or 0)
    local i = FlatStack.bookAt(st, y, x, self.width, self:_drawn(), self:_turnMap(), true)
    local be = i and st.books[i]
    return be and be.book or nil
end

function Stack:onTap(_arg, ges)
    local cbs = self.callbacks
    if self._box then
        -- A flat box set opens as every box style does, wherever it is tapped.
        local cb = cbs and cbs.on_series_tap
        if cb then cb(self._box) return true end
        return false
    end
    local b = self:_hit(ges)
    if not b then return false end
    local cb = _shelf()._itemCallback(cbs, b, "tap")
    -- Rendezvous for an opening effect (lib/bookshelf_module_open), as a
    -- spine sets it: the tapped book's proxy.
    if cb then _shelf().last_tapped_slot = self:_openSlot(b.filepath) end
    if cb then cb(b) return true end
end

function Stack:onHold(_arg, ges)
    if self._box then
        local cb = self.callbacks and self.callbacks.on_series_hold
        if cb then cb(self._box) return true end
        return false
    end
    local b = self:_hit(ges)
    if not b then return false end
    local cb = _shelf()._itemCallback(self.callbacks, b, "hold")
    if cb then cb(b) return true end
end

function Stack:onDoubleTap(_arg, ges)
    if self._box then return self:onTap(_arg, ges) end
    local b = self:_hit(ges)
    if not b then return false end
    local cbs = self.callbacks
    if b.filepath and not b.is_opds_nav and cbs and cbs.on_book_open then
        _shelf().last_tapped_slot = self:_openSlot(b.filepath)
        cbs.on_book_open(b)
        return true
    end
end

-- ── Selection ───────────────────────────────────────────────────────────────
-- The selected book turns toward the viewer about the upright through its
-- right front corner (FlatStack.turnPose, TURN_DEG) in place of a standing
-- book's lift: its spine slopes down to the left over the top of the one
-- below, its cover shows on top where the book above leaves it, and its page
-- block at its left end. Its right end and the books above it stay put.

function Stack:swungFilepath() return self._swung_fp end

-- _setSwung(fp, on) -> true: turn a book of this stack out, or set it back.
-- Only state: the selection repaint's dirty region (the proxies' dimen,
-- which reaches as far as any book of the stack turns) repaints the stack.
function Stack:_setSwung(fp, on)
    if on then
        if self:_indexOf(fp) then self._swung_fp = fp end
    elseif self._swung_fp == fp then
        self._swung_fp = nil
    end
    self:_syncRecess()
    return true
end

-- attachRecess(cols, x0): the row's recess columns for this stack
-- (FlatStack.shadowColumns, row-local, the stack's left at x0), which the
-- row's recess paints from on every repaint. A turned book casts nothing:
-- while one is out the columns are those of the books still lying
-- (_syncRecess), so where it lay and wherever it reaches the shelf is as
-- it is where no book lies.
function Stack:attachRecess(cols, x0)
    self._recess, self._recess_x0 = cols, x0 or 0
    for _, c in ipairs(cols or {}) do
        -- The halo over these columns is the stack's to paint (_paintHalo).
        c.no_halo = true
    end
    self:_syncRecess()
end

-- _columns() -> the recess columns as the row paints them now (each
-- column's replace list in its place).
function Stack:_columns()
    local cols = self._recess
    if not cols then return nil end
    local out = {}
    for _, c in ipairs(cols) do
        if c.replace then
            for _, r in ipairs(c.replace) do out[#out + 1] = r end
        else
            out[#out + 1] = c
        end
    end
    return out
end

-- _paintHalo(bb, x, y, night): the halo over each column the row paints for
-- this stack, as ShadowAssets.paintRow paints it for any other (it skips
-- these); none over a turned book. A twisted stack's: none over the steps
-- of a slanted end (its side's wedge runs up them), and one over each end
-- face no column stands under (_halos).
-- Where the row paints mask shadows only (shadowAssets): without them, or
-- when the masks do not load, its banded painter draws its own.
function Stack:_paintHalo(bb, x, y, night)
    local cols = self:_columns()
    local SS = _shelf()
    if not (cols and #cols > 0 and SS.shadowsEnabled()) then return end
    if SS.shadowAssets and not SS.shadowAssets() then return end
    if type(bb.canUseCbb) == "function" and not bb:canUseCbb() then return end
    if not bb.alphablitFrom then return end
    local ok_s, ShadowAssets = pcall(require, "lib/bookshelf_shadow_assets")
    if not (ok_s and ShadowAssets and ShadowAssets.get and ShadowAssets.top) then return end
    pcall(function()
        local colour = type(bb.getType) == "function" and bb:getType() == Blitbuffer.TYPE_BBRGB32
        local a = ShadowAssets.get(night, colour)
        if not a then return end
        local stand = self.height
        local x0 = self._recess_x0
        for _, c in ipairs(cols) do
            if not c.slant then
                ShadowAssets.top(bb, a, x + c.x - x0, c.w, y + stand - math.min(c.h, stand))
            end
        end
        for _, r in ipairs(self._halos or {}) do
            ShadowAssets.top(bb, a, x + r.x - x0, r.w, y + stand - math.min(r.h, stand))
        end
    end)
end

-- _syncRecess(): with a book turned out, the stack's columns stand in for
-- those of the other books where they lie (FlatStack.shadowColumns leaving
-- it out: the first column's replace, the others' empty), so the recess
-- paints the empty shelf wherever the turned book uncovers where it lay or
-- reaches out over the wall beside the pile, and the turned book casts no
-- shadow of its own; set down, the columns paint as they are. A twisted
-- stack's columns always stand in, the posed ones (_posedRecess), the
-- turned book left out of them as ever.
function Stack:_syncRecess()
    local cols = self._recess
    if not cols then return end
    local i = self:_turned()
    local first
    for _, c in ipairs(cols) do
        c.replace = nil
        if not first or c.x < first.x then first = c end
    end
    self._halos = nil
    -- With spine shadows off (Performance tweaks) no recess, halo or
    -- pocket is painted: nothing to work out.
    local posed = first and self:_twisted() and _shelf().shadowsEnabled()
                  and self:_posedRecess(i, first.x)
    if posed then
        for _, c in ipairs(cols) do c.replace = (c == first) and posed.cols or {} end
        self._halos = posed.cols.halos
        return
    end
    if not (i and first) then return end
    local others = FlatStack.shadowColumns(self:_stack(), first.x, nil, i)
    for _, c in ipairs(others) do c.no_halo = true end
    for _, c in ipairs(cols) do c.replace = (c == first) and others or {} end
end

-- A twisted pile's posed columns and pockets, across rebuilds: keyed on
-- everything they are worked out from (_recessKey), FIFO-bounded. Plain
-- tables, nothing to free.
local RECESS_MAX = 16
local _recess, _recess_order = {}, {}

-- _recessKey(st, spans, w, x0, i) -> string: a pile's posed columns' inputs:
-- where it stands, the book left out, and each book's span, thickness,
-- face and pose (its size, twist, slide and clip).
local function _recessKey(st, spans, w, x0, i)
    local out = { w, x0, i or "-" }
    for k, sp in ipairs(spans) do
        local P = sp.pose
        out[#out + 1] = table.concat({ sp.x, sp.w, (st.thick or {})[k] or 0,
            (st.face_hs and st.face_hs[k]) or (k == #spans and st.face_h) or 0,
            P and P.L or "", P and P.t or "", P and P.D or "", P and P.deg or "", P and P.dx or "",
            sp.at or "", P and P.clip and P.clip.y or "", P and P.clip and P.clip.x0 or "",
            P and P.clip and P.clip.x1 or "" }, ",")
    end
    return table.concat(out, "|")
end

-- dropRecessCache(): forget the kept posed columns (tests).
function Stack.dropRecessCache()
    _recess, _recess_order = {}, {}
end

-- _posedRecess(i, x0) -> { cols, pockets } | nil: a twisted stack's recess
-- columns (FlatStack.shadowColumns over its posed spans, from x0, book i
-- turned out and left out; cols.halos the halo over an end face no column
-- stands under) and its pockets (FlatStack.pockets over the twists: with
-- none turned, from these same columns; with one turned, the ones worked
-- out with none turned, the turned book where it lay). Worked out once per
-- build, the none-turned result kept beside the turned one, so a select
-- works out one set of columns and a set-down none; never per paint. nil
-- when no book rests posed, and before the first build: the twists then
-- are the laid-out ones, which the build replaces at once (readyRecess
-- builds before the row's recess reads the columns), so working them out
-- would be thrown away.
function Stack:_posedRecess(i, x0)
    local built = self._built
    if not built then return nil end
    local key = i or false
    local kept = self._posed
    if not (kept and kept.built == built and kept.x0 == x0) then
        kept = { built = built, x0 = x0 }
        self._posed = kept
    end
    local got = kept[key]
    if got ~= nil then return got or nil end
    local none = i and self:_posedRecess(nil, x0) or nil
    -- Every book at its twist (not its turn: the turned one is left out).
    local st, drawn = self:_stack(), self:_drawn()
    local twists, any = {}, false
    for k = 1, #st.books do
        local P = k ~= i and self:_twistOf(k)
        if P then twists[k], any = P, true end
    end
    if not any then kept[key] = false; return nil end
    local spans = FlatStack.posedSpans(st, self.width, drawn, twists)
    -- The same pile in the same place worked out before (a page turned
    -- back to, a rebuild): read, never changed, so shared.
    local rk = _recessKey(st, spans, self.width, x0, i)
    got = _recess[rk]
    if not got then
        local cols = FlatStack.shadowColumns(st, x0, nil, i, spans)
        for _, c in ipairs(cols) do c.no_halo = true end
        -- The pockets read the pile's columns with every book in: these,
        -- when none is turned out.
        local pockets = none and none.pockets
            or FlatStack.pockets(st, self.width, drawn, spans, (not i) and cols or nil, x0)
        got = { cols = cols, pockets = pockets }
        _recess[rk] = got
        _recess_order[#_recess_order + 1] = rk
        while #_recess_order > RECESS_MAX do _recess[table.remove(_recess_order, 1)] = nil end
    end
    kept[key] = got
    return got
end

-- readyRecess(): the row's recess paints before the books, from the columns
-- this stack hands it; a twisted stack's follow its spines as built
-- (_posedRecess), so before the recess reads them the stack builds them
-- now if they are stale (as its own paint would, just after), and the
-- build re-syncs the columns. Nothing for a square stack, whose columns are
-- its lengths'.
function Stack:readyRecess()
    if self._recess and self:_twisted() then self:_ready() end
end

-- _proxy(fp) -> the stand-in for one book of the stack in the row's
-- registry (rowWidget's slots_by_fp): no .entry, so the selection repaint
-- takes its _setLifted path; dimen covers the turn. hitRect() -> the book as
-- drawn, for a tap (BookshelfWidget:_shelfBookAtPos): the turn's reach runs
-- over the spines either side, which a tap there must not take for this.
function Stack:_proxy(fp)
    self._proxies = self._proxies or {}
    local px = self._proxies[fp]
    if not px then
        local i = self:_indexOf(fp)
        local be = i and self:_stack().books[i]
        local widget = self
        px = { dimen = self._reach, book = be and be.book,
               _setLifted = function(_, on) return widget:_setSwung(fp, on) end,
               hitRect = function() return widget:_lyingRect(fp) end }
        -- A flat box drills in: none of its members opens from the pile,
        -- so none is drawn out of it if opened some other way.
        if not self._box then
            px.paintOpenFlat = function() return widget:_paintOpen(fp) end
        end
        self._proxies[fp] = px
    end
    return px
end

-- ── Opening ─────────────────────────────────────────────────────────────────
-- A lying book opens slid out of the pile toward the viewer, turned as it is
-- when selected (FlatStack.OPEN_SLIDE_DP), one frame as the spine tilt is
-- (e-ink cannot animate through the blocking open). It may cover the tops
-- of the books under it then (it is leaving); the shelf paints them again
-- when it comes back. Not the cover grid's flex: squeezed along a spine its page block
-- read as a white block at the book's end. SpineShelf.paintOpeningTilt hands
-- any slot that carries paintOpenFlat to it.

-- Stack.lyingRect(rec, x0, y0) -> Geom | nil: where a lying book lies on
-- screen, unturned. rec is its place in the widget (x, y) and size (w, h,
-- else L, t); x0, y0 the widget's corner.
function Stack.lyingRect(rec, x0, y0)
    if not (rec and rec.x and rec.y and x0 and y0) then return end
    local w, h = rec.w or rec.L, rec.h or rec.t
    if not (w and h and w > 0 and h > 0) then return end
    return Geom:new{ x = x0 + rec.x, y = y0 + rec.y, w = w, h = h }
end

-- _lyingRect(fp) -> Geom | nil: that book as last painted (laid out, before
-- the first paint), unturned; on a twisted stack moved by its slide (the
-- twist's dx), not boxed round its twisted outline, which overlaps the
-- books beside it. The book drawn turned (_turned) is drawn from where it
-- lies: its turn replaces its twist, slide and all, so no dx.
function Stack:_lyingRect(fp)
    local i = self:_indexOf(fp)
    if not (i and self.dimen.x) then return end
    local rec
    local got = self._built and self._built.books[i]
    if got and got.bb then
        rec = { x = got.x, y = got.y, w = got.bb:getWidth(), h = got.bb:getHeight() }
    else
        local p = self:_layout().books[i]
        rec = { x = p.x, y = p.y, L = p.L, t = p.t }
    end
    local tw = self:_twistOf(i)
    if tw and self:_turned() ~= i then rec.x = rec.x + tw.dx end
    return Stack.lyingRect(rec, self.dimen.x, self.dimen.y)
end

-- _openRect(i, pose) -> Geom: what turning (and sliding) book i to pose
-- changes on screen: the stack, out to its turned page block on the left and
-- the side wedges either side, from the halo above it down to its left end's
-- shadow.
function Stack:_openRect(i, pose)
    local x0, y0 = self.dimen.x, self.dimen.y
    local rec = self._built.books[i]
    local pad = Screen:scaleBySize(12)
    local left = math.max(self._left, math.ceil(-(rec.x + pose.dx + pose.xl)) + self._side)
    local right = math.max(self._right, math.ceil(rec.x + pose.dx + pose.xr - self.width) + self._side)
    local bottom = math.max(self.height, math.ceil(rec.y + rec.bb:getHeight() + pose.below + pose.dy))
    return Geom:new{ x = x0 - left, y = y0 - pad, w = self.width + left + right,
                     h = bottom + self._drop + pad }
end

-- _paintOpen(fp) -> x, y, w, h | nil: the book drawn out on the
-- framebuffer, and the region to refresh. The shelf repaints that region
-- (its own tree, clipped there, as a selection repaints) with the book slid
-- out (_turned): what it uncovers gets back whatever is behind it,
-- wall, halo, its neighbours, and the books above it stay over it. With no
-- live shelf (a test), only the book is painted.
function Stack:_paintOpen(fp)
    local i = self:_indexOf(fp)
    local bb = Screen.bb
    local built = self._built
    local rec = i and built and built.books[i]
    if not (rec and rec.bb and bb and self.dimen.x) then return end
    if not self:_poseOf(i) then return end
    self._opening = fp
    local _, pose = self:_turned()
    self._opening = nil
    local r = self:_openRect(i, pose)
    local sw = (bb.getWidth and bb:getWidth()) or (r.x + r.w)
    local sh = (bb.getHeight and bb:getHeight()) or (r.y + r.h)
    local rx, ry = math.max(0, r.x), math.max(0, r.y)
    local rw, rh = math.min(r.x + r.w, sw) - rx, math.min(r.y + r.h, sh) - ry
    if rw < 1 or rh < 1 then return end
    self._opening = fp
    self:_syncRecess()
    local ok = pcall(function()
        local BW = package.loaded["lib/bookshelf_widget"]
        local shelf = type(BW) == "table" and (BW._clip_target or BW.live)
        if shelf and shelf.dimen and not shelf._closed then
            local InputContainer_ = require("ui/widget/container/inputcontainer")
            InputContainer_.paintTo(shelf, require("lib/bookshelf_clip_bb").new(bb,
                { { x = rx, y = ry, w = rw, h = rh } }), shelf.dimen.x or 0, shelf.dimen.y or 0)
        else
            self:_paintBook(bb, self.dimen.x, self.dimen.y, i, pose, nil, _night(), built.see)
        end
    end)
    self._opening = nil
    self:_syncRecess()
    if not ok then return end
    return rx, ry, rw, rh
end

-- _openSlot(fp) -> the rendezvous a tap leaves for the opening effect
-- (SpineShelf.last_tapped_slot): the book, its lying spine's rectangle, and
-- the open to play.
function Stack:_openSlot(fp)
    local px = self:_proxy(fp)
    return { book = px.book, dimen = self:_lyingRect(fp) or self._reach,
             paintOpenFlat = px.paintOpenFlat }
end

-- registerSlots(reg): every book of the stack into the row's registry.
function Stack:registerSlots(reg)
    for _, be in ipairs(self:_stack().books) do
        local fp = be.book and be.book.filepath
        if fp then reg[fp] = self:_proxy(fp) end
    end
end

-- _bulk() -> { [i] = true }, key: the books held by a live bulk selection.
function Stack:_bulk()
    local out, key = {}, {}
    local sel = self.selection
    -- A box set's members are not picked one by one.
    if sel and not self._box then
        local ok, active = pcall(function() return sel:isActive() end)
        if ok and active then
            for i, be in ipairs(self:_stack().books) do
                local fp = be.book and be.book.filepath
                local ok2, hit = pcall(function() return fp and sel:contains(fp) end)
                if ok2 and hit then out[i] = true; key[#key + 1] = i end
            end
        end
    end
    return out, table.concat(key, ",")
end

-- _layout() -> { books = { { e, x, y, L, t, D } ... } }: where each book
-- goes, relative to the widget, unturned, and its cover width. A flat box's
-- books stand on its band.
function Stack:_layout()
    local st = self:_stack()
    local w = self.width
    local y = self.height - (self._band or 0)
    -- Read, never changed: kept for the stack and box it was made for
    -- (each book's twist asks it, and the one on it, before the build).
    local got = self._lay
    if got and got.st == st and got.w == w and got.y == y then return got end
    local depths = st.depths or {}
    local out = { books = {}, st = st, w = w, y = y }
    self._lay = out
    for i, be in ipairs(st.books) do
        local L, t = st.lengths[i], st.thick[i]
        y = y - t
        out.books[i] = { e = be, x = math.floor((w - L) / 2), y = y, L = L, t = t,
                         D = depths[i] or (i == #st.books and st.top_d) or L }
    end
    return out
end

-- The contrast boost, required on use (it reads the settings store).
local function _contrast()
    local ok, IC = pcall(require, "lib/bookshelf_image_contrast")
    return ok and IC or nil
end

-- _cached(key) -> the shelf's cover cache's copy (lib/bookshelf_scaled_cover_cache:
-- boosted, owned by the cache, never freed here) | nil. Only once the cache
-- is loaded: the cover tiles load it long before a stack paints.
local function _cached(key)
    local SCC = package.loaded["lib/bookshelf_scaled_cover_cache"]
    if not (key and type(SCC) == "table" and SCC.get) then return nil end
    local ok, bb = pcall(SCC.get, SCC, key)
    return ok and bb or nil
end

-- Books found coverless (KOReader's settled answer, or BIM handing back
-- none), so a rebuild does not ask BIM again; dropFaces clears a book's.
local _no_cover = {}

-- _coverBB(book, cw, ch) -> bb, owned | nil: the cover picture of a book at
-- its natural orientation (cw x ch asked of an image file), as the shelf's
-- covers get it: the cover cache's copy first, else a decode the caller
-- owns (and boosts on its scaled copy, as the cache boosts what it keeps).
local function _coverBB(book, cw, ch)
    if not book then return nil end
    local ext = book.cover_image_path
    if type(ext) == "string" and ext ~= "" then
        -- Cached under the file's identity (SpineWidget.externalCoverKey).
        local SW = package.loaded["lib/bookshelf_spine_widget"]
        local ck = type(SW) == "table" and SW.externalCoverKey and SW.externalCoverKey(ext)
        local bb = _cached(ck)
        if bb then return bb, false end
        local ok, IS = pcall(require, "lib/bookshelf_image_source")
        if ok and IS and IS.loadImage then
            -- Owned by ImageSource's cache: read, never freed or changed.
            bb = IS.loadImage(ext, cw, ch)
            if bb then return bb, false end
        end
    end
    local fp = book.filepath
    if not fp then return nil end
    local bb = _cached(fp)
    if bb then return bb, false end
    if _no_cover[fp] then return nil end
    -- A source's book that is no file (a server's record): KOReader has no
    -- cover for it, and asking would only query BIM about a made-up path.
    local Sources = package.loaded["lib/bookshelf_sources"]
    if type(Sources) == "table" and Sources.isRemotePath and Sources.isRemotePath(fp) then
        _no_cover[fp] = true
        return nil
    end
    local Repo = require("lib/bookshelf_book_repository")
    if Repo.coverKnownAbsent and Repo.coverKnownAbsent(fp) then
        _no_cover[fp] = true
        return nil
    end
    local ok, got = pcall(Repo.getCoverBB, fp)
    if ok and got then return got, true end
    _no_cover[fp] = true
    return nil
end

-- _mapFace(book, L, fh, D, turn, night) -> bb | nil: a book's cover mapped
-- onto its top face (L wide, fh tall), as FlatStack.coverPixel places each
-- point: the cover scaled (Scale.cover) to the face's size before the turn,
-- fh across and L down, then turned with the book (rotatedCopy(turn), the
-- turn its spine gets). One scale and one turn, not a walk of the pixels.
local function _mapFace(book, L, fh, D, turn, night)
    local cover, owned = _coverBB(book, math.max(1, D or fh), L)
    if not cover then return nil end
    local out
    local ok = pcall(function()
        if cover:getWidth() < 1 or cover:getHeight() < 1 then return end
        local scaled = require("lib/bookshelf_scale").cover(cover, fh, L)
        -- Boosted as the shelf's covers are: a copy of the cache's cover is
        -- boosted already (derive passes the mark on), a decode is not.
        local IC = _contrast()
        if IC then
            if IC.derive then IC.derive(cover, scaled) end
            if IC.boostImage then IC.boostImage(scaled) end
        end
        local ok_r, turned = pcall(scaled.rotatedCopy, scaled, turn)
        _free(scaled)
        if not (ok_r and turned) then return end
        out = turned
        -- Pictures show as themselves in night mode: pre-inverted against
        -- the frame's invert, as a cover tile's image is.
        if night then out:invertRect(0, 0, out:getWidth(), out:getHeight()) end
    end)
    if owned then _free(cover) end
    if not ok then _free(out) return nil end
    return out
end

local function _faceKey(book, L, fh, turn, night)
    local IC = _contrast()
    local boost = IC and IC.boost and IC.boost() or 0
    return table.concat({ tostring(book and book.filepath), L, fh, turn,
                          night and "n" or "d", tostring(book and book.cover_image_path),
                          "b" .. tostring(boost) }, "|")
end

-- ── The box's cover across its pile's front ───────────────────────────────
-- As a spine-out box carries its first cover across its spines
-- (lib/bookshelf_series_box_widget), a laid-flat box's pile shows its cover
-- across the front of its books: each book its own band of the picture,
-- quietened as that box quietens it, under the book's lettering. The same
-- strengths, so the two styles match.
-- Stronger than the spine-out box's (0.75, -0.5): lying books show the
-- picture in thin bands, and that box's toning left them one flat mid grey
-- on a PW5 (its greys are 16 bands wide).
local ART_MIX = 0.88
local ART_CONTRAST = -0.15  -- wallpaperLUT's c: -1 is one flat grey
local ART_DARKEN = 0        -- wallpaperLUT's b: toward black
-- Each book's relief over the art, as the thickness of a lying spine runs
-- down the screen: a light top edge, a shade toward its bottom, an inked
-- outline (relief(), after the turn).
local RELIEF_LIGHT = 0.30   -- lightenRect's strength at the top row
local RELIEF_SHADE = 0.42   -- darkenRect's at the bottom row

-- _frontArt(src, W, H, turn, night) -> bb | nil: src's cover filling a pile
-- front W wide and H tall, turned with the books (as the top face is: its
-- height runs along their length), the upper middle of the picture where it
-- must be cropped, quietened. Kept in the faces cache, so it is scaled once
-- per pile size, not per paint or per build. nil when src has no cover on
-- the device.
local function _frontArt(src, W, H, turn, night)
    if not (src and W and H and W >= 1 and H >= 1) then return nil end
    local key = _faceKey(src, W, H, turn, night) .. "|art"
    local hit = _faces[key]
    if hit then return hit end
    local quarter = (turn % 180) ~= 0
    local pw, ph = quarter and H or W, quarter and W or H
    local cover, owned = _coverBB(src, pw, ph)
    if not cover then return nil end
    local out
    local ok = pcall(function()
        local cw, ch = cover:getWidth(), cover:getHeight()
        if cw < 1 or ch < 1 then return end
        local k = math.max(pw / cw, ph / ch)
        local sw = math.max(pw, math.ceil(cw * k))
        local sh = math.max(ph, math.ceil(ch * k))
        local scaled = require("lib/bookshelf_scale").cover(cover, sw, sh)
        local IC = _contrast()
        if IC then
            if IC.derive then IC.derive(cover, scaled) end
            if IC.boostImage then IC.boostImage(scaled) end
        end
        local crop = Blitbuffer.new(pw, ph, scaled:getType())
        crop:blitFrom(scaled, 0, 0, math.floor((sw - pw) / 2),
                      math.floor((sh - ph) * 0.25), pw, ph)
        _free(scaled)
        pcall(function()
            local _lo, med = IC.levels(crop)
            if med then IC.applyLUT(crop, IC.wallpaperLUT(med, ART_DARKEN, ART_CONTRAST)) end
        end)
        local ok_r, turned = pcall(crop.rotatedCopy, crop, turn)
        _free(crop)
        if not (ok_r and turned) then return end
        out = turned
        -- Shown as itself in night mode, as the top face is.
        if night then out:invertRect(0, 0, out:getWidth(), out:getHeight()) end
    end)
    if owned then _free(cover) end
    if not ok then _free(out) return nil end
    if out then _facePut(key, out) end
    return out
end

-- _artFace(stand, night, opts, art, ax, ay, turn) -> face, look | nil: a
-- book's spine face (as renderSpineFace gives it, upright) with its band of
-- the pile's art (art's L x t region at ax, ay, as the turned spine lies)
-- between its body and its lettering, as a spine-out box paints its spines,
-- and the look it took from that band (its body and its title's band match
-- the picture). The caller owns the face.
local function _artFace(stand, night, opts, art, ax, ay, turn)
    local SpineShelf = _shelf()
    local qt = (turn % 180) ~= 0
    local L = qt and stand.h or stand.w
    local face_out, look
    local strip, up, c
    local ok, err = pcall(function()
        local edge0 = SpineShelf.carvedTopEdge(stand.h, stand.look and stand.look.aspect, stand.no_top_edge)
        local fh = stand.h - edge0
        local bw, bh = qt and fh or stand.w, qt and stand.w or fh
        -- RGB32, as the face it is added onto (addblitFrom takes no mix).
        strip = Blitbuffer.new(bw, bh, Blitbuffer.TYPE_BBRGB32)
        strip:blitFrom(art, 0, 0, ax, ay, math.min(bw, art:getWidth() - ax), math.min(bh, art:getHeight() - ay))
        local ok_l, l = pcall(SpineShelf.lookFromRegion, strip, 0, 0, bw, bh, night)
        up = strip:rotatedCopy((360 - turn) % 360)
        local e = {}
        for k, v in pairs(stand) do e[k] = v end
        if ok_l and type(l) == "table" then
            l = (function() local m = {} for k, v in pairs(l) do m[k] = v end return m end)()
            l.aspect = stand.look and stand.look.aspect
            l.flat_ramp = true
            e.look = l
        end
        look = e.look
        local slot = SpineShelf._SpineBookSlot:new{ book = e.book, entry = e, width = e.w, height = e.h,
            show_author = opts.show_author, is_bulk_selected = opts.is_bulk_selected }
        local edge = SpineShelf.carvedTopEdge(e.h, e.look and e.look.aspect, e.no_top_edge)
        c = Blitbuffer.new(e.w, e.h, Blitbuffer.TYPE_BBRGB32)
        if not SpineShelf.seeThrough() then
            c:paintRectRGB32(0, 0, e.w, e.h, Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF))
        end
        e.body, e.marks = nil, false
        slot:_renderInto(c, night)
        c:addblitFrom(up, 0, edge, 0, 0, math.min(e.w, up:getWidth()),
                      math.min(e.h - edge, up:getHeight()), ART_MIX)
        e.body, e.marks = false, nil
        slot:_renderInto(c, night)
        face_out = Blitbuffer.new(e.w, e.h - edge, c:getType())
        face_out:blitFrom(c, 0, 0, 0, edge, e.w, e.h - edge)
    end)
    _free(strip); _free(up); _free(c)
    if not ok then
        logger.dbg("[bookshelf] flat box: no art face", tostring(err))
        _free(face_out)
        return nil
    end
    return face_out, look
end

-- relief(bb, night): a lying book's shape (bb as it lies, its thickness down
-- the screen), over the art a box's pile wears or its own spine: its top
-- rows lit and its lower ones
-- shaded, as a rounded spine catches the light, and a 1 px outline at full
-- ink, as a plain spine's edge, so books stay apart where the picture runs
-- on from one to the next. In night mode the stored picture is inverted, so
-- lightening and darkening swap and the ink is white.
-- binding: a hardback's spine is rounded, as above; a paperback's is flat
-- (lib/bookshelf_book_binding's skin), so it keeps only the outline and one
-- faint line inside each long edge, at the skin's share of the shading, as
-- a standing paperback's spine is shaded at that share of a hardback's.
local function relief(bb, night, binding)
    local W, T = bb:getWidth(), bb:getHeight()
    if W < 3 or T < 3 then return end
    local lit, shade = bb.lightenRect, bb.darkenRect
    if night then lit, shade = shade, lit end
    local skin = require("lib/bookshelf_book_binding").skin(binding)
    local top_n = skin and 1 or math.max(1, math.floor(T * 0.22))
    local bot_n = skin and 1 or math.max(1, math.floor(T * 0.40))
    local k_light = RELIEF_LIGHT * (skin and skin.shade or 1)
    local k_shade = RELIEF_SHADE * (skin and skin.shade or 1)
    if lit then
        for k = 1, top_n do
            lit(bb, 0, k, W, 1, k_light * (1 - (k - 1) / top_n))
        end
    end
    if shade then
        for k = 1, bot_n do
            shade(bb, 0, T - 1 - k, W, 1, k_shade * (1 - (k - 1) / bot_n) ^ 1.5)
        end
    end
    local v = night and 0xFF or 0
    local ink = Blitbuffer.ColorRGB32(v, v, v, 0xFF)
    bb:paintRectRGB32(0, 0, W, 1, ink)
    bb:paintRectRGB32(0, T - 1, W, 1, ink)
    bb:paintRectRGB32(0, 0, 1, T, ink)
    bb:paintRectRGB32(W - 1, 0, 1, T, ink)
end

-- _boxCover(box) -> the book record whose cover a flat box's top face shows:
-- what its slipcase front shows (Series boxes: Cover), the series' own image
-- when it has one, else its first book's (the top one), from the picture
-- the shelf shows for it when it has one (a source's book is no file for
-- KOReader to find a cover in), else the box's own cover (a source's series
-- comes with one: a server's title cover, once it is on the device), else
-- the first book's own cover.
local function _boxCover(box)
    local first = box and box.first_book or (box and box.books and box.books[1]) or {}
    local out = { filepath = first.filepath, title = first.title }
    local function usable(p) return type(p) == "string" and p ~= "" end
    local sname = box and box.series_name
    if type(sname) == "string" and sname ~= "" then
        local ok, path = pcall(function()
            return require("lib/bookshelf_image_source").resolveStackImage("series", sname)
        end)
        if ok and usable(path) then out.cover_image_path = path return out end
    end
    if usable(first.cover_image_path) then
        out.cover_image_path = first.cover_image_path
    elseif box and usable(box.cover_image_path) then
        out.cover_image_path = box.cover_image_path
    end
    return out
end

-- _boxFace() -> a flat box's _boxCover, looked up once per widget: a build
-- runs again on every night or selection change.
function Stack:_boxFace()
    if not self._box_face then self._box_face = _boxCover(self._box) end
    return self._box_face
end

-- dropFaces(fp): forget every mapped face of one book (its cover changed).
function Stack.dropFaces(fp)
    if not fp then return end
    _no_cover[fp] = nil
    local prefix = fp .. "|"
    for i = #_face_order, 1, -1 do
        local key = _face_order[i]
        if key:sub(1, #prefix) == prefix then
            table.remove(_face_order, i)
            _faceDrop(key)
        end
    end
    -- A twist's parts are keyed from its face's key, so they go with it.
    for i = #_twparts_order, 1, -1 do
        local key = _twparts_order[i]
        if key:sub(1, #prefix) == prefix then
            table.remove(_twparts_order, i)
            _twistDrop(key)
        end
    end
end

-- _build(night, see, bulk, bulk_key) -> the turned spines (each with the
-- bulk mark when the selection holds it), kept. The faces are found at
-- paint time, since a turned book shows more of its own.
function Stack:_build(night, see, bulk, bulk_key)
    self:_dropBuilt()
    local SpineShelf = _shelf()
    local turn = FlatStack.turn(SpineShelf.titleRotation())
    local lay = self:_layout()
    local built = { night = night, see = see, bulk = bulk_key, books = {}, turn = turn }
    -- A box's cover across its pile's front (_frontArt), once it is on the
    -- device; until then its books keep their own looks.
    local art, ax0, ay0
    if self._box and #lay.books > 0 then
        local W, H = 0, 0
        ax0, ay0 = math.huge, lay.books[#lay.books].y
        for _, p in ipairs(lay.books) do
            if p.L > W then W = p.L end
            if p.x < ax0 then ax0 = p.x end
            H = H + p.t
        end
        art = _frontArt(self:_boxFace(), W, H, turn, night)
    end
    built.art = art and true or nil
    for i, p in ipairs(lay.books) do
        local be = p.e
        local aspect = (be.look and be.look.aspect) or SpineLayout.DEFAULT_ASPECT
        -- Stood up tall enough that its front face is the length it lies at.
        local stand = {}
        for k, v in pairs(be) do stand[k] = v end
        stand.w, stand.h = p.t, _standHeight(p.L, aspect, be.no_top_edge)
        -- Rendered without a standing spine's rounding: lying, it takes its
        -- own relief (relief(), after the turn), lit from the top.
        if be.look then
            local flat = {}
            for k, v in pairs(be.look) do flat[k] = v end
            flat.flat_ramp = true
            stand.look = flat
        end
        local rec = { x = p.x, y = p.y, L = p.L, t = p.t, D = p.D, book = be.book,
                      look = be.look, binding = be.binding }
        local ok, err = pcall(function()
            local face, owned
            if art then
                local look
                face, look = _artFace(stand, night,
                    { show_author = self.show_author, is_bulk_selected = bulk[i] or nil },
                    art, p.x - ax0, p.y - ay0, turn)
                if face then owned = true; rec.look = look or rec.look; rec.art = true end
            end
            if not face then
                face, owned = SpineShelf.renderSpineFace(stand, night,
                    { show_author = self.show_author, is_bulk_selected = bulk[i] or nil })
            end
            if not face then error("renderSpineFace gave nothing") end
            rec.bb = face:rotatedCopy(turn)
            if owned then _free(face) end
            -- Every lying book its binding's relief, a loose stack's too.
            relief(rec.bb, night, be.binding)
            -- Its page block, turned as the spine is: the end it shows when
            -- it turns out (_turnedParts). Read before anything renders
            -- again (a view into the render cache).
            local top_ok, top, top_owned = pcall(SpineShelf.renderSpineTop, stand, night,
                { show_author = self.show_author })
            if top_ok and top then
                rec.end_bb = top:rotatedCopy(turn)
                if top_owned then _free(top) end
            end
        end)
        if not ok then
            logger.dbg("[bookshelf] flat stack: no spine for",
                       tostring(be.book and be.book.filepath), tostring(err))
        end
        if rec.bb then
            -- Centred on its own span if the rounding left it a pixel off.
            local bw = rec.bb:getWidth()
            rec.x = p.x + math.floor((p.L - bw) / 2)
        end
        rec.faded = SpineShelf.spineFaded(be.book) and true or false
        built.books[i] = rec
    end
    -- A flat box's top face is the box's cover: the series' own image, or
    -- its first book's (the top one).
    local top = built.books[#built.books]
    if self._box and top then top.face_book = self:_boxFace() end
    self._built = built
    -- The poses and the turned columns follow the spines as drawn now. A
    -- twist is kept where its book and the one on it lie as before
    -- (_twistOf checks), so init's is not worked out again.
    self._poses = nil
    self:_syncRecess()
    return built
end

-- _drawn() -> { [i] = px }: each book's spine as painted (nil before the
-- first paint: FlatStack then takes the lengths).
function Stack:_drawn()
    local b = self._built
    if not b then return nil end
    local out = {}
    for i, rec in ipairs(b.books) do
        if rec.bb then out[i] = rec.bb:getWidth() end
    end
    return out
end

-- _faceOf(rec, fw, fh, turn, night) -> mapped bb | nil, fill | nil: a book's
-- top face, fw wide (its painted spine), from the module cache (mapped now
-- if it is not there), or its spine colour when it has no cover.
function Stack:_faceOf(rec, fw, fh, turn, night)
    if not rec.no_cover then
        local src = rec.face_book or rec.book
        local key = _faceKey(src, fw, fh, turn, night)
        local mapped = _faces[key]
        if not mapped then
            mapped = _mapFace(src, fw, fh, rec.D, turn, night)
            if mapped then _facePut(key, mapped) else rec.no_cover = true end
        end
        if mapped then return mapped end
    end
    if not rec.fill then rec.fill = self:_toneOf(rec, night) end
    return nil, rec.fill
end

-- _toneOf(rec, night) -> ColorRGB32: a book's tone, its spine's own color (a
-- box member's may be its series' look), inverted at night: its face where it
-- has no cover, and a twisted face no faces() span decodes. Never decodes.
function Stack:_toneOf(rec, night)
    local look = rec.look or _shelf().shownLook(rec.book) or {}
    local r, g, b = look.r or 128, look.g or 128, look.b or 128
    if night then r, g, b = 255 - r, 255 - g, 255 - b end
    return Blitbuffer.ColorRGB32(r, g, b, 0xFF)
end

function Stack:_dropBuilt()
    local b = self._built
    if not b then return end
    for _, rec in ipairs(b.books or {}) do
        for _, degs in pairs(rec.poses or {}) do
            for _, slot in pairs(degs) do
                for _, parts in pairs(slot) do
                    if parts.shared then
                        -- A twist's: the cache owns its cover and end face;
                        -- only a scaled spine is this build's.
                        local fb = parts.front and parts.front.buf
                        if fb and fb ~= rec.bb then _free(fb) end
                    else
                        for _, part in pairs(parts) do
                            -- The page block's columns come straight from
                            -- end_bb, and a twist's spine runs from the spine.
                            if part.buf and part.buf ~= rec.end_bb and part.buf ~= rec.bb then _free(part.buf) end
                        end
                    end
                end
            end
        end
        rec.poses = nil
        _free(rec.bb); rec.bb = nil
        _free(rec.end_bb); rec.end_bb = nil
    end
    self._built = nil
    self._posed = nil
end

-- _ready() -> built, night, see: the turned spines for the night state,
-- ground and bulk marks of this paint, built again if they were made for
-- others.
function Stack:_ready()
    local night = _night()
    local see = _shelf().seeThrough() and true or false
    local bulk, bulk_key = self:_bulk()
    local built = self._built
    if not (built and built.night == night and built.see == see and built.bulk == bulk_key) then
        built = self:_build(night, see, bulk, bulk_key)
    end
    return built, night, see
end

function Stack:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self._reach.x, self._reach.y = x - (self._left or 0), y
    if self._box then self:_paintBand(bb, x, y, _night()) end
    local built, night, see = self:_ready()
    -- The faces follow the spines as built: worked out once a build.
    local faces = built.faces
    if not faces then
        faces = {}
        for _, f in ipairs(FlatStack.faces(self:_stack(), self.width, self:_drawn())) do
            faces[f.i] = f
        end
        built.faces = faces
    end
    self:_paintHalo(bb, x, y, night)
    self:_paintPockets(bb, x, y, night)
    -- The selected (or opening) book turned toward the viewer, and on a
    -- twisted stack every other book at its twist.
    local poses = self:_posesNow()
    for i = 1, #built.books do
        self:_paintBook(bb, x, y, i, poses[i], faces[i], night, see)
    end
end

-- _paintPockets(bb, x, y, night): the wall beside a book that a longer one
-- overhangs (FlatStack.pockets), shaded as the shelf's shadow falls beside
-- the pile: the row's recess cut its own shading out of the whole skyline,
-- so without this the strip shows the bare wall, bright against the shadow
-- around it. The side mask's edge column across the strip
-- (ShadowAssets.edgeFill), the wedge standing on the overhang's own corner
-- (its column's height, as the row paints it now), over just the shorter
-- book's rows: as dark as the wedge the row
-- paints outside that end where it leaves it, so the two join. The wedge
-- itself, from the shorter book's top or the overhang's, tapers to a
-- sliver there and left the rest of the strip white.
-- Before any book paints, so what covers the strip still does. A turned
-- book casts nothing: none beside it, and none under it (no column of the
-- books still lying ends there). A twisted stack's pockets are its posed
-- ones (_posedRecess), each flush to the shorter book's spine as drawn; at
-- a slanted end the wedge outside stands on its corner (left_h / right_h).
function Stack:_paintPockets(bb, x, y, night)
    local P = self.plank
    local built = self._built
    if not (P and built and _shelf().shadowsEnabled()) then return end
    if type(bb.canUseCbb) == "function" and not bb:canUseCbb() then return end
    if not bb.alphablitFrom then return end
    local ok_s, ShadowAssets = pcall(require, "lib/bookshelf_shadow_assets")
    if not (ok_s and ShadowAssets and ShadowAssets.get) then return end
    pcall(function()
        local colour = type(bb.getType) == "function" and bb:getType() == Blitbuffer.TYPE_BBRGB32
        local a = ShadowAssets.get(night, colour)
        if not a then return end
        local floor = y + self.height
        local stack, drawn = self:_stack(), self:_drawn()
        local ti = self:_turned()
        local cols, x0 = self:_columns(), self._recess_x0 or 0
        local posed = self:_twisted() and self:_posedRecess(ti, cols and x0 or 0)
        local pockets
        if posed then
            if not cols then cols, x0 = posed.cols, 0 end
            pockets = posed.pockets
        else
            if not cols then cols, x0 = FlatStack.shadowColumns(stack, 0, nil, ti), 0 end
            pockets = FlatStack.pockets(stack, self.width, drawn)
        end
        for _, p in ipairs(pockets) do
            local rec = p.i ~= ti and built.books[p.i]
            if rec then
                local left = p.left == true
                local edge = left and p.x or (p.x + p.w)
                local h, raise
                for _, c in ipairs(cols) do
                    local cx = c.x - x0
                    if left and cx == edge then
                        h, raise = c.left_h or c.h, c.foot or 0
                    elseif not left and cx + c.w == edge then
                        h, raise = c.right_h or c.h, c.foot or 0
                    end
                end
                if h and ShadowAssets.edgeFill then
                    local top = y + self.height - math.min(h, self.height)
                    ShadowAssets.edgeFill(bb, a, x + p.x, x + p.x + p.w, top, floor - raise,
                                          y + rec.y, y + rec.y + rec.t, (P.surf or 0) - (P.inset or 0))
                end
            end
        end
    end)
end

-- _paintBook(bb, x, y, i, pose, f, night, see): one book of the stack at the
-- widget's corner x, y, f its face as FlatStack.faces gives it (nil: none
-- shows). pose (FlatStack.turnPose, or a twist): posed, drawn by
-- _paintTurned instead, which f tells whether its cover is decoded.
function Stack:_paintBook(bb, x, y, i, pose, f, night, see)
    local built = self._built
    local rec = built and built.books[i]
    if not rec then return end
    if pose and rec.bb then return self:_paintTurned(bb, x, y, i, pose, night, see, f) end
    local SeeThrough = require("lib/bookshelf_see_through")
    local strength = require("lib/bookshelf_cover_progress").FADE_STRENGTH
    local faded = rec.faded
    if rec.bb then
        local w, h = rec.bb:getWidth(), rec.bb:getHeight()
        local keep = faded and SeeThrough.take(bb, x + rec.x, y + rec.y, w, h)
        if see and bb.alphablitFrom then
            bb:alphablitFrom(rec.bb, x + rec.x, y + rec.y, 0, 0, w, h)
        else
            bb:blitFrom(rec.bb, x + rec.x, y + rec.y, 0, 0, w, h)
        end
        if keep then SeeThrough.put(keep, bb, strength) end
    end
    if f then
        local fy = rec.y - f.h
        local mapped, fill = self:_faceOf(rec, f.L, f.h, built.turn, night)
        for _, sp in ipairs(f.spans) do
            if sp.w > 0 then
                local fx = x + sp.x
                local keep = faded and SeeThrough.take(bb, fx, y + fy, sp.w, f.h)
                if mapped then
                    bb:blitFrom(mapped, fx, y + fy, sp.x - f.x, 0, sp.w, f.h)
                elseif fill then
                    bb:paintRectRGB32(fx, y + fy, sp.w, f.h, fill)
                end
                _edge(bb, fx, y + fy, sp.w, f.h, night, fill)
                if keep then SeeThrough.put(keep, bb, strength) end
            end
        end
    end
end

-- _scaledCopy(src, w, h) -> bb: src at w x h, MuPDF's smooth scale where
-- there is one (KOReader's own), else a column at a time (nearest).
local function _scaledCopy(src, w, h)
    local ok, out = pcall(function()
        return require("ffi/mupdf").scaleBlitBuffer(src, w, h)
    end)
    if ok and out then return out end
    out = Blitbuffer.new(w, h, src:getType())
    local sw = src:getWidth()
    for cx = 0, w - 1 do
        out:blitFrom(src, cx, 0, math.min(sw - 1, math.floor(cx * sw / w)), 0, 1, h)
    end
    return out
end

-- LAP rows more of a top face's front row under the spine (which paints over
-- them): rounding left a dashed gap of wall along the edge.
local LAP = 2

-- _faceShear(pose, Wf, fh) -> sh: how a top face Wf wide and fh rows deep
-- lies turned to pose, turnPose's map split into two shears: face row r
-- goes to the rows jr of J where r = floor(jr cos), moved right by
-- floor(r sh.shift - sh.m + 0.5) (its depth times sin, left for a negative
-- turn); then J's columns move down, in runs (sh.runs, { sx, sy, w, h, dx,
-- dy } from J to the pose's frame). J is sh.Jw x (sh.Jh + LAP). Each J
-- column's rows shown (sh.j0, sh.j1) and its drop (sh.A) are kept, indexed
-- Xi + 1, for the edges. A column shows only rows J holds there, so a run
-- never shows a pixel J leaves empty: a turn's, the rows whose unrounded
-- shift reaches it (as it always has); a twist's, every row J holds (its
-- rounded shift), pose.coverAt's pixel centres. Unturned (s = 0) it is one
-- run of the whole face. No closures: the column loop runs for every
-- posed book of a page and stays compiled.
local function _faceShear(pose, Wf, fh)
    local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max
    local c, s, v, p = pose.c, pose.s, pose.v, pose.p or pose.L
    local twist = pose.twist == true
    local shift = s / v
    local m = min(0, fh * shift)
    local Jh = max(1, floor(fh / c + 0.5))
    local Jw = Wf + ceil(math.abs(fh * shift)) + 1
    local Xl_true = pose.X0 - max(0, (fh / v) * s)
    local Xl = floor(Xl_true + 0.5)
    -- A twist's rows sit where they truly are against the pixel grid (its
    -- end face columns read true centres): d, how far Xl rounded right.
    local d = twist and (Xl - Xl_true) or 0
    local runs, J0, J1, As = {}, {}, {}, {}
    local n, last = 0, nil
    for Xi = 0, Jw - 1 do
        -- The face rows whose shifted row reaches column Xi.
        local rlo, rhi
        if s == 0 then
            rlo, rhi = 0, (Xi < Wf) and (fh - 1) or -1
        elseif twist then
            -- A twist shows every row J holds here (its rounded shift
            -- reaches Xi): the pixel centres pose.coverAt puts on the
            -- cover, so no bare pixel opens between it and the end face.
            local a, b = (Xi + 0.5 + m + d) / shift, (Xi - Wf + 0.5 + m + d) / shift
            if shift > 0 then
                rlo, rhi = max(0, ceil(b)), min(fh - 1, ceil(a) - 1)
            else
                rlo, rhi = max(0, floor(a) + 1), min(fh - 1, floor(b))
            end
        else
            local a, b = (Xi + m) / shift, (Xi + m - Wf + 1) / shift
            rlo = max(0, ceil(min(a, b)))
            rhi = min(fh - 1, floor(max(a, b)))
        end
        if rhi >= rlo then
            local j0 = max(0, ceil(rlo / c))
            local j1 = min(Jh - 1, floor((rhi + 1) / c) - 1)
            if rhi == fh - 1 then j1 = Jh - 1 + LAP end
            if j1 >= j0 then
                local A = floor(p * s * v - fh * c - (Xi + m) * s * v / c + 0.5)
                J0[Xi + 1], J1[Xi + 1], As[Xi + 1] = j0, j1, A
                if last and last.sy == j0 and last.h == j1 - j0 + 1 and last.dy == A + j0
                        and last.sx + last.w == Xi then
                    last.w = last.w + 1
                else
                    last = { sx = Xi, sy = j0, w = 1, h = j1 - j0 + 1, dx = Xl + Xi, dy = A + j0 }
                    n = n + 1
                    runs[n] = last
                end
            end
        end
    end
    return { Jw = Jw, Jh = Jh, Xl = Xl, shift = shift, m = m, d = d, runs = runs, j0 = J0, j1 = J1, A = As }
end

-- _edgeAdd(out, sh, posed, Xi, ja, jb): J column Xi's rows ja..jb onto a
-- face's edge list, joined to the last rect where they continue it.
local function _edgeAdd(out, sh, posed, Xi, ja, jb)
    local h = jb - ja + 1
    local last = out[#out]
    if posed then
        local x, y = sh.Xl + Xi, sh.A[Xi + 1] + ja
        if last and last.dx + last.w == x and last.dy == y and last.h == h then
            last.w = last.w + 1
        else
            out[#out + 1] = { sx = 0, sy = 0, w = 1, h = h, dx = x, dy = y }
        end
    elseif last and last[1] + last[3] == Xi and last[2] == ja and last[4] == h then
        last[3] = last[3] + 1
    else
        out[#out + 1] = { Xi, ja, 1, h }
    end
end

-- _faceEdges(sh, posed, px) -> rects: a sheared face's darker edge, px
-- (_edgePx()) thick as the square face's edge is, round what shows: its
-- back rows (face rows 0 to px - 1) and both slanted ends (the px pixels
-- at each end of what each J column shows), not its front (under the
-- spine). In J ({ x, y, w, h }) for a cover baked into J; posed: as runs
-- in the pose's frame ({ sx, sy, w, h, dx, dy }) for a tone face.
local function _faceEdges(sh, posed, px)
    px = math.max(1, px or 1)
    local J0, J1, Jw = sh.j0, sh.j1, sh.Jw
    local huge = math.huge
    local out = {}
    for k = 1, Jw do
        local a, b = J0[k], J1[k]
        if a then
            -- A row is an end where a column within px beside does not show
            -- it (or there is none): above the lowest first row of those,
            -- or below the highest last row.
            local hi, lo = -huge, huge
            for n = k - px, k + px do
                if n ~= k then
                    local na, nb = J0[n], J1[n]
                    if not na then hi, lo = huge, -huge; break end
                    if na > hi then hi = na end
                    if nb < lo then lo = nb end
                end
            end
            local T = math.min(b, hi - 1)
            local B = math.max(a, lo + 1)
            -- The back rows, wherever this column shows them.
            if a < px then T = math.max(T, math.min(b, px - 1)) end
            if T >= B - 1 then
                _edgeAdd(out, sh, posed, k - 1, a, b)
            else
                if T >= a then _edgeAdd(out, sh, posed, k - 1, a, T) end
                if B <= b then _edgeAdd(out, sh, posed, k - 1, B, b) end
            end
        end
    end
    return out
end

-- _clipRuns(runs, clip) -> runs: a twist's runs (pose frame) with the rows
-- above clip.y left out over the columns clip.x0 <= X < clip.x1 (a run that
-- crosses x0 or x1 split there): the book on it covers them, and square
-- paint shows none of them there. Made once with the parts, so paint does
-- no more and agrees with pose.contains.
local function _clipRuns(runs, clip)
    if not clip then return runs end
    local out = {}
    for _, r in ipairs(runs) do
        local x0, x1 = r.dx, r.dx + r.w
        if r.dy >= clip.y or x1 <= clip.x0 or x0 >= clip.x1 then
            out[#out + 1] = r
        else
            local a, b = math.max(x0, clip.x0), math.min(x1, clip.x1)
            local cut = clip.y - r.dy
            for _, piece in ipairs({ { x0, a, 0 }, { a, b, cut }, { b, x1, 0 } }) do
                local pa, pb, d = piece[1], piece[2], piece[3]
                if pb > pa and d < r.h then
                    out[#out + 1] = { sx = r.sx + (pa - x0), sy = r.sy + d, w = pb - pa, h = r.h - d,
                                      dx = pa, dy = r.dy + d }
                end
            end
        end
    end
    return out
end

-- ── A twist's end face ──────────────────────────────────────────────────────
-- At a twist's small angle the end face climbs many rows a column (c v /
-- |s|: 6 at 2 deg, 15 at 0.8), so the page block's 1-2 px stripes, a
-- column of it per screen column, land out of step from one column to the
-- next and read as a checker, and its boards (the dark lips across its top
-- and bottom) as dashes. A twist's end face is its own small buffer, made
-- once with its parts: each screen column the page block's column there,
-- its paper the mean of that column's paper, its boards kept and run on
-- half the step to meet the next column's, so each lip is one line, as a
-- steep edge is drawn a column at a time. The same end face, where it is,
-- only not aliased. A turn's (about 1 row a column) keeps the page block's
-- stripes as ever.

-- _rgba(bb, x, y) -> r, g, b, alpha: a pixel as 8-bit channels.
local function _rgba(bb, x, y)
    local c = bb:getPixel(x, y)
    if c and c.getColorRGB32 then c = c:getColorRGB32() end
    if type(c) ~= "table" and type(c) ~= "cdata" then return 0, 0, 0, 0 end
    return c.r or 0, c.g or 0, c.b or 0, c.alpha or c.a or 0xFF
end

-- _boardRun(bb, k, h, from, step) -> n: how many rows of column k, from row
-- from going step, are the colour of the first: that end's board. At most a
-- third of the column.
local function _boardRun(bb, k, h, from, step)
    local r0, g0, b0, a0 = _rgba(bb, k, from)
    local n, limit = 1, math.floor(h / 3)
    while n < limit do
        local r, g, b, a = _rgba(bb, k, from + n * step)
        if r ~= r0 or g ~= g0 or b ~= b0 or a ~= a0 then break end
        n = n + 1
    end
    return n, Blitbuffer.ColorRGB32(r0, g0, b0, a0)
end

-- _neighbours(dys, k) -> up, down: the steps from column k (1-based) to
-- the neighbour drawn higher (up, >= 0) and the one drawn lower (down).
local function _neighbours(dys, k)
    local dy = dys[k]
    local hi, lo = dy, dy
    local a, b = dys[k - 1], dys[k + 1]
    if a and a < hi then hi = a end
    if b and b < hi then hi = b end
    if a and a > lo then lo = a end
    if b and b > lo then lo = b end
    return dy - hi, lo - dy
end

-- _twistEnds(src, runs, h) -> part: a twist's end face (see above) from the
-- page block src and the runs a turn would lay from it (one column each,
-- h rows): its own buffer, a column per run, and the runs from it. Each
-- board runs half the step toward each neighbour's (a steep line drawn a
-- column at a time): the top one down over its column's paper toward the
-- lower neighbour and up past its top toward the higher one, the bottom
-- one the other way, so the halves meet and each lip is one line.
local function _twistEnds(src, runs, h)
    local n = #runs
    local dys = {}
    for k = 1, n do dys[k] = runs[k].dy end
    local smooth = h >= 3 and src.getPixel and true or false
    local up_max, down_max = 0, 0
    local ups, downs = {}, {}
    for k = 1, n do
        local su, sd = _neighbours(dys, k)
        ups[k], downs[k] = smooth and math.floor(su / 2) or 0, smooth and math.ceil(sd / 2) or 0
        if ups[k] > up_max then up_max = ups[k] end
        if downs[k] > down_max then down_max = downs[k] end
    end
    local buf = Blitbuffer.new(n, up_max + h + down_max, src:getType())
    local out = {}
    for k = 1, n do
        buf:blitFrom(src, k - 1, up_max, runs[k].sx, 0, 1, h)
        out[k] = { sx = k - 1, sy = up_max - ups[k], w = 1, h = ups[k] + h + downs[k],
                   dx = runs[k].dx, dy = dys[k] - ups[k] }
    end
    if not (smooth and buf.getPixel and buf.paintRectRGB32) then return { buf = buf, runs = out } end
    -- Each page block column's boards and paper mean, read once (a book's
    -- end face shows a few of them), then filled a run at a time.
    local looks = {}
    for k = 1, n do
        local x, y0, ce = k - 1, up_max, runs[k].sx
        local lk = looks[ce]
        if lk == nil then
            local bt, top_c = _boardRun(buf, x, h, y0, 1)
            local bb_, bot_c = _boardRun(buf, x, h, y0 + h - 1, -1)
            lk = false
            if bt + bb_ < h then
                local sr, sg, sb, sa, m = 0, 0, 0, 0, 0
                for r = y0 + bt, y0 + h - 1 - bb_ do
                    local cr, cg, cb, ca = _rgba(buf, x, r)
                    sr, sg, sb, sa, m = sr + cr, sg + cg, sb + cb, sa + ca, m + 1
                end
                lk = { bt = bt, bb = bb_, top = top_c, bot = bot_c,
                       mean = Blitbuffer.ColorRGB32(math.floor(sr / m + 0.5), math.floor(sg / m + 0.5),
                                                    math.floor(sb / m + 0.5), math.floor(sa / m + 0.5)) }
            end
            looks[ce] = lk
        end
        if lk then
            local bt, bb_ = lk.bt, lk.bb
            local p0, p1 = y0 + bt, y0 + h - 1 - bb_   -- the paper's rows
            -- The paper: one tone, the mean of the column's.
            buf:paintRectRGB32(x, p0, 1, p1 - p0 + 1, lk.mean)
            -- The boards, half a step on toward each neighbour: the top one
            -- up past the column's top and down over its paper, the bottom
            -- one the other way.
            local su, sd = _neighbours(dys, k)
            if ups[k] > 0 then buf:paintRectRGB32(x, y0 - ups[k], 1, ups[k], lk.top) end
            local te = math.min(p1, y0 + math.ceil(sd / 2) - 1)
            if te >= p0 then buf:paintRectRGB32(x, p0, 1, te - p0 + 1, lk.top) end
            local bs = math.max(p0, y0 + h - math.floor(su / 2))
            if bs <= p1 then buf:paintRectRGB32(x, bs, 1, p1 - bs + 1, lk.bot) end
            if downs[k] > 0 then buf:paintRectRGB32(x, y0 + h, 1, downs[k], lk.bot) end
        end
    end
    return { buf = buf, runs = out }
end

-- _posesSlot(rec, twist, deg) -> slot: where rec's parts for a turn or a
-- twist (twist) to deg keep, by source ("c" its cover, "f" its tone):
-- rec.poses[kind][deg].
local function _posesSlot(rec, twist, deg)
    local kinds = rec.poses
    if not kinds then kinds = {}; rec.poses = kinds end
    local kind = twist and "w" or "t"
    local degs = kinds[kind]
    if not degs then degs = {}; kinds[kind] = degs end
    local slot = degs[deg]
    if not slot then slot = {}; degs[deg] = slot end
    return slot
end

-- dropTwistParts(): forget every kept twist's parts (tests, and a stack
-- that wants its parts made afresh).
function Stack.dropTwistParts()
    for i = #_twparts_order, 1, -1 do _twistDrop(_twparts_order[i]) end
    _twparts_order = {}
end

-- _turnedParts(i, pose, night, f) -> parts: book i's three faces turned to
-- pose (the selected book's turn, or a resting twist), made once a pose
-- (rec.poses, _posesSlot): each a source buffer and the blits that lay it down, { sx,
-- sy, w, h, dx, dy } in px from the unturned spine's top left corner.
-- Everything a column or a row at a time, never a pixel:
--   front  the spine scaled by cos (its length turned), its columns in runs
--          of one drop (pose.drop); at a twist's small angle, where the
--          length turns to the same pixel, straight from the spine;
--   top    the cover (the stack's mapped face) scaled by cos, each row moved
--          along by its depth (z sin), the rows scaled by 1 / cos, then its
--          columns moved down (an affine map split into two shears), in runs;
--   ends   the end face that comes forward (renderSpineTop's page block,
--          turned with the book), a column per screen column, each at the
--          end face's height there.
-- f: the book's faces() entry (nil: none shows square). A turn maps its
-- cover as it always has. A twist decodes no more than the square stack:
-- with f its cover (already mapped under the same key), its edge baked in;
-- without f, or with no cover, its tone: no buffer, its runs and its edge
-- painted (part.tone, part.edge, part.edges). A twist's top and ends leave
-- out what its clip cuts.
function Stack:_turnedParts(i, pose, night, f)
    local built = self._built
    local rec = built.books[i]
    local twist = pose.twist == true
    local tone_only = twist and not f
    -- Kept apart by kind, angle and source (a turn and a twist can share an
    -- angle), in nested tables: a paint's lookup makes nothing.
    local slot = _posesSlot(rec, twist, pose.deg)
    local key = (tone_only or rec.no_cover) and "f" or "c"
    local hit = slot[key]
    if hit and not (hit.shared and hit.shared.dead) then return hit end
    if hit then
        -- Its kept parts went (dead): the scaled spine was this build's own.
        local fb = hit.front and hit.front.buf
        if fb and fb ~= rec.bb then _free(fb) end
        slot[key] = nil
    end
    local L, t, c, s = pose.L, pose.t, pose.c, pose.s
    local H = rec.bb:getHeight()
    local Wc = math.max(1, math.floor(L * c + 0.5))
    local same = twist and Wc == rec.bb:getWidth()
    local ck
    if twist then
        -- Kept across builds (_twparts): its cover's kind decides the key,
        -- so find it first (the faces cache's, as the build would).
        local fh_ = pose.fh or 0
        if fh_ > 0 and key == "c" and not self:_faceOf(rec, L, fh_, built.turn, night) then key = "f" end
        ck = self:_twistKey(rec, pose, night, key)
        local e = _twparts[ck]
        if e then
            local parts = { top = e.top, shared = e,
                            ends = e.ends or (rec.end_bb and { buf = rec.end_bb, runs = {} }),
                            front = { buf = same and rec.bb or _scaledCopy(rec.bb, Wc, H), runs = e.fruns } }
            slot[key] = parts
            return parts
        end
    end
    local parts = {}
    -- The spine.
    local front = { buf = same and rec.bb or _scaledCopy(rec.bb, Wc, H), runs = {} }
    local X0 = math.floor(pose.X0 + 0.5)
    for k = 0, Wc - 1 do
        local dy = math.floor(pose:drop(k / c) + 0.5)
        local last = front.runs[#front.runs]
        if last and last.dy == dy and last.sx + last.w == k then last.w = last.w + 1
        else front.runs[#front.runs + 1] = { sx = k, sy = 0, w = 1, h = H, dx = X0 + k, dy = dy } end
    end
    parts.front = front
    -- The cover.
    local fh = pose.fh or 0
    if fh > 0 then
        local mapped, fill
        if not tone_only then mapped, fill = self:_faceOf(rec, L, fh, built.turn, night) end
        if not mapped then key = "f" end
        if twist and not mapped then
            -- Its tone, painted: what is never decoded makes no buffer.
            local Wf = math.max(1, math.floor(L * c + 0.5))
            local sh = _faceShear(pose, Wf, fh)
            local tone = self:_toneOf(rec, night)
            parts.top = { tone = tone, edge = _edgeTone(tone, night),
                          runs = _clipRuns(sh.runs, pose.clip),
                          edges = _clipRuns(_faceEdges(sh, true, _edgePx()), pose.clip) }
        else
            local src = mapped
            if not src and fill then
                src = Blitbuffer.new(L, fh, rec.bb:getType())
                src:paintRectRGB32(0, 0, L, fh, fill)
            end
            if src then
                local Wf = math.max(1, math.floor(src:getWidth() * c + 0.5))
                -- A twist whose face keeps its width reads the mapped face
                -- itself (the cache's: read, never freed).
                local Hs = src
                if not (twist and Wf == src:getWidth()) then
                    Hs = _scaledCopy(src, Wf, fh)
                    if src ~= mapped then _free(src) end
                end
                local sh = _faceShear(pose, Wf, fh)
                local shift, m = sh.shift, sh.m
                local J = Blitbuffer.new(sh.Jw, sh.Jh + LAP, Hs:getType())
                for jr = 0, sh.Jh + LAP - 1 do
                    local r = math.min(fh - 1, math.floor(jr * c))
                    J:blitFrom(Hs, math.floor(r * shift - m - sh.d + 0.5), jr, 0, r, Wf, 1)
                end
                if Hs ~= mapped then _free(Hs) end
                if twist then
                    -- Its darker edge, as the square face has, baked in once.
                    _shadeEdges(J, _faceEdges(sh, false, _edgePx()), night)
                end
                parts.top = { buf = J, runs = twist and _clipRuns(sh.runs, pose.clip) or sh.runs }
            end
        end
    end
    -- The end that comes forward: column 0 of its page block the far side
    -- for the usual turn (its top went left when turned), the near side
    -- otherwise, at either end (depth runs the same way at both).
    if rec.end_bb then
        local E, EH = rec.end_bb:getWidth(), rec.end_bb:getHeight()
        local D = pose.D
        local far_left = built.turn ~= 270
        local ends = { buf = rec.end_bb, runs = {} }
        local h = math.min(EH, t)
        -- A twist's: every column whose centre is on the end face, as its
        -- cover's runs, its shadow columns (FlatStack.shadowColumns) and
        -- taps (pose:contains) read it; a turn's as it always was.
        local X0, X1, Xs
        if s >= 0 then
            X0 = twist and math.ceil(pose.xl - 0.5) or math.ceil(pose.xl)
            X1 = math.floor(pose.X0 + 0.5) - 1
        else
            X0 = math.floor(pose.X1 + 0.5)
            X1 = twist and (math.ceil(pose.xr - 0.5) - 1) or (math.floor(pose.xr) - 1)
        end
        for X = X0, X1 do
            local z
            if s >= 0 then Xs = (pose.X0 - X - 0.5) / s else Xs = (X - pose.X1 + 0.5) / -s end
            z = math.max(0, math.min(D, Xs))
            local u = z / D
            local ce = math.min(E - 1, math.max(0, math.floor((far_left and (1 - u) or u) * E)))
            ends.runs[#ends.runs + 1] = { sx = ce, sy = 0, w = 1, h = h, dx = X,
                                          dy = math.floor(pose:endTop(z) + 0.5) }
        end
        if twist and #ends.runs > 0 then ends = _twistEnds(rec.end_bb, ends.runs, h) end
        if twist then ends.runs = _clipRuns(ends.runs, pose.clip) end
        parts.ends = ends
    end
    if ck then
        -- The cache frees what it holds, so it holds only buffers made for
        -- it: an end face with no columns is still the stack's own end_bb.
        local ends = parts.ends
        if ends and ends.buf == rec.end_bb then ends = nil end
        local e = { top = parts.top, ends = ends, fruns = parts.front.runs }
        _twistPut(ck, e)
        parts.shared = e
    end
    slot[key] = parts
    return parts
end

-- _twistKey(rec, pose, night, kind) -> string: what a twist's parts depend
-- on (_twparts): its face's key (book, cover, size, turn, night, boost)
-- first, so dropFaces finds it; its kind (cover or tone), tone, size,
-- twist and clip; its spine's and page block's sizes, the ground (the
-- page block's corners show it) and the edge's width.
function Stack:_twistKey(rec, pose, night, kind)
    local built = self._built
    local src = rec.face_book or rec.book
    local tone = self:_toneOf(rec, night)
    local clip = pose.clip
    local e = rec.end_bb
    return table.concat({ _faceKey(src, pose.L, pose.fh or 0, built.turn, night), kind,
        pose.t, pose.D, pose.deg, clip and clip.y or "", clip and clip.x0 or "", clip and clip.x1 or "",
        tone.r, tone.g, tone.b, rec.bb:getWidth(), rec.bb:getHeight(),
        e and e:getWidth() or "", e and e:getHeight() or "", built.see and "s" or "o",
        tostring(rec.binding), _edgePx() }, "|")
end

-- _paintTurned(bb, x, y, i, pose, night, see, f): book i posed, back to
-- front: its cover, its end face, its spine; no shadow. The books above it
-- paint over it after. A tone face is painted (opaque, as a square face
-- span is); every blit blends over a wallpaper (see).
function Stack:_paintTurned(bb, x, y, i, pose, night, see, f)
    local rec = self._built.books[i]
    local parts = self:_turnedParts(i, pose, night, f)
    local ox, oy = x + rec.x + pose.dx, y + rec.y + pose.dy
    local SeeThrough = require("lib/bookshelf_see_through")
    local keep
    if rec.faded then
        -- A twist's cover rises highest at its pivot's back corner; the
        -- turn keeps the rect it has always faded.
        local top = pose.twist and -pose.D * pose.c * pose.v or pose:endTop(pose.D)
        keep = SeeThrough.take(bb, ox + math.floor(pose.xl), oy + math.floor(top),
                               math.ceil(pose.xr - pose.xl), math.ceil(pose.below + pose.t - top))
    end
    for _, name in ipairs({ "top", "ends", "front" }) do
        local part = parts[name]
        if part and part.buf then
            local buf = part.buf
            for _, r in ipairs(part.runs) do
                if see and bb.alphablitFrom then
                    bb:alphablitFrom(buf, ox + r.dx, oy + r.dy, r.sx, r.sy, r.w, r.h)
                else
                    bb:blitFrom(buf, ox + r.dx, oy + r.dy, r.sx, r.sy, r.w, r.h)
                end
            end
        elseif part and part.tone then
            for _, r in ipairs(part.runs) do
                bb:paintRectRGB32(ox + r.dx, oy + r.dy, r.w, r.h, part.tone)
            end
            for _, r in ipairs(part.edges) do
                bb:paintRectRGB32(ox + r.dx, oy + r.dy, r.w, r.h, part.edge)
            end
        end
    end
    if keep then SeeThrough.put(keep, bb, require("lib/bookshelf_cover_progress").FADE_STRENGTH) end
end

-- _paintBand(bb, x, y, night): a flat box's band at the foot, the full
-- width, the series name centred in it, in the slipcase's board, font and
-- ink (lib/bookshelf_series_box_widget).
function Stack:_paintBand(bb, x, y, night)
    local band = self._band or 0
    if band < 1 then return end
    local SpineShelf = _shelf()
    local by = y + self.height - band
    local box = self._box
    if not self._band_look then
        self._band_look = SpineShelf.shownLook(self:_boxFace()) or { r = 60, g = 60, b = 60 }
    end
    -- The series' own colours when it has them (lib/bookshelf_box_looks).
    local board, ink = require("lib/bookshelf_series_boxes").lookColors(
        box and box.series_name, self._band_look, night)
    bb:paintRectRGB32(x, by, self.width, band, board)
    local BoxWidget = require("lib/bookshelf_series_box_widget")
    local sb = self.entry.series_box
    if not self._name then
        local pad = math.max(1, Screen:scaleBySize(3))
        local font = require("lib/bookshelf_fonts").getUIFontFace() or "cfont"
        self._name = BoxWidget.fitName(box.series_name or "", sb.label_size,
                                       math.max(1, self.width - 2 * pad), font)
    end
    local sz = self._name:getSize()
    self._name.fgcolor = ink
    self._name:paintTo(bb, x + math.floor((self.width - sz.w) / 2),
                       by + math.floor((band - sz.h) / 2))
end

Stack._mapFace, Stack._faceKey, Stack._frontArt, Stack._relief = _mapFace, _faceKey, _frontArt, relief
Stack._faceShear, Stack._faceEdges, Stack._twistEnds = _faceShear, _faceEdges, _twistEnds

function Stack:free()
    self:_dropBuilt()
    if self._name and self._name.free then self._name:free() end
    self._name = nil
end

return Stack
