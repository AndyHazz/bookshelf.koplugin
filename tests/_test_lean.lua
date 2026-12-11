-- tests/_test_lean.lua
-- lib/bookshelf_lean.lua: the Untidy shelf's leaning books. Which books wish
-- to lean (a hash of the path), how much room a lean takes (real contact
-- geometry), which wishes the shelf order lets stand, and the rotated paint.
--
-- The paint runs for real against a pure-Lua stand-in for ffi/blitbuffer
-- (below), so the tests can look at the pixels it leaves: the rotation is
-- about the pivot corner, keeps the book's area, leaves the ground alone
-- outside the book, and its soft edges mix the book with whatever is behind
-- it, on any ground.
--
-- Usage (from plugin root): lua tests/_test_lean.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

-- ── A pure-Lua blitbuffer ──────────────────────────────────────────────────
-- Enough of ffi/blitbuffer to run Lean.paint, behaving as KOReader's blitter
-- does (checked against /usr/lib/koreader's). A buffer is bytes: a 0-based
-- table (bb.data) with a stride in bytes, so BB.new(w, h, TYPE_BB8,
-- other.data, other.stride) is a grey view over another buffer's bytes, as
-- with the real one. With getUseCBB() true it follows the C blitter:
-- blitFrom copies, and a copy into grey+alpha from plain grey keeps the
-- target's alpha; addblitFrom mixes the colour bytes by intensity (truncated
-- to a byte, rounded as DIV255), keeps the target's alpha, and refuses two
-- buffer types; alphablitFrom mixes the source over the target by the
-- source's alpha and keeps the target's alpha. setUseCBB(false) sends the
-- module down its Lua branches (as a platform without the C blitter would).
-- getPixelP(x, y)[k] reads and writes a pixel by the real structs' field
-- names (a, alpha / r, g, b, alpha). Pixel-at-a-time calls are counted in
-- Fake.pixel_calls.
local Fake = { TYPE_BB8 = 1, TYPE_BB8A = 2, TYPE_BBRGB16 = 3, TYPE_BBRGB24 = 4, TYPE_BBRGB32 = 5,
               pixel_calls = 0 }
local BPP = { [1] = 1, [2] = 2, [5] = 4 }
local use_cbb = true
function Fake:getUseCBB() return use_cbb end
function Fake:setUseCBB(v) use_cbb = v and true or false end

local Color = {}
Color.__index = Color
local function grey(c)
    if c.r then return math.floor(0.299 * c.r + 0.587 * c.g + 0.114 * c.b + 0.5) end
    return c.a
end
function Fake.Color8(v) return setmetatable({ a = v }, Color) end
function Fake.Color8A(v, al) return setmetatable({ a = v, alpha = al }, Color) end
function Fake.ColorRGB32(r, g, b, al) return setmetatable({ r = r, g = g, b = b, alpha = al }, Color) end
Fake.COLOR_WHITE = Fake.Color8(255)
local function hasAlpha(ty) return ty == Fake.TYPE_BB8A or ty == Fake.TYPE_BBRGB32 end
local function round(v) return math.floor(v + 0.5) end
local function div255(v) return math.floor(v / 255 + 0.5) end

local BBm = {}
BBm.__index = BBm
function Fake.new(w, h, ty, data, stride)
    local bpp = BPP[ty]
    stride = stride or w * bpp
    if not data then
        data = {}
        for i = 0, stride * h - 1 do data[i] = 0 end
    end
    return setmetatable({ w = w, h = h, ty = ty, bpp = bpp, data = data, stride = stride, ox = 0, oy = 0,
                          root = { calls = {}, freed = false } }, BBm)
end
function BBm:getWidth() return self.w end
function BBm:getHeight() return self.h end
function BBm:getType() return self.ty end
function BBm:isRGB() return self.ty >= Fake.TYPE_BBRGB16 end
function BBm:getInverse() return 0 end
function BBm:getRotation() return 0 end
function BBm:free() self.root.freed = true end
function BBm:viewport(x, y, w, h)
    return setmetatable({ w = w, h = h, ty = self.ty, bpp = self.bpp, data = self.data, stride = self.stride,
                          ox = self.ox + x, oy = self.oy + y, root = self.root }, BBm)
