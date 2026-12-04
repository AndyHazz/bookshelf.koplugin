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
-- a lower book's face can rise past the top one's (FlatStack.peak). A flat
-- box set's members pile through here too (series_boxes.flatGeometry).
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
-- face, if that is higher. What shape gives and what fold and a flat box's
-- cap hold under the limit.
function FlatStack.peak(h, sum_t, e)
    return math.max(h or 0, sum_t + e.w + FlatStack.faceOf(e))
end

-- One stack entry from a run of flat entries, bottom first.
local function build(run, gap)
    local stack, w, h = FlatStack.shape(run)
    local first, top = run[1], run[#run]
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
        item_idx_last = top.item_idx,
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
            -- The stack's height if this book went on top (FlatStack.peak:
            -- the books so far, this one and its face, or a lower face
            -- that rises higher).
            local h = FlatStack.peak(run_h, run_t, e)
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

-- turnPose(L, t, D, deg) -> pose: the book's faces turned by deg, in px from
-- its unturned spine's top left corner (X right, Y down):
--   pose.X0          the spine's left edge, turned (L (1 - cos))
--   pose.xl          the page block's back edge (X0 - D sin), the leftmost
--   pose.dx          how far the whole pose is moved right (fitPose; 0)
--   pose.dy          how far it is moved down, slid toward the viewer (0)
--   pose.drop(xc)    how far spine column xc (0..L) is drawn down
--   pose.frontAt(X)  the spine's rows at X: top, or nil
--   pose.endTop(z)   the page block's top edge at depth z (its X: X0 - z sin)
--   pose.topAt(X)    the highest row the book shows at X (its skyline), nil
--                    off it
--   pose.bottomAt(X) the lowest
--   pose.contains(X, Y) true on any of its faces
--   pose.coverAt(X, Y) -> xc, z on the cover (nil off it)
-- All linear: the painter maps each face a column (or row) of pixels at a
-- time (lib/bookshelf_flat_stack_widget).
function FlatStack.turnPose(L, t, D, deg)
    local th = math.rad(deg or FlatStack.TURN_DEG)
    local c, s, v = math.cos(th), math.sin(th), SpineLayout.VIEW_SIN
    local P = { L = L, t = t, D = D, c = c, s = s, v = v, deg = deg, dx = 0, dy = 0 }
    P.X0 = L * (1 - c)
    P.xl = P.X0 - D * s
    function P.drop(xc) return (L - xc) * s * v end
    function P.endTop(z) return L * s * v - z * c * v end
    function P.frontAt(X)
        if X < P.X0 or X >= L then return nil end
        return P.drop((X - P.X0) / c)
    end
    function P.coverAt(X, Y)
        -- X = X0 + xc cos - z sin; Y = (L - xc) sin v - z cos v
        local dx, dy = X - P.X0, Y - L * s * v
        local xc = dx * c - s * dy / v
        local z = -(c * dy + s * v * dx) / v
        if xc < 0 or xc >= L or z < 0 or z >= D then return nil end
        return xc, z
    end
    function P.topAt(X)
        if X < P.xl or X >= L then return nil end
        -- The cover's highest point here: the furthest back it reaches.
        local zhi = math.min(D, (L - X) / s)
        local zlo = math.max(0, (P.X0 - X) / s)
        if zhi >= zlo then
            local xc = (X - P.X0 + zhi * s) / c
            return (L - xc) * s * v - zhi * c * v
        end
        return P.frontAt(X)
    end
    function P.bottomAt(X)
        if X < P.xl or X >= L then return nil end
        if X >= P.X0 then return P.frontAt(X) + t end
        return P.endTop((P.X0 - X) / s) + t
    end
    function P.contains(X, Y)
        local f = P.frontAt(X)
        if f and Y >= f and Y < f + t then return true end
        if X >= P.xl and X < P.X0 then
            local top = P.endTop((P.X0 - X) / s)
            if Y >= top and Y < top + t then return true end
        end
        return P.coverAt(X, Y) ~= nil
    end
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
function FlatStack.fitPose(L, t, D, deg, x, w, room_left, room_right)
    local lo = room_left and -room_left or -math.huge
    local hi = room_right and (w + room_right) or math.huge
    local function fit(a)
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
    local a = deg
    while a > 0 do
        local P = fit(a)
        if P then return P end
        a = a - 0.5
    end
    local P = FlatStack.turnPose(L, t, D, 0)
    P.dx = 0
    return P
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
                if pose.contains(x - sp.x - (pose.dx or 0), y - top[i] - (pose.dy or 0)) then return i end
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

