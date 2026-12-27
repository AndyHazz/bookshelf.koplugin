-- lib/bookshelf_flat_stack.lua
-- Lay flat: books a reader laid on their sides pile into stacks. Pure
-- geometry over SpineShelf.plan's entries, no widgets: plan() marks each
-- flat book's entry (flat = true) and hands the list here to fold.
local SpineLayout = require("lib/bookshelf_spine_layout")
local Space       = require("lib/bookshelf_space")

local FlatStack = {}

-- limit(row_h) -> px: the tallest a stack may stand on a row, the height a
-- spine of the default shape gets there.
function FlatStack.limit(row_h)
    return SpineLayout.spineHeight(row_h, SpineLayout.DEFAULT_ASPECT)
end

-- stackLimit(row_h, room) -> px: the tallest a loose stack of laid-flat
-- books may pile on a row. A stack never lifts when one of its books is
-- picked, so it may stand as tall as the tallest spine (and a little over),
-- not only as a spine of the default shape: up to the row's height, and no
-- higher than room (px, optional: the clear height above the books' feet,
-- SpineShelf.stackHeadroom), so its top stays under the shelf above.
function FlatStack.stackLimit(row_h, room)
    row_h = math.floor(tonumber(row_h) or 0)
    local lim = row_h
    room = tonumber(room)
    if room and room < lim then lim = math.floor(room) end
    return (lim > 0) and lim or 1
end