end
function BBm:note(op, x, y, w, h)
    local c = self.root.calls
    c[#c + 1] = { op = op, x = x, y = y, w = w, h = h }
end
function BBm:off(x, y)
    if x < 0 or y < 0 or x >= self.w or y >= self.h then return nil end
    return (self.oy + y) * self.stride + (self.ox + x) * self.bpp
end
-- The pixel at x, y as { a | r, g, b, alpha }, uncounted (for the tests).
function BBm:read(x, y)
    local o, d = self:off(x, y), self.data
    if self.ty == Fake.TYPE_BBRGB32 then return { r = d[o], g = d[o + 1], b = d[o + 2], alpha = d[o + 3] } end
    if self.ty == Fake.TYPE_BB8A then return { a = d[o], alpha = d[o + 1] } end
    return { a = d[o] }
end
local FIELD = { [1] = { a = 0 }, [2] = { a = 0, alpha = 1 }, [5] = { r = 0, g = 1, b = 2, alpha = 3 } }
local function proxy(bb, o)
    local f = FIELD[bb.ty]
    return setmetatable({}, {
        __index = function(_, k) local i = f[k]; return i and bb.data[o + i] end,
        __newindex = function(_, k, v) local i = assert(f[k], "no field " .. k); bb.data[o + i] = v end,
    })
end
-- The pixel at x, y, read and written by field name, uncounted (for the tests).
function BBm:at(x, y)
    local o = self:off(x, y)
    return o and proxy(self, o)
end
function BBm:getPixelP(x, y)
    Fake.pixel_calls = Fake.pixel_calls + 1
    self:note("getPixelP", x, y, 1, 1)
    assert(self:off(x, y), "getPixelP off the buffer")
    -- A pointer to the pixel: [k] is the pixel k further along its row.
    return setmetatable({}, { __index = function(_, k)
        return proxy(self, assert(self:off(x + k, y), "getPixelP pointer read off its row"))
    end })
end
function BBm:getPixel(x, y)
    Fake.pixel_calls = Fake.pixel_calls + 1
    return setmetatable(self:read(x, y), Color)
end
local function write(bb, o, c)
    local d = bb.data
    if bb.ty == Fake.TYPE_BBRGB32 then
        if c.r then d[o], d[o + 1], d[o + 2] = c.r, c.g, c.b else d[o], d[o + 1], d[o + 2] = c.a, c.a, c.a end
        d[o + 3] = c.alpha or 255
    elseif bb.ty == Fake.TYPE_BB8A then
        d[o], d[o + 1] = grey(c), c.alpha or 255
    else
        d[o] = grey(c)
    end
end
function BBm:setPixel(x, y, c)
    Fake.pixel_calls = Fake.pixel_calls + 1
    self:note("setPixel", x, y, 1, 1)
    write(self, assert(self:off(x, y), "setPixel off the buffer"), c)
end
function BBm:paintRect(x, y, w, h, c)
    self:note("paintRect", x, y, w, h)
    for j = y, y + h - 1 do
        for i = x, x + w - 1 do
            local o = self:off(i, j)
            if o then write(self, o, c) end
        end
    end
end
function BBm:fill(c) self:paintRect(0, 0, self.w, self.h, c) end
-- Clipped as BB.checkBounds clips.
local function clip(d, s, dx, dy, sx, sy, w, h)
    if dx < 0 then w = w + dx; sx = sx - dx; dx = 0 end
    if sx < 0 then w = w + sx; dx = dx - sx; sx = 0 end
    if dy < 0 then h = h + dy; sy = sy - dy; dy = 0 end
    if sy < 0 then h = h + sy; dy = dy - sy; sy = 0 end
    w = math.min(w, d.w - dx, s.w - sx)
    h = math.min(h, d.h - dy, s.h - sy)
    return dx, dy, sx, sy, w, h
end
function BBm:blitFrom(src, dx, dy, sx, sy, w, h)
    self:note("blitFrom", dx, dy, w, h)
    dx, dy, sx, sy, w, h = clip(self, src, dx, dy, sx, sy, w, h)
    local dd, sd, dty, sty = self.data, src.data, self.ty, src.ty
    for j = 0, h - 1 do
        for i = 0, w - 1 do
            local so, o = src:off(sx + i, sy + j), self:off(dx + i, dy + j)
            if dty == sty then
                for k = 0, self.bpp - 1 do dd[o + k] = sd[so + k] end
            elseif dty == Fake.TYPE_BB8A and sty == Fake.TYPE_BB8 then
                dd[o] = sd[so]                                   -- grey; alpha kept
            elseif dty == Fake.TYPE_BBRGB32 and sty == Fake.TYPE_BB8 then
                dd[o], dd[o + 1], dd[o + 2], dd[o + 3] = sd[so], sd[so], sd[so], 255
            else
                write(self, o, src:read(sx + i, sy + j))
            end
        end
    end
end
function BBm:addblitFrom(src, dx, dy, sx, sy, w, h, intensity)
    self:note("addblitFrom", dx, dy, w, h)
    assert(self.ty == src.ty, "addblitFrom: incompatible bb")
    local al = math.floor(intensity * 255)
    dx, dy, sx, sy, w, h = clip(self, src, dx, dy, sx, sy, w, h)
    -- The colour bytes only: grey's one, RGB's three; alpha is kept.
    local nc = (self.ty == Fake.TYPE_BBRGB32) and 3 or 1
    local dd, sd = self.data, src.data
    for j = 0, h - 1 do
        for i = 0, w - 1 do
            local so, o = src:off(sx + i, sy + j), self:off(dx + i, dy + j)
            for k = 0, nc - 1 do dd[o + k] = div255(dd[o + k] * (255 - al) + sd[so + k] * al) end
        end
    end
end
function BBm:alphablitFrom(src, dx, dy, sx, sy, w, h)
    self:note("alphablitFrom", dx, dy, w, h)
    dx, dy, sx, sy, w, h = clip(self, src, dx, dy, sx, sy, w, h)
    local dd, dty = self.data, self.ty
    for j = 0, h - 1 do
        for i = 0, w - 1 do
            local s, o = src:read(sx + i, sy + j), self:off(dx + i, dy + j)
            local sa = s.alpha or 255
            if dty == Fake.TYPE_BBRGB32 then
                local r, g, b = s.r or s.a, s.g or s.a, s.b or s.a
                dd[o] = div255(dd[o] * (255 - sa) + r * sa)
                dd[o + 1] = div255(dd[o + 1] * (255 - sa) + g * sa)
                dd[o + 2] = div255(dd[o + 2] * (255 - sa) + b * sa)
            elseif dty == Fake.TYPE_BB8A and sa == 255 and src.ty == Fake.TYPE_BB8A then
                dd[o], dd[o + 1] = s.a, 255
            elseif sa > 0 then
                dd[o] = div255(dd[o] * (255 - sa) + grey(s) * sa)
            end
        end
    end
end
package.loaded["ffi/blitbuffer"] = Fake

local Lean = require("lib/bookshelf_lean")

-- ── pick ───────────────────────────────────────────────────────────────────

t.test("pick is stable and spread", function()
    local leans, left, right = 0, 0, 0
    local N = 3000
    for i = 1, N do
        local fp = "/mnt/us/books/Author " .. (i % 97) .. "/Title " .. i .. ".epub"
        local d = Lean.pick(fp)
        eq(Lean.pick(fp), d, "same path, same wish")
        if d then
            leans = leans + 1
            if d < 0 then left = left + 1 else right = right + 1 end
            local m = math.abs(d)
            assert(m >= Lean.MIN_DEG and m <= Lean.MAX_DEG, "magnitude out of range: " .. m)
        end
    end
    local share = leans / N
    assert(share >= 0.28 and share <= 0.39, "share wishing to lean: " .. share)
    assert(left > N / 10 and right > N / 10, ("both sides: %d left, %d right"):format(left, right))
    eq(Lean.pick(nil), nil)
    eq(Lean.pick(42), nil)
    eq(Lean.ONE_IN, 3)
    eq(Lean.MIN_DEG, 1.5)
    eq(Lean.MAX_DEG, 3.5)
    eq(Lean.BRIDGE_MIN_DEG, 0.8)
end)

-- ── contact ────────────────────────────────────────────────────────────────

local function near(got, want, tol, msg)
    assert(got and math.abs(got - want) <= tol,
        (msg or "not near") .. ": got " .. tostring(got) .. ", want " .. want)
end

t.test("pickEnd: every book that wishes still does, and more of the rest", function()
    local n, base, ends = 3000, 0, 0
    for i = 1, n do
        local fp = string.format("/lib/Author %d/Book %d.epub", i % 97, i)
        local w, e = Lean.pick(fp), Lean.pickEnd(fp)
        eq(Lean.pickEnd(fp), e, "pickEnd is not stable")
        if w then
            base = base + 1
            eq(e, math.abs(w), "a book that wishes wishes otherwise at an end")
        end
        if e then
            ends = ends + 1
            assert(e >= Lean.MIN_DEG and e <= Lean.MAX_DEG, "an end lean out of range")
        end
    end
    local want = 1 / Lean.ONE_IN + (1 - 1 / Lean.ONE_IN) / Lean.END_ONE_IN
    assert(math.abs(ends / n - want) < 0.04, string.format("end share %.3f, want about %.3f", ends / n, want))
    assert(ends > base * 1.5, "an end is hardly likelier to lean")
    eq(Lean.pickEnd(nil), nil); eq(Lean.pickEnd(7), nil)
end)

t.test("onto: resolve's one lean, for a book and the neighbour it rests on", function()
    local seq = { { fp = "/a", w = 30, h = 240, kind = "spine", gap_before = 0 },
                  { fp = "/b", w = 30, h = 240, kind = "spine", gap_before = 0 } }
    local l = Lean.onto(seq, 1, 2, 1.5)
    assert(l and l.support == 2 and l.deg > 0 and l.gap == math.floor(Lean.gap(240, 240, 1.5) + 0.5))
    l = Lean.onto(seq, 2, 1, -1.5)
    assert(l and l.support == 1 and l.deg < 0)
    seq[2].kind = "flat"
    eq(Lean.onto(seq, 1, 2, 1.5), nil, "leans onto a stack")
end)

t.test("gap: the top corner meets a taller support, a shorter one is rested on", function()
    near(Lean.gap(545, 600, 1.5), 545 * math.sin(math.rad(1.5)), 0.01, "taller support")
    near(Lean.gap(545, 300, -1.5), 300 * math.tan(math.rad(1.5)), 0.01, "shorter support, left")
    -- One contact hands over to the other without a jump.
    local a = math.rad(2)
    local edge = 545 * math.cos(a)
    near(Lean.gap(545, edge + 1e-6, 2), Lean.gap(545, edge - 1e-6, 2), 1e-4, "continuous")
end)

t.test("solveDeg finds the angle for a gap, within the allowed range only", function()
    near(Lean.solveDeg(Lean.gap(545, 600, 1.2), 545, 600), 1.2, 0.001, "taller support")
    near(Lean.solveDeg(Lean.gap(545, 300, 1.7), 545, 300), 1.7, 0.001, "shorter support")
    eq(Lean.solveDeg(60, 545, 600), nil, "too wide")
    eq(Lean.solveDeg(2, 545, 600), nil, "too narrow")
    eq(Lean.solveDeg(0, 545, 600), nil, "no gap")
end)

-- ── resolve ────────────────────────────────────────────────────────────────

-- Shelf entries; wishes are set per path by overriding Lean.pick, which
-- resolve asks through the module table for exactly this reason (and for the
-- rig, which forces wishes the same way).
local function spine(fp, h, w) return { fp = fp, w = w or 30, h = h or 545, kind = "spine" } end
local function entry(kind, fp, h, w) return { fp = fp, w = w or 30, h = h or 545, kind = kind } end
local function withWishes(wishes, fn)
    local real = Lean.pick
    Lean.pick = function(fp) return wishes[fp] end
    local ok, err = pcall(fn)
    Lean.pick = real
    if not ok then error(err, 0) end
end

t.test("resolve, one at a time", function()
    withWishes({ A = 1.5, C = -1.5 }, function()
        local l = Lean.resolve({ spine("A"), spine("B"), spine("C") })
        assert(l[1] and l[1].support == 2 and l[1].deg > 0, "A leans right onto B")
        assert(l[3] and l[3].support == 2 and l[3].deg < 0, "C leans left onto B")
        eq(l[2], nil, "B holds both")
        eq(l[1].bridged, false)
        near(l[1].gap, Lean.gap(545, 545, 1.5), 0.5, "A's room")
        eq(l[1].gap, math.floor(l[1].gap), "whole pixels of room")
    end)
    withWishes({ A = 1.5, B = -1.5 }, function()
        local l = Lean.resolve({ spine("A"), spine("B") })
        assert(l[1] and l[1].support == 2, "the earlier wins")
        eq(l[2], nil, "B stands: it holds A")
    end)
    withWishes({ A = 1.5, B = 1.5 }, function()
        local l = Lean.resolve({ spine("A"), spine("B"), spine("C") })
        assert(l[2] and l[2].support == 3, "B leans onto C")
        eq(l[1], nil, "A stands: its support leans")
    end)
    withWishes({ B = -1.5, C = -1.5 }, function()
        local l = Lean.resolve({ spine("A"), spine("B"), spine("C") })
        assert(l[2] and l[2].support == 1, "B leans onto A")
        eq(l[3], nil, "C stands: its support leans")
    end)
end)

t.test("resolve, something to lean on", function()
    withWishes({ A = 1.5 }, function()
        eq(Lean.resolve({ spine("A"), entry("flat", "F") })[1], nil, "not onto a lay-flat stack")
        eq(Lean.resolve({ spine("A"), entry("ornament") })[1], nil, "not onto an ornament")
        eq(Lean.resolve({ spine("A"), entry("box", "X") })[1], nil, "not onto a series box")
        eq(Lean.resolve({ spine("A"), entry("group", "G") })[1], nil, "not onto a group")
        eq(Lean.resolve({ spine("A") })[1], nil, "not outward at the end")
        local l = Lean.resolve({ spine("A"), entry("face", "F", 500, 340) })
        assert(l[1] and l[1].support == 2, "onto a face-out")
    end)
    withWishes({ A = -1.5 }, function()
        eq(Lean.resolve({ spine("A"), spine("B") })[1], nil, "not outward at the start")
    end)
    withWishes({ F = 1.5, X = 1.5, G = 1.5, L = 1.5 }, function()
        for _, kind in ipairs({ "face", "flat", "box", "group" }) do
            local fp = ({ face = "F", flat = "L", box = "X", group = "G" })[kind]
            eq(Lean.resolve({ entry(kind, fp), spine("B") })[1], nil, kind .. " never leans")
        end
    end)
end)

t.test("resolve, shorter support", function()
    withWishes({ A = 2.0 }, function()
        -- Rests on the top corner of a much shorter book and would tip past it.
        eq(Lean.resolve({ spine("A", 545), spine("B", 100, 12) })[1], nil, "top passes the far edge")
        -- A little shorter: rests on its corner, its top stays over the book.
        local l = Lean.resolve({ spine("A", 545), spine("B", 500, 30) })
        assert(l[1], "rests on a slightly shorter book")
        near(l[1].gap, 500 * math.tan(math.rad(2)), 0.5, "room from the support's corner")
    end)
end)

t.test("resolve, existing gap", function()
    withWishes({ A = 2.0 }, function()
        local B = spine("B"); B.gap_before = 15
        local l = Lean.resolve({ spine("A"), B })
        assert(l[1], "bridges the gap")
        eq(l[1].bridged, true)
        eq(l[1].gap, 0, "adds no room")
        near(l[1].deg, Lean.solveDeg(15, 545, 545), 1e-9, "the angle that spans the gap")
        B.gap_before = 40
        eq(Lean.resolve({ spine("A"), B })[1], nil, "too wide to bridge")
        B.gap_before = 3
        eq(Lean.resolve({ spine("A"), B })[1], nil, "too narrow to bridge")
    end)
    withWishes({ B = -2.0 }, function()
        local B = spine("B"); B.gap_before = 15
        local l = Lean.resolve({ spine("A"), B })
        assert(l[2] and l[2].bridged and l[2].support == 1 and l[2].deg < 0, "bridges to its left")
    end)
    withWishes({ A = 0.8 }, function()
        eq(Lean.resolve({ spine("A", 30), spine("B", 30) })[1], nil, "under a pixel of room")
    end)
    -- A gap on the far side (A starts a group) is not the one it leans across.
    withWishes({ A = 1.5 }, function()
        local A = spine("A"); A.gap_before = 15
        local l = Lean.resolve({ spine("X"), A, spine("B") })
        assert(l[2] and l[2].bridged == false and l[2].gap >= 1, "leans right with room of its own")
    end)
    withWishes({ B = -1.5 }, function()
        local C = spine("C"); C.gap_before = 15
        local l = Lean.resolve({ spine("A"), spine("B"), C })
        assert(l[2] and l[2].bridged == false and l[2].gap >= 1, "leans left with room of its own")
    end)
end)

t.test("trim drops leans onto another row", function()
    withWishes({ A = 1.5, C = 1.5, E = -1.5 }, function()
        local seq = { spine("A"), spine("B"), spine("C"), spine("D"), spine("E") }
        local l = Lean.resolve(seq)
        assert(l[1] and l[3] and l[5], "three leans before the rows")
        local room = Lean.trim(seq, l, 1, 3)
        eq(l[3], nil, "C's support starts the next row")
        assert(l[1], "A's support is on its row")
        eq(room, Lean.resolve(seq)[3].gap, "C's room comes back")
        room = Lean.trim(seq, l, 5, 5)
        eq(l[5], nil, "E's support ended the last row")
        assert(room >= 1, "E's room comes back")
    end)
end)

-- ── paint ──────────────────────────────────────────────────────────────────

-- The paint's tests run twice: with the C blitter, and down the Lua branches
-- a platform without it takes.
local function both(name, fn)
    t.test(name .. " (C blitter)", function() Fake:setUseCBB(true); fn() end)
    t.test(name .. " (no C blitter)", function()
        Fake:setUseCBB(false)
        local ok, err = pcall(fn)
        Fake:setUseCBB(true)
        if not ok then error(err, 0) end
    end)
end

local function fill(bb, v)
    if bb.ty == Fake.TYPE_BBRGB32 then bb:paintRect(0, 0, bb.w, bb.h, Fake.ColorRGB32(v, v, v, 255))
    else bb:paintRect(0, 0, bb.w, bb.h, Fake.Color8(v)) end
    bb.root.calls = {}
end
-- A book render: the book (value 128) at the foot of a render `slot_h` tall,
-- the space above it either a marker grey (opaque types) or see-through.
local function render(ty, w, h, slot_h)
    local src = Fake.new(w, slot_h, ty)
    if not hasAlpha(ty) then src:paintRect(0, 0, w, slot_h - h, Fake.Color8(7)) end
    src:paintRect(0, slot_h - h, w, h, ty == Fake.TYPE_BBRGB32 and Fake.ColorRGB32(128, 128, 128, 255)
                                                                or Fake.Color8A(128, 255))
    return src
end
local function value(bb, x, y)
    local p = bb:at(x, y)
    return p.r or p.a
end
-- The rotated book's corners on the target, as (x, y) pairs.
local function corners(dx, dy, slot_h, w, h, deg)
    local a = math.rad(deg)
    local px, py = dx + (deg > 0 and w or 0), dy + slot_h
    local out = {}
    for _, c in ipairs({ { 0, 0 }, { w, 0 }, { 0, h }, { w, h } }) do
        local u, v = dx + c[1] - px, dy + slot_h - h + c[2] - py
        out[#out + 1] = { px + u * math.cos(a) - v * math.sin(a), py + u * math.sin(a) + v * math.cos(a) }
    end
    return out
end
local function bbox(cs)
    local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
    for _, c in ipairs(cs) do
        x0, x1 = math.min(x0, c[1]), math.max(x1, c[1])
        y0, y1 = math.min(y0, c[2]), math.max(y1, c[2])
    end
    return math.floor(x0) - 1, math.floor(y0) - 1, math.ceil(x1) + 1, math.ceil(y1) + 1
end

-- ── outline and corners ────────────────────────────────────────────────────

-- The top of a rotated rectangle in column xc (its centre): where the
-- vertical line through xc first meets it, from the four edges. nil when
-- the line misses it. An independent reference for outline().
local function polyTop(cs, xc)
    local best
    local edges = { { cs[1], cs[2] }, { cs[2], cs[4] }, { cs[4], cs[3] }, { cs[3], cs[1] } }
    for _, e in ipairs(edges) do
        local a, b = e[1], e[2]
        local lo, hi = math.min(a[1], b[1]), math.max(a[1], b[1])
        if xc >= lo and xc <= hi and hi > lo then
            local y = a[2] + (b[2] - a[2]) * (xc - a[1]) / (b[1] - a[1])
            if not best or y < best then best = y end
        end
    end
    return best
end

t.test("outline: the leaned top over every column it reaches", function()
    local w, h, deg = 30, 545, 1.5
    local gap = math.floor(Lean.gap(h, h, deg) + 0.5)
    for _, d in ipairs({ deg, -deg }) do
        local top = Lean.outline(w, h, d, gap)
        -- The test's own rotation of the book standing at 0..w, its top at 0.
        local cs = corners(0, 0, h, w, h, d)
        local seen = 0
        for x = -gap - 2, w + gap + 1 do
            local want = polyTop(cs, x + 0.5)
            local room = (d > 0 and x >= w) or (d < 0 and x < 0)
            local past = (d > 0 and x >= w + gap) or (d < 0 and x < -gap)
            local got = top(x)
            if want and not past then
                assert(got, ("deg %s: column %d is under the leaned book"):format(d, x))
                near(got, want, 1e-6, ("deg %s: column %d"):format(d, x))
                seen = seen + 1
            else
                eq(got, nil, ("deg %s: column %d is past the book or the room"):format(d, x))
            end
            if room and got then
                assert(got > -2 and got < h * (1 - math.cos(math.rad(deg))) + 1, "near the top: " .. got)
            end
        end
        assert(seen > w, "the far side, the book's own columns and the room")
    end
    local right, left = Lean.outline(w, h, deg, gap), Lean.outline(w, h, -deg, gap)
    for x = -gap, w + gap - 1 do
        if right(x) == nil then eq(left(w - 1 - x), nil, "a left lean mirrors a right one")
        else near(left(w - 1 - x), right(x), 1e-9, "a left lean mirrors a right one") end
    end
    assert(right(w) < right(w + gap - 1), "the top falls toward the support")
    -- The far side: low by the upright far edge, climbing to the far corner.
    assert(right(0) > h - 40 and right(0) > right(5), "the far side climbs from the foot")
    -- A thin book's far side shows in the room: its top climbs from the foot.
    local thin = Lean.outline(8, h, 2.0, 19)
    assert(thin(8) > thin(9) and thin(9) > thin(10), "climbs up the far side")
    assert(thin(8) > h / 2, "low near the pivot")
end)

t.test("corners: the leaned book's corners and the slope of its sides", function()
    local w, h = 30, 400
    for _, deg in ipairs({ 2.0, -2.0, 0.8, -1.3 }) do
        local k = Lean.corners(w, h, deg)
        -- corners() gives top-left, top-right, bottom-left, bottom-right.
        local cs = corners(0, 0, h, w, h, deg)
        local tl, tr, bl, br = cs[1], cs[2], cs[3], cs[4]
        local pivot, foot, far_top, near_top
        if deg > 0 then pivot, foot, far_top, near_top = br, bl, tl, tr
        else pivot, foot, far_top, near_top = bl, br, tr, tl end
        for name, want in pairs({ pivot = pivot, foot = foot, far_top = far_top, near_top = near_top }) do
            near(k[name].x, want[1], 1e-9, ("deg %s: %s x"):format(deg, name))
            near(k[name].y, want[2], 1e-9, ("deg %s: %s y"):format(deg, name))
        end
        eq(k.pivot.y, h, "the pivot stays on the plank")
        near(k.shear, math.tan(math.rad(deg)), 1e-12, "the sides stand over by tan(a) a pixel up")
        -- The side through the pivot runs up at that slope.
        near(k.near_top.x - k.pivot.x, k.shear * (k.pivot.y - k.near_top.y), 1e-9, "the near side")
    end
end)

both("paint: every blit on the target lands inside the leaned book", function()
    for _, deg in ipairs({ 2.0, -2.0, 0.8, -1.3 }) do
        local w, h, slot_h, dx, dy = 24, 60, 70, 20, 10
        local dst = Fake.new(80, 90, Fake.TYPE_BB8)
        fill(dst, 255)
        local src = render(Fake.TYPE_BB8, w, h, slot_h)
        assert(Lean.paint(dst, dx, dy, src, w, h, deg) == true, "painted")
        local x0, y0, x1, y1 = bbox(corners(dx, dy, slot_h, w, h, deg))
        local blits = 0
        for _, c in ipairs(dst.root.calls) do
            assert(c.op == "alphablitFrom" or c.op == "blitFrom" or c.op == "addblitFrom",
                "touches the target only by blits, not " .. c.op)
            blits = blits + 1
            assert(c.x >= x0 and c.y >= y0 and c.x + c.w - 1 <= x1 and c.y + c.h - 1 <= y1,
                ("deg %s: blit %d,%d %dx%d outside %d,%d..%d,%d"):format(deg, c.x, c.y, c.w, c.h, x0, y0, x1, y1))
        end
        assert(blits > 0, "something was painted")
    end
end)

-- Paint one book onto a black and onto a white ground and read coverage back
-- from both: a pixel's cover is the same whatever is behind it, or the soft
-- edges are carrying the wrong colour (a dark or light fringe).
local function coverage(ty, deg, w, h, slot_h, make)
    make = make or render
    local dx, dy = 20, 10
    local dty = ty == Fake.TYPE_BBRGB32 and Fake.TYPE_BBRGB32 or Fake.TYPE_BB8
    local black, white = Fake.new(80, 90, dty), Fake.new(80, 90, dty)
    fill(black, 0); fill(white, 255)
    Lean.paint(black, dx, dy, make(ty, w, h, slot_h), w, h, deg)
    Lean.paint(white, dx, dy, make(ty, w, h, slot_h), w, h, deg)
    local cov = {}
    for y = 0, 89 do
        cov[y] = {}
        for x = 0, 79 do
            local c1, c2 = value(black, x, y) / 128, (255 - value(white, x, y)) / 127
            assert(math.abs(c1 - c2) <= 0.05,
                ("type %d deg %s: pixel %d,%d covers %.2f on black, %.2f on white"):format(ty, deg, x, y, c1, c2))
            cov[y][x] = (c1 + c2) / 2
        end
    end
    return cov, dx, dy
end

both("paint: a true rotation about the foot, soft edges on any ground", function()
    for _, ty in ipairs({ Fake.TYPE_BB8, Fake.TYPE_BB8A, Fake.TYPE_BBRGB32 }) do
        for _, deg in ipairs({ 2.0, -2.0 }) do
            local w, h, slot_h = 24, 60, 70
            local cov, dx, dy = coverage(ty, deg, w, h, slot_h)
            local plank = dy + slot_h
            local x0, y0, x1, y1 = bbox(corners(dx, dy, slot_h, w, h, deg))
            local area = 0
            for y = 0, 89 do
                for x = 0, 79 do
                    local c = cov[y][x]
                    area = area + c
                    if c > 0.01 then
                        assert(y < plank, ("covers %d,%d below the plank"):format(x, y))
                        assert(x >= x0 and x <= x1 and y >= y0 and y <= y1,
                            ("covers %d,%d outside the leaned book"):format(x, y))
                    end
                end
            end
            -- Shears keep area, so the rotated book covers what the upright one did
            -- (and none of the render's ground above a short book came with it).
            near(area, w * h, w * h * 0.015, ("type %d deg %s: area"):format(ty, deg))
            -- The pivot corner stays on the plank; the other foot lifts.
            local pivot_x = deg > 0 and (dx + w - 1) or dx
            local foot_x  = deg > 0 and dx or (dx + w - 1)
            assert(cov[plank - 1][pivot_x] > 0.9, "the pivot corner stays down")
            assert(cov[plank - 1][foot_x] < 0.4, "the far foot lifts: " .. cov[plank - 1][foot_x])
            -- The top swings over by h * sin(a) beyond the pivot.
            local reach = h * math.sin(math.rad(math.abs(deg)))
            local top_x = deg > 0 and (dx + w + math.floor(reach) - 1) or (dx - math.floor(reach))
            assert(cov[plank - h + 1][top_x] > 0.2, "the top corner swung over")
        end
    end
end)

-- A see-through render keeps see-through pixels inside the book too: the
-- notch between the two ears at a spine's top (rows 0-3, between 3 px ears)
-- and, further down, a hole with one half-covered pixel beside it. Every
-- line through them goes solid, open, solid again, so a mix that only
-- minded the ends of a line would leave them as dark specks.
local NOTCH_ROWS, HOLE_Y, HOLE_X0, HOLE_X1 = 4, 30, 10, 12
local function holed(ty, w, h, slot_h)
    local src = render(ty, w, h, slot_h)
    local rgb = ty == Fake.TYPE_BBRGB32
    local clear = rgb and Fake.ColorRGB32(0, 0, 0, 0) or Fake.Color8A(0, 0)
    local half = rgb and Fake.ColorRGB32(128, 128, 128, 128) or Fake.Color8A(128, 128)
    local top = slot_h - h
    for y = top, top + NOTCH_ROWS - 1 do
        for x = 3, w - 4 do src:setPixel(x, y, clear) end
    end
    for y = top + HOLE_Y, top + HOLE_Y + 1 do
        for x = HOLE_X0, HOLE_X1 do src:setPixel(x, y, clear) end
    end
    src:setPixel(HOLE_X1 + 1, top + HOLE_Y + 1, half)
    return src
end

both("paint: see-through pixels inside the book stay see-through", function()
    for _, ty in ipairs({ Fake.TYPE_BB8A, Fake.TYPE_BBRGB32 }) do
        for _, deg in ipairs({ 2.0, -2.0, 1.3, -0.8 }) do
            local w, h, slot_h = 24, 60, 70
            -- coverage() asserts the same cover on black and on white
            local cov, dx, dy = coverage(ty, deg, w, h, slot_h, holed)
            local area = 0
            for y = 0, 89 do
                for x = 0, 79 do area = area + cov[y][x] end
            end
            local open = (w - 6) * NOTCH_ROWS + (HOLE_X1 - HOLE_X0 + 1) * 2 + 0.5
            near(area, w * h - open, w * h * 0.015, ("type %d deg %s: area"):format(ty, deg))
            -- The hole's middle, carried round the pivot, still shows the ground.
            local a = math.rad(deg)
            local px, py = dx + (deg > 0 and w or 0), dy + slot_h
            local u, v = dx + (HOLE_X0 + HOLE_X1 + 1) / 2 - px, dy + slot_h - h + HOLE_Y + 1 - py
            local hx = px + u * math.cos(a) - v * math.sin(a)
            local hy = py + u * math.sin(a) + v * math.cos(a)
            local least = 1
            for y = math.floor(hy) - 1, math.floor(hy) + 1 do
                for x = math.floor(hx) - 1, math.floor(hx) + 1 do least = math.min(least, cov[y][x]) end
            end
            assert(least < 0.35, ("type %d deg %s: the hole is filled in (%.2f)"):format(ty, deg, least))
        end
    end
end)

t.test("shape: what the recess shadow needs of a leaning book", function()
    local x, w, h = 37, 24, 300
    for _, deg in ipairs({ 1.5, -1.5, 2.0, -0.8 }) do
        local k = Lean.shape(x, w, h, deg)
        local cs = corners(0, 0, h, w, h, deg)
        eq(k.dir, deg > 0 and "right" or "left", "the side it leans to")
        near(k.shear, math.tan(math.rad(deg)), 1e-12, "the slope of its sides")
        local a = math.rad(math.abs(deg))
        eq(k.near_h, round(h * math.cos(a)), "the corner toward the lean")
        eq(k.far_h, round(h * math.cos(a) + w * math.sin(a)), "the corner away from it")
        -- Every column the top crosses, once, left to right, each at the
        -- top's height there; nothing past the top's corners (the far side
        -- below the far corner is a side, with a wedge, not a top).
        local tl, tr = cs[1], cs[2]
        local x0 = math.ceil(math.min(tl[1], tr[1]) - 0.5)
        local x1 = math.floor(math.max(tl[1], tr[1]) - 0.5)
        local col = x0
        for _r, run in ipairs(k.halo) do
            eq(run.x, x + col, "the runs follow on")
            assert(run.w >= 1, "a run has columns")
            for c = col, col + run.w - 1 do
                local yt = tl[2] + (tr[2] - tl[2]) * (c + 0.5 - tl[1]) / (tr[1] - tl[1])
                eq(run.h, round(h - yt), ("deg %s: the top's height over column %d"):format(deg, c))
            end
            col = col + run.w
        end
        eq(col - 1, x1, "up to the corner toward the lean")
        assert(#k.halo >= 1, "the top has columns")
    end
    eq(Lean.shape(x, w, h, nil), nil, "upright")
    eq(Lean.shape(x, w, h, 0), nil, "upright at 0")
end)

both("render: the leaned book alone, as paint would put it", function()
    for _, ty in ipairs({ Fake.TYPE_BB8, Fake.TYPE_BB8A, Fake.TYPE_BBRGB32 }) do
        for _, deg in ipairs({ 2.0, -2.0, 1.3, -0.8 }) do
            local w, h, slot_h, dx, dy = 24, 60, 70, 20, 10
            local dty = ty == Fake.TYPE_BBRGB32 and Fake.TYPE_BBRGB32 or Fake.TYPE_BB8
            local src = render(ty, w, h, slot_h)
            local sp, ox, oy = Lean.render(src, w, h, deg)
            assert(sp, "rendered")
            eq(sp:getType(), ty == Fake.TYPE_BBRGB32 and Fake.TYPE_BBRGB32 or Fake.TYPE_BB8A,
               "a buffer with alpha, so it can go over anything")
            eq(sp.root.freed, false, "the caller owns the sprite")
            -- Tight: inside the leaned book's box, as placed on the target.
            local x0, y0, x1, y1 = bbox(corners(dx, dy, slot_h, w, h, deg))
            assert(dx + ox >= x0 and dy + oy >= y0, "starts inside the book's box")
            assert(dx + ox + sp:getWidth() - 1 <= x1 and dy + oy + sp:getHeight() - 1 <= y1,
                   "ends inside the book's box")
            assert(dy + oy + sp:getHeight() <= dy + slot_h, "nothing below the plank")
            -- Laid over a ground it gives exactly what paint gives.
            local a, b = Fake.new(80, 90, dty), Fake.new(80, 90, dty)
            fill(a, 200); fill(b, 200)
            Lean.paint(a, dx, dy, render(ty, w, h, slot_h), w, h, deg)
            b:alphablitFrom(sp, dx + ox, dy + oy, 0, 0, sp:getWidth(), sp:getHeight())
            for y = 0, 89 do
                for x = 0, 79 do
                    eq(value(b, x, y), value(a, x, y), ("type %d deg %s: pixel %d,%d"):format(ty, deg, x, y))
                end
            end
            -- See-through where the book is not: on the plank past the pivot,
            -- under the top that leans over the room.
            local room_x = deg > 0 and sp:getWidth() - 1 or 0
            eq(sp:at(room_x, sp:getHeight() - 1).alpha, 0, "the room under the leaning top is see-through")
        end
    end
end)

both("render: nothing for an upright book", function()
    eq(Lean.render(Fake.new(4, 8, Fake.TYPE_BB8), 4, 8, 0), nil)
    eq(Lean.render(nil, 4, 8, 2), nil)
end)

both("paint: nothing to do upright", function()
    local dst = Fake.new(10, 10, Fake.TYPE_BB8)
    eq(Lean.paint(dst, 0, 0, Fake.new(4, 8, Fake.TYPE_BB8), 4, 8, 0), false)
    eq(#dst.root.calls, 0)
end)

-- ── render: today's output, without a pixel at a time ──────────────────────
-- The render shears premultiplied bytes in bulk and divides the colour by
-- the alpha again near the book's edge only. Against the render as it was
-- (tests/fixtures/lean_render_ref.lua, the per-pixel one): the same box and
-- offsets, the same alpha, colour within rounding. The KOReader-blitter
-- suite (_test_lean_render_ko.lua) checks the grid with the real blitter.

-- A textured book render for the render tests: every pixel its own value
-- (so a colour that goes astray shows), the book w x h at the foot of a
-- render slot_h tall. shape: "plain"; "hc", a hardcover's head as the shelf
-- renders it over a ground (row 0 open between the boards and at the outer
-- nicks, half-covered pixels beside them, row 1's outer pixels open, both
-- foot corners nicked); "holed", the notch and hole of holed() above.
local function textured(ty, w, h, slot_h, shape)
    local src = Fake.new(w, slot_h, ty)
    local rgb = ty == Fake.TYPE_BBRGB32
    if not hasAlpha(ty) then src:paintRect(0, 0, w, slot_h - h, Fake.Color8(7)) end
    local top = slot_h - h
    for y = top, slot_h - 1 do
        for x = 0, w - 1 do
            local v = 60 + ((x * 37 + y * 11) % 150)
            local o = src:at(x, y)
            if rgb then o.r, o.g, o.b, o.alpha = v, (v * 3) % 256, 255 - v, 255
            elseif ty == Fake.TYPE_BB8A then o.a, o.alpha = v, 255
            else o.a = v end
        end
    end
    -- Open pixels keep their colour, as a render's may: see-through is
    -- the alpha's to say.
    local function set(x, y, al) src:at(x, y).alpha = al end
    if shape == "hc" then
        local board = math.max(2, math.floor(w / 8))
        for x = 0, w - 1 do
            if x == 0 or x == w - 1 or (x >= board and x < w - board) then set(x, top, 0) end
        end
        set(0, top + 1, 0); set(w - 1, top + 1, 0)
        set(0, slot_h - 1, 0); set(w - 1, slot_h - 1, 0)
        set(1, top, 128); set(w - 2, top, 128)
    elseif shape == "holed" then
        for y = top, top + 3 do for x = 3, w - 4 do set(x, y, 0) end end
        for y = top + 30, top + 31 do for x = 10, 12 do set(x, y, 0) end end
        set(13, top + 31, 128)
    end
    return src
end

local TY = { bb8 = Fake.TYPE_BB8, bb8a = Fake.TYPE_BB8A, rgb32 = Fake.TYPE_BBRGB32 }

-- The bytes of a sprite, row by row, as one string to compare.
local function bytesOf(sp)
    local out = {}
    for y = 0, sp:getHeight() - 1 do
        for x = 0, sp:getWidth() - 1 do
            local p = sp:read(x, y)
            out[#out + 1] = string.format("%d,%d,%d,%d", p.r or p.a, p.g or 0, p.b or 0, p.alpha or 255)
        end
    end
    return table.concat(out, " ")
end

-- (kind, shape, w, h, deg) -> (box w, box h, ox, oy), recorded from the
-- render at 19dabcdb. 12x90 at 1.35, 30x340 at 0.35 and 44x400 at 1.45 are
-- where a box cropped by a scan of the pixels lost a see-through edge row.
local BOXES = {
    { "bb8a", "hc", 12, 90, 1.35, 16, 91, 0, 5 },
    { "bb8a", "hc", 12, 90, -1.35, 16, 91, -4, 5 },
    { "bb8a", "hc", 30, 340, 0.35, 34, 341, 0, 5 },
    { "bb8a", "hc", 30, 340, -0.35, 34, 341, -4, 5 },
    { "bb8a", "hc", 44, 400, 1.45, 56, 401, 0, 5 },
    { "bb8a", "hc", 44, 400, -1.45, 56, 401, -12, 5 },
    { "rgb32", "hc", 12, 90, 1.35, 16, 91, 0, 5 },
    { "rgb32", "hc", 12, 90, -1.35, 16, 91, -4, 5 },
    { "bb8", "plain", 3, 20, 2.0, 5, 21, 0, 5 },
    { "bb8", "plain", 3, 20, -2.0, 5, 21, -2, 5 },
    { "bb8", "plain", 16, 60, 0.8, 18, 61, 0, 5 },
    { "bb8", "plain", 16, 60, -0.8, 18, 61, -2, 5 },
    { "bb8a", "holed", 24, 60, 2.0, 28, 61, 0, 5 },
    { "bb8a", "holed", 24, 60, -2.0, 28, 61, -4, 5 },
    { "rgb32", "plain", 24, 60, 1.3, 26, 61, 0, 5 },
    { "rgb32", "plain", 24, 60, -1.3, 26, 61, -2, 5 },
}

t.test("render: the box is today's, both signs", function()
    for _, c in ipairs(BOXES) do
        local kind, shape, w, h, deg = c[1], c[2], c[3], c[4], c[5]
        for _, cbb in ipairs({ true, false }) do
            Fake:setUseCBB(cbb)
            local sp, ox, oy = Lean.render(textured(TY[kind], w, h, h + 6, shape), w, h, deg)
            Fake:setUseCBB(true)
            local what = ("%s %s %dx%d %s cbb %s"):format(kind, shape, w, h, deg, tostring(cbb))
            assert(sp, what .. ": rendered")
            eq(sp:getWidth(), c[6], what .. ": box width")
            eq(sp:getHeight(), c[7], what .. ": box height")
            eq(ox, c[8], what .. ": x offset")
            eq(oy, c[9], what .. ": y offset")
        end
    end
end)

t.test("render: the edge band is exact", function()
    local was_in, was_out = Lean._unpm_in, Lean._unpm_out
    local ok, err = pcall(function()
        for _, kind in ipairs({ "bb8a", "rgb32" }) do
            for _, shape in ipairs({ "plain", "hc", "holed" }) do
                for _, deg in ipairs({ 0.8, -0.8, 1.4, -1.4, 2.0, -2.0 }) do
                    local what = ("%s %s %s"):format(kind, shape, deg)
                    local a = Lean.render(textured(TY[kind], 24, 60, 66, shape), 24, 60, deg)
                    -- Unpremultiply the whole sprite: the same bytes, or the
                    -- band leaves a partly covered pixel out.
                    Lean._unpm_in, Lean._unpm_out = 1e6, 1e6
                    local b = Lean.render(textured(TY[kind], 24, 60, 66, shape), 24, 60, deg)
                    Lean._unpm_in, Lean._unpm_out = was_in, was_out
                    eq(a:getWidth(), b:getWidth(), what)
                    eq(a:getHeight(), b:getHeight(), what)
                    assert(bytesOf(a) == bytesOf(b), what .. ": the band left a pixel out")
                end
            end
        end
    end)
    Lean._unpm_in, Lean._unpm_out = was_in, was_out
    if not ok then error(err, 0) end
end)

t.test("render: see-through stays see-through, both signs", function()
    local Ref = dofile("tests/fixtures/lean_render_ref.lua")
    for _, kind in ipairs({ "bb8a", "rgb32" }) do
        for _, deg in ipairs({ 1.4, -1.4 }) do
            local w, h, slot_h = 24, 60, 66
            local what = ("%s %s"):format(kind, deg)
            local src = textured(TY[kind], w, h, slot_h, "holed")
            local sp, ox, oy = Lean.render(src, w, h, deg)
            local a = math.rad(deg)
            local px, py = deg > 0 and w or 0, slot_h
            -- Where an output pixel's centre came from in the render.
            local function from(X, Y)
                local u, v = ox + X + 0.5 - px, oy + Y + 0.5 - py
                return px + u * math.cos(a) + v * math.sin(a), py - u * math.sin(a) + v * math.cos(a)
            end
            local function clear(x, y)
                if x < 0 or x >= w or y < slot_h - h then return true end
                if y >= slot_h then return false end
                return src:read(x, y).alpha == 0
            end
            local checked = 0
            for Y = 0, sp:getHeight() - 1 do
                for X = 0, sp:getWidth() - 1 do
                    local sx, sy = from(X, Y)
                    local fx, fy = math.floor(sx), math.floor(sy)
                    local open = fy < slot_h
                    for y = fy - 2, fy + 2 do
                        for x = fx - 2, fx + 2 do
                            if not clear(x, y) then open = false end
                        end
                    end
                    -- Inside the book's outline (not merely past its edge).
                    if open and sx >= 0 and sx < w and sy >= slot_h - h then
                        local p = sp:read(X, Y)
                        eq(p.alpha, 0, what .. (": %d,%d stays see-through"):format(X, Y))
                        eq((p.r or p.a) + (p.g or 0) + (p.b or 0), 0, what .. (": %d,%d has no colour"):format(X, Y))
                        checked = checked + 1
                    end
                end
            end
            assert(checked >= 20, what .. ": the notch was looked at: " .. checked)
            -- The half-covered pixel keeps its cover.
            local ref, rox, roy = Ref.render(textured(TY[kind], w, h, slot_h, "holed"), w, h, deg)
            eq(rox, ox, what); eq(roy, oy, what)
            local u, v = 13.5 - px, slot_h - h + 31.5 - py
            local hx = math.floor(px + u * math.cos(a) - v * math.sin(a) - ox)
            local hy = math.floor(py + u * math.sin(a) + v * math.cos(a) - oy)
            for Y = hy - 2, hy + 2 do
                for X = hx - 2, hx + 2 do
                    local d = math.abs(sp:read(X, Y).alpha - ref:read(X, Y).alpha)
                    assert(d <= 1, what .. (": alpha at %d,%d off by %d"):format(X, Y, d))
                end
            end
        end
    end
end)

t.test("render: no per-pixel calls", function()
    for _, c in ipairs({ { "bb8", "plain" }, { "bb8a", "hc" }, { "bb8a", "holed" }, { "rgb32", "holed" } }) do
        for _, cbb in ipairs({ true, false }) do
            for _, deg in ipairs({ 1.4, -1.4 }) do
                local src = textured(TY[c[1]], 24, 60, 66, c[2])
                Fake:setUseCBB(cbb)
                Fake.pixel_calls = 0
                local sp = Lean.render(src, 24, 60, deg)
                local n = Fake.pixel_calls
                Fake:setUseCBB(true)
                assert(sp, "rendered")
                eq(n, 0, ("%s %s %s cbb %s: pixel calls"):format(c[1], c[2], deg, tostring(cbb)))
            end
        end
    end
end)

t.test("the Lua branches agree with the C branches", function()
    local n = 0
    for _, kind in ipairs({ "bb8a", "rgb32" }) do
        for _, shape in ipairs({ "plain", "hc", "holed" }) do
            for _, deg in ipairs({ 0.8, -0.8, 1.4, -1.4, 2.0, -2.0 }) do
                local what = ("%s %s %s"):format(kind, shape, deg)
                Fake:setUseCBB(true)
                local a, ax, ay = Lean.render(textured(TY[kind], 16, 60, 66, shape), 16, 60, deg)
                Fake:setUseCBB(false)
                local b, bx, by = Lean.render(textured(TY[kind], 16, 60, 66, shape), 16, 60, deg)
                Fake:setUseCBB(true)
                eq(ax, bx, what); eq(ay, by, what)
                assert(bytesOf(a) == bytesOf(b), what .. ": the branches differ")
                n = n + 1
            end
        end
    end
    eq(n, 36, "cases")
end)

t.done()
