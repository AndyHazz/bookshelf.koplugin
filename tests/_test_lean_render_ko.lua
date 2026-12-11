-- tests/_test_lean_render_ko.lua
-- Lean.render with KOReader's own blitbuffer (C blitter and all), against
-- the render as it was at 19dabcdb (tests/fixtures/lean_render_ref.lua, the
-- per-pixel one): the same box, offsets and alpha over a grid of buffer
-- types, shapes, sizes and angles of both signs; colour within rounding;
-- the same with the C blitter off and without the direct calls into it; the
-- edge band as exact as unpremultiplying the whole sprite; and no return to
-- per-pixel work (interpreted, a fraction of the reference's time).
--
-- Needs KOReader's tree for ffi/blitbuffer and its libblitbuffer. Skips
-- cleanly under a plain interpreter so run.sh stays green:
--   /usr/lib/koreader/luajit tests/_test_lean_render_ko.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local KO = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
local function have_koreader()
    local f = io.open(KO .. "/ffi/blitbuffer.lua", "r")
    if f then f:close(); return true end
    return false
end
if not have_koreader() then
    print("SKIP: no KOReader tree at " .. KO .. " (set KOREADER_DIR); needs the real blitbuffer")
    os.exit(0)
end
if not jit then print("SKIP: needs LuaJIT"); os.exit(0) end
package.path  = KO .. "/frontend/?.lua;" .. KO .. "/common/?.lua;"
             .. KO .. "/common/?/init.lua;" .. KO .. "/?.lua;" .. package.path
package.cpath = KO .. "/common/?.so;" .. KO .. "/libs/?.so;"
             .. KO .. "/?.so;" .. package.cpath
if not pcall(require, "ffi/loadlib") then
    print("SKIP: ffi/loadlib unavailable"); os.exit(0)
end
local ok_bb, BB = pcall(require, "ffi/blitbuffer")
if not ok_bb then print("SKIP: ffi/blitbuffer unavailable: " .. tostring(BB)); os.exit(0) end
local ffi = require("ffi")

local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local Lean = require("lib/bookshelf_lean")
local Ref = dofile("tests/fixtures/lean_render_ref.lua")
local U8P = ffi.typeof("uint8_t *")

-- ── books ──────────────────────────────────────────────────────────────────
-- A textured book like the shelf's renders, the book w x h at the foot of a
-- slot H tall. kind: bb8 (a PW5 page with no wallpaper), bb8a (see-through,
-- a wallpaper), rgb32 (colour), rgb32see (colour, see-through). A
-- see-through one has rounded top corners (partly covered pixels); shape
-- "hc" adds a hardcover's head (row 0 open between the boards and at the
-- nicks, half-covered pixels beside them, foot corners nicked), "holed" a
-- notch between 3 px ears, a 3x2 hole and a half-covered pixel.
local function spine(kind, shape, W, H, h, seed)
    local ty = (kind == "bb8" and BB.TYPE_BB8) or (kind == "bb8a" and BB.TYPE_BB8A) or BB.TYPE_BBRGB32
    local see = (kind == "bb8a" or kind == "rgb32see")
    local bb = BB.new(W, H, ty)
    if not see then bb:paintRectRGB32(0, 0, W, H, BB.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF)) end
    local top = H - h
    local rgb = bb:isRGB()
    local s = seed or 1
    local function rnd() s = (s * 1103515245 + 12345) % 2147483648; return s end
    for y = top, H - 1 do
        local p = bb:getPixelP(0, y)
        for x = 0, W - 1 do
            local v = 60 + math.floor(120 * math.sin(math.pi * (x + 0.5) / W))
            if y - top < 18 then v = ((x % 3) == 0) and 230 or 200 end
            if (y % 37) < 3 and x > 4 and x < W - 4 then v = 250 end
            if (rnd() % 17) == 0 then v = 255 - v end
            if rgb then
                p[x].r, p[x].g, p[x].b, p[x].alpha = v, math.floor(v * 0.8), math.floor(v * 0.6), 255
            elseif ty == BB.TYPE_BB8A then
                p[x].a, p[x].alpha = v, 255
            else
                p[x].a = v
            end
        end
    end
    local function setA(x, y, a)
        local q = bb:getPixelP(x, y)[0]
        q.alpha = a
        if a == 0 then if rgb then q.r, q.g, q.b = 0, 0, 0 else q.a = 0 end end
    end
    if see then
        for y = 0, 3 do
            for x = 0, 3 do
                local d = math.sqrt((3.5 - x) ^ 2 + (3.5 - y) ^ 2)
                local a = d <= 3.5 and 255 or (d >= 4.5 and 0 or math.floor((4.5 - d) * 255))
                for _, xx in ipairs({ x, W - 1 - x }) do
                    if xx >= 0 and xx < W and top + y < H then
                        local q = bb:getPixelP(xx, top + y)
                        q[0].alpha = math.min(q[0].alpha, a)
                    end
                end
            end
        end
        if shape == "hc" then
            local board = math.max(2, math.floor(W / 8))
            for x = 0, W - 1 do
                if x == 0 or x == W - 1 or (x >= board and x < W - board) then setA(x, top, 0) end
            end
            setA(0, top + 1, 0); setA(W - 1, top + 1, 0)
            setA(0, H - 1, 0); setA(W - 1, H - 1, 0)
            setA(1, top, 128); setA(W - 2, top, 128)
        elseif shape == "holed" then
            for y = top, top + 3 do for x = 3, W - 4 do setA(x, y, 0) end end
            for y = top + 30, top + 31 do for x = 10, 12 do setA(x, y, 0) end end
            setA(13, top + 31, 128)
        end
    end
    return bb
