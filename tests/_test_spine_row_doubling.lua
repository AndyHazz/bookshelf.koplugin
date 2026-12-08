-- tests/_test_spine_row_doubling.lua
-- The spine body and the title band paint one line of their ramp and copy it
-- across the rest (row doubling, a few C blits) instead of a fill per line.
-- The bytes must be exactly what a fill per line gives: on grey and colour
-- targets, rotated or not, day and night, and through the ClipBB stand-in
-- (which must keep the fill per line: the first line may be clipped away).
--
-- The painting code is read out of lib/bookshelf_spine_shelf.lua and run on
-- KOReader's real blitbuffer, so this runs under KOReader's luajit and skips
-- elsewhere:
--   /usr/lib/koreader/luajit tests/_test_spine_row_doubling.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t = H.runner()

local SRC
do local f = assert(io.open("lib/bookshelf_spine_shelf.lua", "r")); SRC = f:read("*a"); f:close() end
local function block(from, to)
    local a = SRC:find(from, 1, true)
    local b = a and SRC:find(to, a, true)
    assert(a and b, "not found in lib/bookshelf_spine_shelf.lua: " .. from)
    return SRC:sub(a, b + #to - 1)
end

t.test("the body and the title band paint through the doubling helpers", function()
    assert(block("        -- One pixel per column, copied down it", "if double then _fillDown(bb, x, body_top, spine_w, body_h) end"))
    assert(block("        -- One pixel per row, copied along it", "if double then _fillRight(scratch, 0, 0, sw, sh) end"))
end)

local KO = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
local BB, ffi
do
    local f = io.open(KO .. "/ffi/blitbuffer.lua", "r")
    if f then
        f:close()
        local pp, cp = package.path, package.cpath
        package.path  = KO .. "/frontend/?.lua;" .. KO .. "/common/?.lua;"
                     .. KO .. "/common/?/init.lua;" .. KO .. "/?.lua;" .. pp
        package.cpath = KO .. "/common/?.so;" .. KO .. "/libs/?.so;" .. KO .. "/?.so;" .. cp
        local ok_l = pcall(require, "ffi/loadlib")
        local ok_b, b = false, nil
        if ok_l then ok_b, b = pcall(require, "ffi/blitbuffer") end
        if ok_b and b and b.has_cblitbuffer then
            BB, ffi = b, require("ffi")
            pcall(ffi.cdef, "int memcmp(const void *, const void *, size_t);")
        end
        package.path, package.cpath = pp, cp
    end
end
local function need()
    if not BB then t.skip("needs KOReader's luajit and C blitter (KOREADER_DIR)") end
end

local compile = loadstring or load
local function fn(text, name)
    local f, err = compile(text, "=" .. name)
    assert(f, err)
    return f()
end

-- The real helpers and colour function, read out of the module.
local H_ = BB and fn("return function(Blitbuffer)\n"
    .. block("local function _doublable(", "\nend\n")
    .. block("local function _fillDown(", "\nend\n")
    .. block("local function _fillRight(", "\nend\n")
    .. block("local function _tintColor(", "\nend\n")
    .. "return _doublable, _fillDown, _fillRight, _tintColor\nend", "helpers")
local _doublable, _fillDown, _fillRight, _tintColor
if H_ then _doublable, _fillDown, _fillRight, _tintColor = H_(BB) end

-- A ramp that changes on every line, so a line copied to the wrong place shows.
local function _rampF(i, w) return 0.55 + 0.45 * ((i * 37) % w) / w end

local body = BB and fn("return function(bb, x, body_top, spine_w, body_h, look, night, "
    .. "_tintColor, _rampF, _doublable, _fillDown)\n"
    .. block("        -- One pixel per column, copied down it", "if double then _fillDown(bb, x, body_top, spine_w, body_h) end")
    .. "\nend", "body")
local band = BB and fn("return function(scratch, sw, sh, band_flip, band_off, band_w, look, night, "
    .. "_tintColor, _rampF, _doublable, _fillRight)\n"
    .. block("        -- One pixel per row, copied along it", "if double then _fillRight(scratch, 0, 0, sw, sh) end")
    .. "\nend", "band")

-- What both painted before: a fill per line.
local function bodyPerColumn(bb, x, top, w, h, look, night)
    for i = 0, w - 1 do
        bb:paintRectRGB32(x + i, top, 1, h, _tintColor(look, _rampF(i, w, look), night))
    end
end
local function bandPerRow(scratch, sw, sh, flip, off, bw, look, night)
    for ry = 0, sh - 1 do
        local jx = flip and (sh - 1 - ry) or ry
        scratch:paintRectRGB32(0, ry, sw, 1, _tintColor(look, _rampF(off + jx, bw, look), night))
    end
end

local function same(a, b)
    assert(a.stride == b.stride and a.h == b.h)
    if ffi.C.memcmp(a.data, b.data, tonumber(a.stride) * a.h) ~= 0 then error("pixels differ", 2) end
end
local function blank(ty, rot, inv)
    local bb = BB.new(220, 160, ty)
    bb:fill(BB.Color8(0x5a))
    bb:setRotation(rot); bb:setInverse(inv)
    return bb
end

local LOOKS = {
    { r = 180, g = 90, b = 40 },
    { r = 250, g = 240, b = 230, binding_skin = { shade = 0.4 } },
}
local RECTS = {
    { 7, 11, 23, 97 },      -- a spine
    { 0, 0, 1, 1 },         -- one pixel
    { 30, 5, 41, 2 },       -- two rows
    { 3, 40, 1, 63 },       -- one column
    { 60, 9, 17, 100 },     -- odd height
}

for _, ty in ipairs({ { "BB8", "TYPE_BB8" }, { "RGB32", "TYPE_BBRGB32" } }) do
    t.test(ty[1] .. " target: the body is byte for byte a fill per column", function()
        need()
        for rot = 0, 3 do for inv = 0, 1 do for _, night in ipairs({ false, true }) do
            for _, look in ipairs(LOOKS) do for _, r in ipairs(RECTS) do
                local a, b = blank(BB[ty[2]], rot, inv), blank(BB[ty[2]], rot, inv)
                bodyPerColumn(a, r[1], r[2], r[3], r[4], look, night)
                body(b, r[1], r[2], r[3], r[4], look, night, _tintColor, _rampF, _doublable, _fillDown)
                same(a, b)
                assert(_doublable(b, r[1], r[2], r[3], r[4]), "took the fill per column")
                a:free(); b:free()
            end end
        end end end
    end)
end

t.test("RGB32 scratch: the title band is byte for byte a fill per row", function()
    need()
    for _, flip in ipairs({ false, true }) do for _, night in ipairs({ false, true }) do
        for _, look in ipairs(LOOKS) do for _, sz in ipairs({ { 300, 12 }, { 1, 9 }, { 77, 1 }, { 129, 31 } }) do
            local a = BB.new(sz[1], sz[2], BB.TYPE_BBRGB32)
            local b = BB.new(sz[1], sz[2], BB.TYPE_BBRGB32)
            bandPerRow(a, sz[1], sz[2], flip, 3, sz[2] + 6, look, night)
            band(b, sz[1], sz[2], flip, 3, sz[2] + 6, look, night, _tintColor, _rampF, _doublable, _fillRight)
            same(a, b)
            a:free(); b:free()
        end end
    end end
end)

t.test("through the ClipBB stand-in: still a fill per column, clipped the same", function()
    need()
    package.loaded["lib/bookshelf_clip_bb"] = nil
    local ClipBB = require("lib/bookshelf_clip_bb")
    for _, ty in ipairs({ BB.TYPE_BB8, BB.TYPE_BBRGB32 }) do
        -- the clip leaves out the body's first row
        local clip = { { x = 0, y = 40, w = 220, h = 50 }, { x = 15, y = 100, w = 10, h = 30 } }
        local a, b = blank(ty, 0, 0), blank(ty, 0, 0)
        bodyPerColumn(ClipBB.new(a, clip), 7, 11, 23, 97, LOOKS[1], false)
        local cb = ClipBB.new(b, clip)
        assert(not _doublable(cb, 7, 11, 23, 97), "doubling through a ClipBB")
        body(cb, 7, 11, 23, 97, LOOKS[1], false, _tintColor, _rampF, _doublable, _fillDown)
        same(a, b)
        a:free(); b:free()
    end
end)

t.test("a body partly off the buffer: still a fill per column", function()
    need()
    for _, r in ipairs({ { 7, -5, 23, 97 }, { -3, 11, 23, 97 }, { 210, 11, 23, 97 }, { 7, 100, 23, 97 } }) do
        local a, b = blank(BB.TYPE_BBRGB32, 0, 0), blank(BB.TYPE_BBRGB32, 0, 0)
        assert(not _doublable(b, r[1], r[2], r[3], r[4]))
        bodyPerColumn(a, r[1], r[2], r[3], r[4], LOOKS[1], true)
        body(b, r[1], r[2], r[3], r[4], LOOKS[1], true, _tintColor, _rampF, _doublable, _fillDown)
        same(a, b)
        a:free(); b:free()
    end
end)

t.done()