-- faceOf(e) -> px: the top face a book shows lying on top of a stack, its
-- cover width (from its look's aspect) foreshortened by the camera.
function FlatStack.faceOf(e)
    local aspect = (e.look and e.look.aspect) or SpineLayout.DEFAULT_ASPECT
    return math.floor(math.floor(e.h / aspect) * SpineLayout.VIEW_SIN)
end

-- shape(run) -> stack, w, h: the stack a run of entries (bottom first) piles
-- into, its width and height. A book lying down shows its standing height
-- as its length (L = e.h) and its standing width as its thickness (t =
-- e.w); the top book's cover, seen from above, is its cover width (D)
-- foreshortened by the camera. The height is the highest face's far edge:
-- a lower book's face can rise past the top one's (FlatStack.peak).
function FlatStack.shape(run)
    local lengths, thick, depths, face_hs = {}, {}, {}, {}
    local w, sum_t, h = 0, 0, 0
    for i, e in ipairs(run) do
        lengths[i], thick[i] = e.h, e.w
        if e.h > w then w = e.h end
        sum_t = sum_t + e.w
        -- Each book's cover width and its top face as the camera sees it: a
        -- longer book under a shorter one shows the ends of its own face.
        local aspect = (e.look and e.look.aspect) or SpineLayout.DEFAULT_ASPECT
        depths[i] = math.floor(e.h / aspect)
        face_hs[i] = math.floor(depths[i] * SpineLayout.VIEW_SIN)
        h = FlatStack.peak(h, sum_t - e.w, e)
    end
    local face_h = face_hs[#run] or 0
    return { books = run, lengths = lengths, thick = thick,
             depths = depths, face_hs = face_hs,
             top_d = depths[#run], face_h = face_h }, w, h
end

-- peak(h, sum_t, e) -> px: a stack's height (h, the highest face's far edge
-- so far, 0 for none) once e lies on books sum_t thick: e's own top plus its
-- face, if that is higher. What shape gives and what fold holds under the
-- limit.
function FlatStack.peak(h, sum_t, e)
    return math.max(h or 0, sum_t + e.w + FlatStack.faceOf(e))
end

-- One stack entry from a run of flat entries, bottom first.
local function build(run, gap)
    local first, last = run[1], run[#run]
    -- Preserve shelf order and pagination, reversing only the physical pile.
    if first.item and first.item._series_box then
        for i = 1, math.floor(#run / 2) do
            local j = #run + 1 - i
            run[i], run[j] = run[j], run[i]
        end
    end
    local stack, w, h = FlatStack.shape(run)
    local top = run[#run]
    local g = first.gap_before or 0
    local gb = first.gap_base or 0
    -- A face-out's air, as covers get, except at the very start of the
    -- list, which stands at no gap (gap is nil there).
    if gap and g < gap then g = gap end
    if gap and gb < gap then gb = gap end
    return {
        stack = stack,
        book = top.book, item = first.item, item_idx = first.item_idx,
        -- The last book's item: the cursor steps past it, not just the first.
        item_idx_last = last.item_idx,
        run_idx = first.run_idx, section_label = first.section_label,
        w = w, h = h, w_dp = w, ref_w_dp = first.ref_w_dp,
        face_out = false, gap_before = g, gap_base = gb,
        look = top.look, binding = top.binding, label = "", in_group = first.in_group,
    }
end

-- sectionOf(e) -> key | nil: the tagged section or group a plan entry
-- stands in, nil for an untagged lone book. Lone books are each their own
-- run (run_idx) yet stack together; a section tag or a group is a run with
-- a name badge, which a stack does not cross.
local function sectionOf(e)
    if e.section_label then return "s\0" .. tostring(e.section_label) end
    if e.item and e.item.books then return "g\0" .. tostring(e.run_idx) end
    return nil
end

-- fold(entries, limit) -> entries: a new list in which every maximal run of
-- consecutive flat entries in one section (sectionOf) is replaced by stacks. A
-- book that would take a stack past `limit` starts the next one. Non-flat entries are
-- kept, except that the one after a stack gets a face-out's gap.
-- A list with no flat entry comes back as the same table.
function FlatStack.fold(entries, limit)
    local any = false
    for i = 1, #entries do
        if entries[i].flat then any = true break end
    end
    if not any then return entries end
    -- A face-out's gap. Required here, not at load: SpineShelf requires
    -- this module, and by the time it plans it has finished loading.
    local gap = Space.px(require("lib/bookshelf_spine_shelf").FACE_GAP_DP)
    local out, run, run_t, run_h = {}, nil, 0, 0
    local function close()
        if run then out[#out + 1] = build(run, #out > 0 and gap or nil) end
        run, run_t, run_h = nil, 0, 0
    end
    for i = 1, #entries do
        local e = entries[i]
        if e.flat then
            -- A section or group boundary ends a stack, as a section's tag
            -- and gap would.
            if run and sectionOf(e) ~= sectionOf(run[#run]) then close() end
            -- A new series volume goes underneath, raising the whole pile.
            -- Manually laid books still go on top.
            local h
            if e.item and e.item._series_box then
                h = e.w + math.max(run_h, FlatStack.faceOf(e))
            else
                h = FlatStack.peak(run_h, run_t, e)
            end
            if run and h > limit then
                close()
                h = FlatStack.peak(0, 0, e)
            end
            run = run or {}
            run[#run + 1] = e
            run_t, run_h = run_t + e.w, h
        else
            local after_stack = run ~= nil
            close()
            -- Set in place: plan() folds fresh entries, before it caches them.
            if after_stack then
                if (e.gap_before or 0) < gap then e.gap_before = gap end
                if (e.gap_base or 0) < gap then e.gap_base = gap end
            end
            out[#out + 1] = e
        end
    end
    close()
    return out
end

-- ── Drawing ────────────────────────────────────────────────────────────────
-- The painter is lib/bookshelf_flat_stack_widget; these are its sums.

-- turn(rotation) -> 90 | 270: the bb:rotatedCopy degree that lays a standing
-- spine down with its title reading left to right. rotation is the title's
-- (SpineShelf.titleRotation(): 270 top-down, 90 bottom-up) or the setting's
-- name. KOReader's rotatedCopy(90) turns a picture anticlockwise on screen
-- (its top goes left), 270 clockwise. Top-down lettering reads left to right
-- turned anticlockwise, head at the left; bottom-up turned clockwise, head
-- at the right.
function FlatStack.turn(rotation)
    if rotation == "bottom_up" or rotation == 90 then return 270 end
    return 90
end

-- topFace(L, D, x0, y0) -> quad: the top face of a book of lying length L and
-- cover width D whose top edge runs from (x0, y0) to (x0 + L, y0), as the
-- shelf camera sees it: corners front-left, front-right, back-right,
-- back-left. The far edge rises D * VIEW_SIN, straight up, as a standing
-- book's page block rises above its spine (SpineLayout.topEdgeHeight).
function FlatStack.topFace(L, D, x0, y0)
    local h = math.floor(D * SpineLayout.VIEW_SIN)
    return { { x0, y0 }, { x0 + L, y0 }, { x0 + L, y0 - h }, { x0, y0 - h } }
end

-- coverPixel(u, v, turn) -> cu, cv: from a point on the top face (u along
-- the length, left to right; v front to back; 0..1 each) to the point on the
-- cover picture (cu across, cv down; 0..1 each) shown there. The cover is
-- turned with the book (turn as FlatStack.turn gives it): head at the left
-- and its spine edge at the front for 90; head at the right for 270, turned
-- the other way, never mirrored.
function FlatStack.coverPixel(u, v, turn)
    if turn == 270 then return 1 - v, 1 - u end
    return v, u
end

-- faceHeight(stack, i) -> px: book i's top face height (face_hs, else the
-- top book's face_h).
local function faceHeight(stack, i)
    local hs = stack.face_hs
    if hs and hs[i] then return hs[i] end
    if i == #(stack.lengths or {}) then return stack.face_h or 0 end
    return 0
end

local function stackWidth(stack)
    local w = 0
    for _, l in ipairs(stack.lengths or {}) do if l > w then w = l end end
    return w
end

-- bookSpans(stack, w, drawn) -> { { x, w } ... }: where each book lies,
-- bottom first, x from the stack's left, centred in w (the stack's width
-- when nil). drawn[i] (optional): book i's spine as actually painted, which
-- the crop and turn can leave a pixel or two short of its length; it is
-- centred on the book's own span, as the widget blits it.
function FlatStack.bookSpans(stack, w, drawn)
    local L = stack.lengths or {}
    w = w or stackWidth(stack)
    drawn = drawn or {}
    local out = {}
    for i = 1, #L do
        local d = drawn[i] or L[i]
        out[i] = { x = math.floor((w - L[i]) / 2) + math.floor((L[i] - d) / 2), w = d }
    end
    return out
end

-- posedSpans(stack, w, drawn, poses) -> { { x, w, pose, at } ... }: bookSpans
-- with each posed book's span (poses[i], a turnPose or a twist) its outline
-- as drawn: x = floor(at + xl), w = ceil(at + xr) - x, where at = sp.x +
-- pose.dx is where the pose's frame starts (its unturned spine's left end,
-- moved). The books not in poses keep their spans.
function FlatStack.posedSpans(stack, w, drawn, poses)
    local out = FlatStack.bookSpans(stack, w, drawn)
    for i, sp in ipairs(out) do
        local P = poses and poses[i]
        if P then
            local at = sp.x + (P.dx or 0)
            local x = math.floor(at + P.xl)
            out[i] = { x = x, w = math.ceil(at + P.xr) - x, pose = P, at = at }
        end
    end
    return out
end

-- spineOf(sp) -> l, r: the columns [l, r) a span's spine is drawn over: a
-- posed one's turned spine as the painter lays its runs (from pose.X0, its
-- length times cos), else the span itself.
local function spineOf(sp)
    local P = sp.pose
    if not P then return sp.x, sp.x + sp.w end
    local l = sp.at + math.floor(P.X0 + 0.5)
    return l, l + math.max(1, math.floor(P.L * P.c + 0.5))
end
FlatStack.spineOf = spineOf

-- faces(stack, w, drawn) -> { { i, x, L, h, spans = { { x, w } ... } } ...
-- }: the books whose own top face shows, bottom first, over each book's
-- span (bookSpans, so a face spans exactly its painted spine; L is that
-- span's width), x relative to the stack's left. The top book's face shows
-- whole; a lower book's only where it reaches past the book on it, at both
-- ends. A book wholly under the next one is not listed, so its cover is
-- never decoded (a turned book's is: FlatStack.turnPose).
function FlatStack.faces(stack, w, drawn)
    local n = #(stack.lengths or {})
    local spans_of = FlatStack.bookSpans(stack, w, drawn)
    local out = {}
    for i = 1, n do
        local fh = faceHeight(stack, i)
        local s = spans_of[i]
        local l = s.x
        local r = l + s.w
        local spans = {}
        if i == n then
            spans[1] = { x = l, w = s.w }
        else
            local u = spans_of[i + 1]
            local nl, nr = u.x, u.x + u.w
            if nl > l then spans[#spans + 1] = { x = l, w = math.min(nl, r) - l } end
            if nr < r then
                local a = math.max(nr, l)
                spans[#spans + 1] = { x = a, w = r - a }
            end
        end
        if fh > 0 and s.w > 0 and #spans > 0 then
            out[#out + 1] = { i = i, x = l, L = s.w, h = fh, spans = spans }
        end
    end
    return out
end

-- ── A book turned out of the pile ───────────────────────────────────────────
-- The selected book turns toward the viewer about the upright through its
-- right front corner, its left end coming out, in place of a standing book's
-- lift. Real geometry, under the shelf camera (orthographic, pitched
-- VIEW_SIN; heights as the stack draws them, so a depth d shows d * VIEW_SIN
-- up and a thickness as itself):
--   the book a box, x along it (0 at its left end), y up its thickness,
--   z back into the shelf (0 at the spine, D at the fore-edge: its cover
--   width); turned by theta about (x = L, z = 0), so z' = -(L - x) sin +
--   z cos, x' = L - (L - x) cos - z sin; on screen X = x', up = y + z' *
--   VIEW_SIN.
-- Three faces show: the spine (front), sloping down to the left by
-- L sin VIEW_SIN, its uprights upright; the cover on top, its back edge
-- moved left by D sin; the page block at the left end, a parallelogram whose
-- top and bottom edges run up and to the left. The right end stays put, so
-- the books under it keep their right ends to tap.
FlatStack.TURN_DEG = 10
-- Opening, the turned book slides straight out toward the viewer (a move of
-- the whole box along -z: on screen, down by the depth times VIEW_SIN, X
-- unchanged), as if pulled from the pile: this far down on screen, every
-- book (the bottom one over the plank's edge: it lasts one frame).
FlatStack.OPEN_SLIDE_DP = 12

-- _frame(L, D, deg) -> c, s, p, X0, X1, xl, xr: the turned outline's corners
-- (turnPose's), without the closures, for a fit that tries many angles.
local function _frame(L, D, deg)
    local th = math.rad(deg)
    local c, s = math.cos(th), math.sin(th)
    local p = deg < 0 and 0 or L
    local X0, X1 = p * (1 - c), p + (L - p) * c
    return c, s, p, X0, X1, math.min(X0, X0 - D * s), math.max(X1, X1 - D * s)
end

-- turnPose(L, t, D, deg) -> pose: the book's faces turned by deg, in px from
-- its unturned spine's top left corner (X right, Y down). A positive deg
-- turns it about its right front corner (its left end comes out), a
-- negative one about its left front corner (its right end comes out): the
-- mirror of the positive turn about the book's middle, every edge at L - X,
-- but the spine and cover never mirrored (a cover point keeps its x).
--   pose.p           the pivot's x: L, or 0 for a negative deg
--   pose.X0          the spine's left edge, turned (p (1 - cos))
--   pose.X1          the spine's right edge, turned (p + (L - p) cos: L, or
--                    L cos for a negative deg)
--   pose.Xe          the edge of the end that comes forward (X0, or X1)
--   pose.xl          the leftmost the book reaches (the page block's back
--                    edge, X0 - D sin, for a positive deg)
--   pose.xr          the rightmost (L for a positive deg, X1 + D |sin| for
--                    a negative one)
--   pose.below       the lowest it is drawn: the forward end's drop
--   pose.dx          how far the whole pose is moved right (fitPose; 0)
--   pose.dy          how far it is moved down, slid toward the viewer (0)
-- and its methods (shared, so making a pose makes no closures: a page of
-- twisted stacks makes dozens, and each one built in a loop stopped the
-- loop compiling):
--   pose:drop(xc)    how far spine column xc (0..L) is drawn down
--   pose:frontAt(X)  the spine's rows at X: top, or nil
--   pose:endTop(z)   the end face's top edge at depth z (its X: Xe - z sin)
--   pose:topAt(X)    the highest row the book shows at X (its skyline), nil
--                    off it
--   pose:bottomAt(X) the lowest
--   pose:contains(X, Y) true on any of its faces; false wherever pose.clip
--                    ({ y, x0, x1 }, set by the painter) cuts it away: the
--                    rows above y over the columns x0 <= X < x1
--   pose:coverAt(X, Y) -> xc, z on the cover (nil off it)
-- All linear: the painter maps each face a column (or row) of pixels at a
-- time (lib/bookshelf_flat_stack_widget). A copy keeps them with
-- setmetatable(copy, getmetatable(pose)).
local Pose = {}
Pose.__index = Pose
FlatStack.Pose = Pose

-- A book point (xc from its left end, z back) lands at
-- X = p + (xc - p) cos - z sin, Y = -((xc - p) sin + z cos) v.
function Pose:drop(xc) return (self.p - xc) * self.s * self.v end
function Pose:endTop(z) return self.L * math.abs(self.s) * self.v - z * self.c * self.v end
function Pose:frontAt(X)
    if X < self.X0 or X >= self.X1 then return nil end
    return self:drop((X - self.X0) / self.c)
end
function Pose:coverAt(X, Y)
    local c, s, v = self.c, self.s, self.v
    local dx, dy = X - self.X0, Y - self.p * s * v
    local xc = dx * c - s * dy / v
    local z = -(c * dy + s * v * dx) / v
    if xc < 0 or xc >= self.L or z < 0 or z >= self.D then return nil end
    return xc, z
end
function Pose:topAt(X)
    if X < self.xl or X >= self.xr then return nil end
    local c, s, v, D, p = self.c, self.s, self.v, self.D, self.p
    -- Unturned, the cover's back edge is level across the book.
    if s == 0 then return -D * c * v end
    -- The cover's highest point here: the furthest back it reaches.
    local zhi = math.min(D, (p - X) / s)
    local zlo = math.max(0, (self.Xe - X) / s)
    if zhi >= zlo then
        local xc = (X - self.X0 + zhi * s) / c
        return (p - xc) * s * v - zhi * c * v
    end
    return self:frontAt(X)
end
-- _inEnd(P, X): X over the end face (left of the spine for a positive
-- turn, right of it for a negative one; none unturned).
local function _inEnd(P, X)
    local s = P.s
    if s > 0 then return X >= P.xl and X < P.X0 end
    if s < 0 then return X >= P.X1 and X < P.xr end
    return false
end
function Pose:bottomAt(X)
    if X < self.xl or X >= self.xr then return nil end
    if not _inEnd(self, X) then return self:frontAt(X) + self.t end
    return self:endTop((self.Xe - X) / self.s) + self.t
end
function Pose:contains(X, Y)
    local clip = self.clip
    if clip and Y < clip.y and X >= clip.x0 and X < clip.x1 then return false end
    local f = self:frontAt(X)
    local t = self.t
    if f and Y >= f and Y < f + t then return true end
    if _inEnd(self, X) then
        local top = self:endTop((self.Xe - X) / self.s)
        if Y >= top and Y < top + t then return true end
    end
    return self:coverAt(X, Y) ~= nil
end

function FlatStack.turnPose(L, t, D, deg)
    local v = SpineLayout.VIEW_SIN
    local c, s, p, X0, X1, xl, xr = _frame(L, D, deg or FlatStack.TURN_DEG)
    local P = setmetatable({ L = L, t = t, D = D, c = c, s = s, v = v, deg = deg, dx = 0, dy = 0,
                             p = p, X0 = X0, X1 = X1, xl = xl, xr = xr }, Pose)
    -- The end that comes forward: the left one for a positive turn.
    P.Xe = (s >= 0) and X0 or X1
    P.below = L * math.abs(s) * v
    return P
end

-- fitPose(L, t, D, deg, x, w, room_left, room_right) -> pose: turnPose for a
-- book lying at x in a stack w wide, moved right (pose.dx, its pixels and
-- taps all shifted) so its drawn outline (page block to right end) is
-- centered on where it lies: as much clear either side as before. Kept to
-- its room: its page block may reach room_left past the stack's left, its
-- right end room_right past its right (the empty row beside the stack; nil:
-- no limit), never further, so it never covers a neighbour. Where centered
-- would pass a limit it is centered in that room instead; where the room is
-- narrower than its outline it turns less, a half degree at a time, down to
-- MIN_DEG, and below that only as far as it must.
FlatStack.MIN_DEG = 5
-- _fit(L, t, D, a, x, lo, hi) -> pose | nil: fitPose's try at angle a.
local function _fit(L, t, D, a, x, lo, hi)
    local P = FlatStack.turnPose(L, t, D, a)
    -- Centered where it lies: the outline's middle, (xl + L) / 2, on
    -- the book's own, L / 2.
    local dx = math.floor(-P.xl / 2 + 0.5)
    if x + dx + P.xl < lo or x + dx + L > hi then
        if hi - lo < L - P.xl then return nil end
        dx = math.floor((lo + hi) / 2 - (x + (P.xl + L) / 2) + 0.5)
        if x + dx + P.xl < lo then dx = math.ceil(lo - x - P.xl) end
        if x + dx + L > hi then dx = math.floor(hi - x - L) end
        if x + dx + P.xl < lo then return nil end
    end
    P.dx = dx
    return P
end
function FlatStack.fitPose(L, t, D, deg, x, w, room_left, room_right)
    local lo = room_left and -room_left or -math.huge
    local hi = room_right and (w + room_right) or math.huge
    local a = deg
    while a > 0 do
        local P = _fit(L, t, D, a, x, lo, hi)
        if P then return P end
        a = a - 0.5
    end
    local P = FlatStack.turnPose(L, t, D, 0)
    P.dx = 0
    return P
end

-- ── A twisted stack's books ─────────────────────────────────────────────────
-- On an Untidy shelf every book of a loose stack rests a little askew on the
-- one under it: turned about the upright either way (turnPose's own
-- geometry, a small signed angle) and slid along the row, each by its own
-- amount, the same every time for the same book.
FlatStack.TWIST_MIN_DEG = 0.8
FlatStack.TWIST_MAX_DEG = 2.0
FlatStack.TWIST_SLIDE_DP = 4

-- Park-Miller over the path's bytes, as SpineShelf.randomPick and Lean.pick
-- (lib/bookshelf_lean.lua) hash a book's path: copied here so the geometry
-- needs neither module. Its own seed, and its sign taken after more rounds
-- than Lean.pick's, so a book's twist and its lean go the same way about
-- half the time, not mostly.
local PM_M = 2147483647
local TWIST_SEED = 0x54575354
local function _pmStep(h) return (h * 48271) % PM_M end

-- twistOf(key) -> deg, slide_dp: the twist a book rests at, from its pose key
-- (SpineShelf.poseKey): deg signed, TWIST_MIN_DEG..TWIST_MAX_DEG either way;
-- slide_dp signed, up to TWIST_SLIDE_DP either way (0 allowed). nil, 0 for a
-- key that is not a string. Looked up on the module at call time, so tests
-- and rig drivers can pin it.
function FlatStack.twistOf(key)
    if type(key) ~= "string" then return nil, 0 end
    local h = TWIST_SEED % PM_M + 1
    for i = 1, #key do h = (h * 131 + key:byte(i)) % PM_M end
    for _i = 1, 7 do h = _pmStep(h) end
    local sign = (h % 2 == 0) and 1 or -1
    h = _pmStep(h)
    local lo, hi = FlatStack.TWIST_MIN_DEG, FlatStack.TWIST_MAX_DEG
    local deg = sign * (lo + (hi - lo) * ((h % 1201) / 1200))
    h = _pmStep(h)
    local slide_sign = (h % 2 == 0) and 1 or -1
    h = _pmStep(h)
    return deg, slide_sign * (FlatStack.TWIST_SLIDE_DP * ((h % 401) / 400))
end

-- twistPose(L, t, D, deg, slide, x, w, room_left, room_right) -> pose: a
-- turnPose for a book lying at x in a stack w wide, turned by deg and slid
-- slide px (pose.dx, whole px), its outline (xl..xr) kept inside the room:
-- room_left px past the stack's left, room_right past its right, each side
-- on its own (nil: no limit there). Where the outline will not fit, the
-- angle gives way first, a tenth of a degree at a time down to square, then
-- the slide, and at the slide kept the largest angle that still fits. Square
-- and unslid always fits a stack's own book; a drawn spine wider than the
-- stack (_standHeight's rounding) with no room lies square and unslid.
-- pose.twist = true, pose.deg the angle used (signed, 0 square).
-- _holds(L, D, a, d, x, lo, hi): twistPose's outline at angle a, slid d,
-- inside lo..hi.
local function _holds(L, D, a, d, x, lo, hi)
    local _, _, _, _, _, xl, xr = _frame(L, D, a)
    return d >= math.ceil(lo - x - xl) and d <= math.floor(hi - x - xr)
end
local function _twisted(L, t, D, a, d)
    local P = FlatStack.turnPose(L, t, D, a)
    P.twist, P.deg, P.dx = true, a, d
    return P
end
function FlatStack.twistPose(L, t, D, deg, slide, x, w, room_left, room_right)
    local lo = room_left and -room_left or -math.huge
    local hi = room_right and (w + room_right) or math.huge
    -- The angles to try, largest first: k / 10 (a repeated a - 0.1 drifts
    -- to 0.99999999999999922 and 1.4e-16), then square.
    local mag = math.abs(deg or 0)
    local sign = (deg or 0) < 0 and -1 or 1
    local angles = { sign * mag }
    for k = math.ceil(10 * mag - 1e-9) - 1, 1, -1 do angles[#angles + 1] = sign * k / 10 end
    angles[#angles + 1] = 0
    local want = math.floor((slide or 0) + 0.5)
    for _, a in ipairs(angles) do
        if _holds(L, D, a, want, x, lo, hi) then return _twisted(L, t, D, a, want) end
    end
    -- No angle fits the whole slide: the slide gives way, to the nearest
    -- that square fits, and then the largest angle at that slide.
    local _, _, _, _, _, xl0, xr0 = _frame(L, D, 0)
    local dlo = math.max(math.ceil(lo - x - xl0), math.min(0, want))
    local dhi = math.min(math.floor(hi - x - xr0), math.max(0, want))
    if dlo > dhi then return _twisted(L, t, D, 0, 0) end
    local d = (want < 0) and dlo or dhi
    for _, a in ipairs(angles) do
        if _holds(L, D, a, d, x, lo, hi) then return _twisted(L, t, D, a, d) end
    end
    return _twisted(L, t, D, 0, 0)
end

-- ── Taps ────────────────────────────────────────────────────────────────────

-- bookAt(stack, y, x, w, drawn, turned) -> index | nil: the book a tap at y
-- (px down from the top of the stack's top face) lands on. The top face
-- counts as the top book; below it, the books by thickness from the top;
-- nil above the stack (y < 0) and below its bottom book. With x (px from the
-- stack's left, the books centered on the longest), what is painted there is
-- asked first, top down: a lower book's face ends beside a shorter book are
-- that book's, even where they rise above the top face (y < 0). A tap on
-- nothing painted (a corner beside a shorter book) takes the y rule.
-- w and drawn as bookSpans takes them: the widget passes the width it paints
-- on and its painted spines, so a tap reads the geometry on screen.
-- turned[i] (a turnPose): book i turned, answering wherever its faces are
-- drawn (past the stack's ends and foot too); the books under it keep what
-- it leaves uncovered, the books above it stay over it.
-- strict (with x): nil wherever no book is painted (no y rule), so a tap on
-- the wall beside or above the pile is no book's.
function FlatStack.bookAt(stack, y, x, w, drawn, turned, strict)
    local L, T = stack.lengths or {}, stack.thick or {}
    local n = #L
    if n == 0 or not y or (y < 0 and not x) then return nil end
    turned = turned or {}
    -- Each book's top, from the top of the stack.
    local top, yy = {}, faceHeight(stack, n)
    for i = n, 1, -1 do
        top[i] = yy
        yy = yy + (T[i] or 0)
    end
    if x then
        w = w or stackWidth(stack)
        local spans_of = FlatStack.bookSpans(stack, w, drawn)
        local face_of = {}
        for _, f in ipairs(FlatStack.faces(stack, w, drawn)) do face_of[f.i] = f end
        -- Paint order backwards: each book's face is over its spine, and
        -- the book above over both.
        for i = n, 1, -1 do
            local sp = spans_of[i]
            local pose = turned[i]
            if pose then
                if pose:contains(x - sp.x - (pose.dx or 0), y - top[i] - (pose.dy or 0)) then return i end
            else
                local f = face_of[i]
                if f and y >= top[i] - f.h and y < top[i] then
                    for _, fs in ipairs(f.spans) do
                        if x >= fs.x and x < fs.x + fs.w then return i end
                    end
                end
                if y >= top[i] and y < top[i] + (T[i] or 0) and x >= sp.x and x < sp.x + sp.w then
                    return i
                end
            end
        end
    end
    -- strict: only what is painted there; nothing else is a book.
    if strict and x then return nil end
    if y >= yy then return nil end
    if y < 0 then return nil end
    if y < top[n] then return n end
    for i = n, 1, -1 do
        if y < top[i] + (T[i] or 0) then return i end
    end
    return nil
end

-- ── Shadows ─────────────────────────────────────────────────────────────────

-- _clippedTop(P, U) -> Y | nil: the highest row a posed book is drawn at U
-- in its frame (pose.topAt), its clip cut away (the rows above clip.y over
-- its columns, where the book on it covers it); nil where none of it is.
local function _clippedTop(P, U)
    local Y = P:topAt(U)
    if not Y then return nil end
    local c = P.clip
    if c and Y < c.y and U >= c.x0 and U < c.x1 then
        if P:bottomAt(U) <= c.y then return nil end
        Y = c.y
    end
    return Y
end

-- _drawnAt(b, X) -> top, bottom | nil: how high over the stack's foot book
-- b (posedColumns' record of it) is drawn in the pixel column X (from the
-- stack's left), its top and its lowest, or nil where none of it is (its
-- centre off the book): a posed book's skyline with its clip cut away, the
-- top the lowest it stands anywhere across the pixel (a slanted end rises
-- some rows across one, and the painted pixel may show only the lower of
-- them), the bottom at its centre; a square one's lying span and face.
local function _drawnAt(b, X)
    local P = b.P
    if not P then
        if X < b.x0 or X >= b.x1 then return nil end
        return b.base + b.fh, b.under
    end
    local U = X + 0.5 - b.at
    local Y = _clippedTop(P, U)
    if not Y then return nil end
    local Yl, Yr = _clippedTop(P, U - 0.5), _clippedTop(P, U + 0.5 - 1e-6)
    if Yl and Yl > Y then Y = Yl end
    if Yr and Yr > Y then Y = Yr end
    return b.base - Y, b.base - P:bottomAt(U)
end

-- posedColumns(stack, x, foot_h, without, spans): shadowColumns for books
-- drawn posed (spans: FlatStack.posedSpans). One pixel column at a time,
-- from what is drawn there (each X read at its centre):
--   the column's top is the book drawn highest of those it stands for (an
--   upper one where two are as high), its height that book's skyline with
--   its clip cut away, rounded down, and each run of one height under one
--   book a column, so no column stands higher than the book under it;
--   a column stands only over a spine (a book's lying or turned body, which
--   rests on the books or the foot below it, or overhangs a shorter one:
--   pockets), as high as the books from that spine down are drawn, and
--   higher only where a book above comes down onto them (an end face that
--   meets the book under it). An end face alone, or one over a gap, is
--   drawn in the air: the open strip under it is the wall, which the wedge
--   beside the pile runs in under, and its top gets a halo of its own
--   (cols.halos, { x, w, h }), as the pile's top does;
--   spine is the uppermost book whose spine is under the column (a book
--   above it may show higher there: an end face rising behind it), so a
--   pocket under an overhang is found by the spine that overhangs;
--   touching columns under one posed book carry posed (the same token, so
--   ShadowAssets.paintRow casts no wedge between them), and at its pivot end
--   the outermost column carries the steps its slanted end is drawn in
--   (stairs_r for a positive turn, stairs_l for a negative one: { h, d }
--   from that column inward, d how far each step's outer edge stands from
--   its own), the corner's height as that side's left_h / right_h (the
--   other side its own h), and the steps below the corner slant (no halo:
--   the side's wedge runs up it instead).
local function posedColumns(stack, x, foot_h, without, spans)
    local thick = stack.thick or {}
    local n = #(stack.lengths or {})
    local recs, by_index = {}, {}
    local lo, hi = math.huge, -math.huge
    local base = foot_h or 0
    -- The book left out: where its spine lay and the top it lay up to.
    local gone
    for k = 1, n do
        local under = base
        base = base + (thick[k] or 0)
        local sp = spans[k]
        if k == without and sp and sp.w > 0 then
            local sl, sr = spineOf(sp)
            gone = { sl = sl, sr = sr, top = base }
        end
        if k ~= without and sp and sp.w > 0 then
            local sl, sr = spineOf(sp)
            local b = { k = k, base = base, under = under, x0 = sp.x, x1 = sp.x + sp.w,
                        sl = sl, sr = sr, P = sp.pose, at = sp.at, fh = faceHeight(stack, k),
                        tok = sp.pose and ((stack.books and stack.books[k]) or {}) or nil }
            recs[#recs + 1] = b
            by_index[k] = b
            if sp.x < lo then lo = sp.x end
            if sp.x + sp.w > hi then hi = sp.x + sp.w end
        end
    end
    local cols, halos = {}, {}
    cols.halos = halos
    local floor = math.floor
    local last, last_halo
    for X = lo, hi - 1 do
        -- The uppermost and the lowest book with a spine here (recs run
        -- bottom first).
        local spine_top, spine_low
        for j = 1, #recs do
            local b = recs[j]
            if X >= b.sl and X < b.sr then
                spine_low = spine_low or b
                spine_top = b
            end
        end
        -- The column: the highest drawn of the books from that spine down
        -- (an upper one where two are as high), then each book above whose
        -- drawing comes down onto it (an end face that meets it). An end
        -- face that does not, or one with no spine under it, is drawn in
        -- the air: no column, the halo over it alone.
        local h, top, float_h
        if spine_top then
            for j = 1, #recs do
                local b = recs[j]
                if b.k > spine_top.k then break end
                if X >= b.x0 and X < b.x1 then
                    local bh = _drawnAt(b, X)
                    if bh and (not h or bh >= h - 1e-9) then h, top = bh, b end
                end
            end
        end
        for j = 1, #recs do
            local b = recs[j]
            if (not spine_top or b.k > spine_top.k) and X >= b.x0 and X < b.x1 then
                local bh, blo = _drawnAt(b, X)
                if bh then
                    if h and blo <= h + 0.5 then
                        if bh >= h - 1e-9 then h, top = bh, b end
                    elseif not float_h or bh > float_h then
                        float_h = bh
                    end
                end
            end
        end
        if h then
            local ch = floor(h + 1e-6)
            -- Raised only over where the left out book lay under them: an
            -- overhang past it runs down to the shelf as it always does.
            local foot = (gone and spine_low.k > without and X >= gone.sl and X < gone.sr)
                         and gone.top or 0
            if last and last.h == ch and last.top == top.k and last.foot == foot
                    and last.spine == spine_top.k and last.x + last.w == x + X then
                last.w = last.w + 1
            else
                last = { x = x + X, w = 1, h = ch, foot = foot, top = top.k, spine = spine_top.k,
                         raised = foot > 0 or nil, posed = top.tok }
                cols[#cols + 1] = last
            end
        else
            last = nil
        end
        if float_h and (not h or float_h > h) then
            local fh_ = floor(float_h + 1e-6)
            if last_halo and last_halo.h == fh_ and last_halo.x + last_halo.w == x + X then
                last_halo.w = last_halo.w + 1
            else
                last_halo = { x = x + X, w = 1, h = fh_ }
                halos[#halos + 1] = last_halo
            end
        else
            last_halo = nil
        end
    end
    -- A posed book's pivot end: its cover's end runs back from the pivot
    -- corner to the back corner (turnPose's p - D sin), a slant the
    -- columns draw in steps.
    for ci = 1, #cols do
        local c = cols[ci]
        local b = c.posed and by_index[c.top]
        local P = b and b.P
        if P and P.s ~= 0 then
            local corner = x + b.at + P.p - P.D * P.s
            local right = P.s > 0
            local nb = right and cols[ci + 1] or cols[ci - 1]
            local outer = not (nb and nb.posed == c.posed
                and (right and nb.x == c.x + c.w or (not right and nb.x + nb.w == c.x)))
            local edge = right and (c.x + c.w) or c.x
            if outer and ((right and edge > corner + 0.5) or (not right and edge < corner - 0.5)) then
                local stairs, k, prev = {}, ci, nil
                while true do
                    local s_ = cols[k]
                    if prev and (s_.posed ~= c.posed or s_.h <= prev.h) then break end
                    if prev and (right and s_.x + s_.w ~= prev.x or (not right and s_.x ~= prev.x + prev.w)) then break end
                    stairs[#stairs + 1] = { h = s_.h, d = (right and (s_.x + s_.w) or s_.x) - edge }
                    -- The column the back corner stands in is the last.
                    if (right and s_.x <= corner) or (not right and s_.x + s_.w >= corner) then break end
                    prev = s_
                    k = right and (k - 1) or (k + 1)
                    if not cols[k] then break end
                end
                if #stairs >= 2 then
                    local top_h = stairs[#stairs].h
                    if right then
                        c.stairs_r, c.right_h, c.left_h = stairs, top_h, c.h
                    else
                        c.stairs_l, c.left_h, c.right_h = stairs, top_h, c.h
                    end
                    for m = 0, #stairs - 2 do
                        cols[right and (ci - m) or (ci + m)].slant = true
                    end
                end
            end
        end
    end
    return cols
end

-- shadowColumns(stack, x, foot_h, without, spans) -> cols: the stack's
-- outline as the row's recess columns ({ x, w, h, foot = 0, top }, the shape
-- series_boxes.shadowColumns gives), its books centered on the longest one
-- at x. The skyline: wherever a shorter book sits on a longer one the step
-- is a column of its own, as high as the top of the uppermost book there
-- plus that book's own top face (the corner the eye sees), so the shadow
-- masks put a wedge at each step's own corner. top is that uppermost book
-- (its index, bottom first): steps under different books stay apart even
-- at one height, so a turned book moves only its own (the stack widget's
-- _syncRecess). The columns do not overlap and span the stack's width.
-- foot_h (px, optional): a band the books stand on, as wide as the stack,
-- counted into every column (nil: none).
-- without (optional): a book left out (a turned one, which casts nothing),
-- the others where they lie: no column where none of them is, and where the
-- lowest of them lies over it, foot is how far over the stack's foot the
-- left out book's top was (and raised is set): the shelf under it is as it
-- is where no book lies. Past the left out book's ends (a book above
-- overhanging it) the column runs down as it does with every book in.
-- spans (optional, FlatStack.posedSpans, from the left of the same frame
-- as x): books drawn posed, their columns following what is drawn
-- (posedColumns) and the halo over an end face no column stands under in
-- cols.halos.
function FlatStack.shadowColumns(stack, x, foot_h, without, spans)
    if spans then return posedColumns(stack, x, foot_h, without, spans) end
    local lengths, thick = stack.lengths or {}, stack.thick or {}
    local n = #lengths
    local w = stackWidth(stack)
    if n == 0 or w <= 0 then return {} end
    -- Each book's span (from the stack's left) and the height of its face's
    -- far edge.
    local spans, edges, base = {}, { [0] = true, [w] = true }, foot_h or 0
    for i = 1, n do
        local l = math.floor((w - lengths[i]) / 2)
        local under = base
        base = base + thick[i]
        spans[i] = { l, l + lengths[i], base + faceHeight(stack, i), under }
        edges[l], edges[l + lengths[i]] = true, true
    end
    local xs = {}
    for e in pairs(edges) do xs[#xs + 1] = e end
    table.sort(xs)
    local cols = {}
    for k = 1, #xs - 1 do
        local a, b = xs[k], xs[k + 1]
        -- The uppermost book over this stretch: the ones under it are hidden
        -- there, faces and all.
        local h, top, low = 0, nil, nil
        for i = n, 1, -1 do
            local s = spans[i]
            if i ~= without and s[1] <= a and s[2] >= b then
                if not top then h, top = s[3], i end
                low = i
            end
        end
        -- Raised only over where the left out book lay under them: an
        -- overhang past it runs down to the shelf as it always does.
        local g = without and spans[without]
        local foot = (g and low and low > without and g[1] <= a and g[2] >= b)
                     and g[4] + thick[without] or 0
        local last = cols[#cols]
        if without and not top then
            -- No book here but the left out one: no column.
            last = nil
        elseif last and last.h == h and last.top == top and (last.foot or 0) == foot
                and last.x + last.w == x + a then
            last.w = last.w + (b - a)
        else
            cols[#cols + 1] = { x = x + a, w = b - a, h = h, foot = foot, top = top,
                                raised = foot > 0 or nil }
        end
    end
    return cols
end

-- _pocketBefore(a, b): pockets' order, bottom book first, left to right.
local function _pocketBefore(a, b)
    if a.i ~= b.i then return a.i < b.i end
    return a.x < b.x
end

-- pockets(stack, w, drawn, spans) -> { { i, x, w, left } ... }: the open
-- wall a pile leaves beside a shorter book that has a longer one over it.
-- The row's recess cuts its shadow out of the pile's whole skyline
-- (shadowColumns, a column per step, from the foot up to the uppermost book
-- there), and a column steps only where a book ends; under the overhang the
-- book below stops short, so those rows hold neither a book nor the
-- recess's shading and showed the bare wall, a bright strip down the pile's
-- side (2 px where the lengths differ by 4), and a painted spine a pixel or
-- two short of its length leaves the same at its own ends. x is from the
-- stack's left, as bookSpans gives it, w the pocket's width, left set for
-- the one before the book; i is the shorter book, one pocket for each end
-- of it, bottom book first, left end before right.
-- spans (optional, FlatStack.posedSpans): books drawn posed, the columns
-- theirs (posedColumns) and each pocket flush to the shorter book's spine
-- as drawn (its end face, which rises off it, stands over the pocket).
-- cols, cols_x0 (optional, with spans): those columns already worked out
-- (shadowColumns over the same spans, no book left out) with the stack's
-- left at cols_x0, read in place of working them out again.
function FlatStack.pockets(stack, w, drawn, spans, cols, cols_x0)
    local sp_of = spans or FlatStack.bookSpans(stack, w, drawn)
    w = w or stackWidth(stack)
    local out = {}
    -- What the recess cut out over book i: the columns topped by a book from
    -- i up (shadowColumns, by the lengths, not the painted widths), centered
    -- in w as bookSpans centers.
    local x0 = 0
    if spans and cols then
        x0 = cols_x0 or 0
    elseif spans then
        cols = FlatStack.shadowColumns(stack, 0, nil, nil, spans)
    else
        cols = FlatStack.shadowColumns(stack, math.floor((w - stackWidth(stack)) / 2))
    end
    -- Posed, a pocket is where a book above it has its spine (an overhang:
    -- the column's spine), whatever shows highest there; a book's own
    -- columns stand over its spine and its end faces that meet the books
    -- under it, never over open wall.
    local lo, hi
    for i = #sp_of, 1, -1 do
        for _, c in ipairs(cols) do
            local by = spans and c.spine or c.top
            if by and by >= i + (spans and 1 or 0) then
                local cx = c.x - x0
                lo = lo and math.min(lo, cx) or cx
                hi = hi and math.max(hi, cx + c.w) or (cx + c.w)
            end
        end
        local l, r = spineOf(sp_of[i])
        if lo and lo < l then out[#out + 1] = { i = i, x = lo, w = l - lo, left = true } end
        if hi and hi > r then
            out[#out + 1] = { i = i, x = r, w = hi - r }
        end
    end
    table.sort(out, _pocketBefore)
    return out
end

-- entryBooks(en) -> n: how many books a plan entry stands for on the page
-- counter: a loose stack's books, else one (a series box counts once, as
-- BookshelfWidget:_spineUpdateBookCounts counts it).
function FlatStack.entryBooks(en)
    local st = en and en.stack
    return (st and st.books and #st.books > 0) and #st.books or 1
end

-- booksIn(entries, n) -> how many books the first n plan entries stand for: a
-- page that starts n spines into a series has that many of its books behind
-- it, and a spine there may be a whole stack.
function FlatStack.booksIn(entries, n)
    local books = 0
    for i = 1, math.min(tonumber(n) or 0, #entries) do
        books = books + FlatStack.entryBooks(entries[i])
    end
    return books
end

-- entryRecords(en) -> { book ... }: the book records a plan entry shows, a
-- loose stack's bottom first (shelf order), else its own one.
function FlatStack.entryRecords(en)
    local st = en and en.stack
    local out = {}
    if st and st.books then
        for _, be in ipairs(st.books) do
            if be.book then out[#out + 1] = be.book end
        end
    elseif en and en.book then
        out[1] = en.book
    end
    return out
end

return FlatStack