-- shadowColumns(stack, x, foot_h) -> cols: the stack's outline as the
-- row's recess columns ({ x, w, h, foot = 0, top }, the shape
-- series_boxes.shadowColumns gives), its books centered on the longest one
-- at x. The skyline: wherever a shorter book sits on a longer one the step
-- is a column of its own, as high as the top of the uppermost book there
-- plus that book's own top face (the corner the eye sees), so the shadow
-- masks put a wedge at each step's own corner. top is that uppermost book
-- (its index, bottom first): steps under different books stay apart even
-- at one height, so a turned book moves only its own (the stack widget's
-- _syncRecess). The columns do not overlap and span the stack's width.
-- foot_h (px, optional): a band the books stand on, as wide as the stack (a
-- flat box set's name band), counted into every column.
-- without (optional): a book left out (a turned one, which casts nothing),
-- the others where they lie: no column where none of them is, and where the
-- lowest of them lies on it, foot is how far over the stack's foot that
-- lowest one lies (and raised is set): the shelf under it is as it is
-- where no book lies.
function FlatStack.shadowColumns(stack, x, foot_h, without)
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
        local foot = (without and low and spans[low][4] > (foot_h or 0)) and spans[low][4] or 0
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

-- pockets(stack, w, drawn) -> { { i, x, w } ... }: the open wall a pile
-- leaves beside a shorter book that has a longer one over it. The row's
-- recess cuts its shadow out of the pile's whole skyline (shadowColumns, a
-- column per step, from the foot up to the uppermost book there), and a
-- column steps only where a book ends; under the overhang the book below
-- stops short, so those rows hold neither a book nor the recess's shading
-- and showed the bare wall, a bright strip down the pile's side (2 px where
-- the lengths differ by 4), and a painted spine a pixel or two short of its
-- length leaves the same at its own ends. x is from the stack's left, as bookSpans gives
-- it, w the pocket's width; i is the shorter book, one pocket for each end
-- of it, bottom book first, left end before right.
function FlatStack.pockets(stack, w, drawn)
    local spans = FlatStack.bookSpans(stack, w, drawn)
    w = w or stackWidth(stack)
    local out = {}
    -- What the recess cut out over book i: the columns topped by a book from
    -- i up (shadowColumns, by the lengths, not the painted widths), centered
    -- in w as bookSpans centers.
    local cols = FlatStack.shadowColumns(stack, math.floor((w - stackWidth(stack)) / 2))
    local lo, hi
    for i = #spans, 1, -1 do
        for _, c in ipairs(cols) do
            if c.top and c.top >= i then
                lo = lo and math.min(lo, c.x) or c.x
                hi = hi and math.max(hi, c.x + c.w) or (c.x + c.w)
            end
        end
        local s = spans[i]
        if lo < s.x then out[#out + 1] = { i = i, x = lo, w = s.x - lo } end
        if hi > s.x + s.w then
            out[#out + 1] = { i = i, x = s.x + s.w, w = hi - (s.x + s.w) }
        end
    end
    table.sort(out, function(a, b)
        if a.i ~= b.i then return a.i < b.i end
        return a.x < b.x
    end)
    return out
end

-- entryBooks(en) -> n: how many books a plan entry stands for on the page
-- counter: a loose stack's books, else one (a box set counts once, as
-- BookshelfWidget:_spineUpdateBookCounts counts it).
function FlatStack.entryBooks(en)
    local st = en and en.stack
    return (st and st.books and #st.books > 0) and #st.books or 1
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