end

local KINDS = {
    { "bb8", "round" }, { "rgb32", "round" },
    { "bb8a", "round" }, { "bb8a", "hc" }, { "bb8a", "holed" },
    { "rgb32see", "round" }, { "rgb32see", "hc" }, { "rgb32see", "holed" },
}
local SIZES = { { 3, 20 }, { 16, 90 }, { 24, 300 }, { 30, 340 }, { 44, 400 }, { 61, 431 }, { 90, 300 } }
local DEGS = {}
for i = 0, 19 do
    local d = 0.05 + 0.1 * i
    DEGS[#DEGS + 1] = d; DEGS[#DEGS + 1] = -d
end

local function grid(fn, kinds, sizes, degs)
    local n = 0
    for _, k in ipairs(kinds or KINDS) do
        for _, sz in ipairs(sizes or SIZES) do
            if not (k[2] == "holed" and sz[1] < 16) then
                local src = spine(k[1], k[2], sz[1], sz[2] + 25, sz[2], 11)
                for _, deg in ipairs(degs or DEGS) do
                    fn(src, k[1], k[2], sz[1], sz[2], deg)
                    n = n + 1
                end
                src:free()
            end
        end
    end
    return n
end

local function raw(sp) return ffi.string(sp.data, tonumber(sp.stride) * sp:getHeight()) end

-- Compares a sprite with the reference's: geometry and alpha exact, solid
-- colour within 1, composite over black, grey and white within 3/255, no
-- colour where it is see-through. Returns the worst composite difference.
local function compare(what, a, ax, ay, b, bx, by)
    assert(a and b, what .. ": rendered")
    eq(bx, ax, what .. ": x offset")
    eq(by, ay, what .. ": y offset")
    eq(b:getWidth(), a:getWidth(), what .. ": box width")
    eq(b:getHeight(), a:getHeight(), what .. ": box height")
    eq(b:getType(), a:getType(), what .. ": type")
    local bpp = a:isRGB() and 4 or 2
    local nc = bpp - 1
    local pa, pb = ffi.cast(U8P, a.data), ffi.cast(U8P, b.data)
    local sa, sb = tonumber(a.stride), tonumber(b.stride)
    local worst = 0
    for y = 0, a:getHeight() - 1 do
        for x = 0, a:getWidth() - 1 do
            local ia, ib = y * sa + x * bpp, y * sb + x * bpp
            local al, bl = pa[ia + nc], pb[ib + nc]
            if al ~= bl then
                error(("%s: alpha at %d,%d is %d, was %d"):format(what, x, y, bl, al), 0)
            end
            for c = 0, nc - 1 do
                local ca, cb = pa[ia + c], pb[ib + c]
                if bl == 0 and cb ~= 0 then
                    error(("%s: colour %d at %d,%d where it is see-through"):format(what, cb, x, y), 0)
                end
                if al == 255 and math.abs(ca - cb) > 1 then
                    error(("%s: solid colour at %d,%d is %d, was %d"):format(what, x, y, cb, ca), 0)
                end
                for _, g in ipairs({ 0, 128, 255 }) do
                    local d = math.abs((ca * al + g * (255 - al)) - (cb * bl + g * (255 - bl))) / 255
                    if d > worst then worst = d end
                end
            end
        end
    end
    if worst > 3 then error(("%s: composite off by %.2f/255"):format(what, worst), 0) end
    return worst
end

t.test("same geometry and alpha as the reference, colour within rounding", function()
    local worst = 0
    local n = grid(function(src, kind, shape, w, h, deg)
        local what = ("%s/%s %dx%d %.2f"):format(kind, shape, w, h, deg)
        local a, ax, ay = Ref.render(src, w, h, deg)
        local b, bx, by = Lean.render(src, w, h, deg)
        worst = math.max(worst, compare(what, a, ax, ay, b, bx, by))
        a:free(); b:free()
    end)
    print(("  %d cases, worst composite %.3f/255"):format(n, worst))
    assert(n >= 2000, "the whole grid ran")
end)

t.test("the same with the C blitter off", function()
    local was = BB:getUseCBB()
    BB:setUseCBB(false)
    local ok, err = pcall(function()
        local n = grid(function(src, kind, shape, w, h, deg)
            local what = ("nocbb %s/%s %dx%d %.2f"):format(kind, shape, w, h, deg)
            local a, ax, ay = Ref.render(src, w, h, deg)
            local b, bx, by = Lean.render(src, w, h, deg)
            compare(what, a, ax, ay, b, bx, by)
            a:free(); b:free()
        end, nil, { { 3, 20 }, { 16, 90 }, { 44, 400 } }, { 0.35, -0.35, 1.45, -1.45, 2.0, -2.0 })
        assert(n > 100, "ran")
    end)
    BB:setUseCBB(was)
    if not ok then error(err, 0) end
end)

t.test("direct C calls and the wrappers agree", function()
    local n = grid(function(src, kind, shape, w, h, deg)
        local what = ("%s/%s %dx%d %.2f"):format(kind, shape, w, h, deg)
        local a, ax, ay = Lean.render(src, w, h, deg)
        Lean._direct = false
        local ok, b, bx, by = pcall(Lean.render, src, w, h, deg)
        Lean._direct = true
        assert(ok, b)
        eq(bx, ax, what); eq(by, ay, what)
        assert(raw(a) == raw(b), what .. ": the bytes differ")
        a:free(); b:free()
    end, nil, { { 16, 90 }, { 44, 400 } }, { 0.35, -0.35, 1.45, -1.45, 2.0, -2.0 })
    assert(n > 50, "ran")
end)

t.test("the edge band is exact with the real blitter", function()
    local was_in, was_out = Lean._unpm_in, Lean._unpm_out
    local ok, err = pcall(function()
        grid(function(src, kind, shape, w, h, deg)
            local what = ("%s/%s %dx%d %.2f"):format(kind, shape, w, h, deg)
            local a = Lean.render(src, w, h, deg)
            Lean._unpm_in, Lean._unpm_out = 1e6, 1e6
            local b = Lean.render(src, w, h, deg)
            Lean._unpm_in, Lean._unpm_out = was_in, was_out
            assert(raw(a) == raw(b), what .. ": the band left a pixel out")
            a:free(); b:free()
        end)
    end)
    Lean._unpm_in, Lean._unpm_out = was_in, was_out
    if not ok then error(err, 0) end
end)

-- Last: it turns the JIT off for the rest of the process.
t.test("speed: interpreted, at most 0.4 of the reference", function()
    -- Bulk blits are only quick in C: a luajit with no libblitbuffer runs
    -- them in interpreted Lua, which says nothing about the device.
    if not BB:getUseCBB() then return t.skip("no C blitter in this luajit") end
    local clock = os.clock
    jit.off(); jit.flush()
    for _, kind in ipairs({ "bb8", "bb8a", "rgb32see" }) do
        local src = spine(kind, "round", 44, 430, 400, 7)
        local function median(fn)
            local ts = {}
            for i = 1, 9 do
                local t0 = clock()
                local sp = fn(src, 44, 400, (i % 2 == 0) and 1.4 or -0.8)
                ts[i] = clock() - t0
                sp:free()
            end
            table.sort(ts)
            return ts[5]
        end
        local ref, new = median(Ref.render), median(Lean.render)
        print(("  %s: reference %.1f ms, now %.1f ms, ratio %.2f"):format(kind, ref * 1000, new * 1000, new / ref))
        assert(new / ref <= 0.4, ("%s: %.2f of the reference's time"):format(kind, new / ref))
        src:free()
    end
end)

t.done()
