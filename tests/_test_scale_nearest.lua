-- tests/_test_scale_nearest.lua
-- Scale.nearest gives exactly the bytes Blitbuffer:scale gives, through the
-- C blitter instead of a per-pixel Lua loop, and every nearest-neighbour
-- scale in Bookshelf goes through it.
--
-- The pixel checks need KOReader's real blitbuffer (and its C library), so
-- they run under KOReader's luajit and skip elsewhere:
--   /usr/lib/koreader/luajit tests/_test_scale_nearest.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local function read(p)
    local f = assert(io.open(p, "r")); local s = f:read("*a"); f:close(); return s
end

-- The call sites: no Lua nearest-neighbour loop left outside the helper.
t.test("every nearest-neighbour scale goes through Scale.nearest", function()
    local files = {
        "lib/bookshelf_spine_widget.lua", "lib/bookshelf_series_box_widget.lua",
        "lib/bookshelf_widget.lua", "lib/bookshelf_spine_shelf.lua",
        "lib/bookshelf_stack_display.lua",
    }
    for _, p in ipairs(files) do
        local s = read(p)
        assert(not s:find(":scale(", 1, true), p .. " still calls Blitbuffer:scale")
        assert(s:find('require("lib/bookshelf_scale").nearest(', 1, true)
            or s:find("_scaleNearest(", 1, true), p .. " does not use Scale.nearest")
    end
    local S = read("lib/bookshelf_scale.lua")
    local cover = assert(S:match("\nfunction M%.cover%(.-\nend\n"))
    assert(cover:find("return M.nearest(src, w, h)", 1, true), "Scale.cover's fallback still scales in Lua")
end)

t.test("no Lua nearest-neighbour scale anywhere else in the plugin", function()
    local list = io.popen("ls lib/*.lua micromodules/*.lua main.lua 2>/dev/null")
    local n = 0
    for p in list:lines() do
        n = n + 1
        local s = read(p)
        if p ~= "lib/bookshelf_scale.lua" then
            assert(not s:find(":scale(", 1, true), p .. " calls Blitbuffer:scale; use Scale.nearest")
        end
    end
    list:close()
    assert(n > 100, "found the plugin's files (" .. n .. ")")
end)

t.test("no Blitbuffer: falls back on src:scale", function()
    local Scale = require("lib/bookshelf_scale")
    local fake = { scale = function(_s, w, h) return { w = w, h = h, by = "lua" } end }
    eq(Scale.nearest(fake, 3, 4).by, "lua")
end)

-- Real blitbuffer from here on.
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
-- A fresh copy of the module now that ffi/blitbuffer is loadable.
package.loaded["lib/bookshelf_scale"] = nil
local Scale = require("lib/bookshelf_scale")

local function need()
    if not BB then t.skip("needs KOReader's luajit and C blitter (KOREADER_DIR)") end
end

local seed = 1
local function fillrand(bb)
    seed = seed + 1
    math.randomseed(seed)
    local p = ffi.cast("uint8_t *", bb.data)
    for i = 0, tonumber(bb.stride) * bb.h - 1 do p[i] = math.random(0, 255) end
end

local function same(a, b)
    eq(b:getType(), a:getType(), "buffer type")
    eq(b:getWidth(), a:getWidth(), "width"); eq(b:getHeight(), a:getHeight(), "height")
    eq(b:getRotation(), a:getRotation(), "rotation"); eq(b:getInverse(), a:getInverse(), "inverse")
    eq(b:getAllocated(), a:getAllocated(), "allocated")
    local row = a:getWidth() * a:getBpp() / 8
    local pa, pb = ffi.cast("uint8_t *", a.data), ffi.cast("uint8_t *", b.data)
    for y = 0, a:getHeight() - 1 do
        if ffi.C.memcmp(pa + y * a.stride, pb + y * b.stride, row) ~= 0 then
            error("row " .. y .. " differs")
        end
    end
end

-- Runs Scale.nearest and fails if it fell back on the Lua loop, so a
-- silent fallback shows as a failure rather than as a pass.
local function nearestNoLua(src, w, h)
    local before = Scale._fallbacks
    local out = Scale.nearest(src, w, h)
    if Scale._fallbacks ~= before then error("fell back on Blitbuffer:scale", 0) end
    return out
end

local function check(ty, sw, sh, w, h, setup)
    local src = BB.new(sw, sh, ty)
    fillrand(src)
    if setup then setup(src) end
    local want = src:scale(w, h)
    local got = setup and Scale.nearest(src, w, h) or nearestNoLua(src, w, h)
    same(want, got)
    want:free(); got:free(); src:free()
end

local SIZES = {
    { "upscale",           259, 390, 462, 579 },
    { "downscale",         597, 901, 130, 195 },
    { "small thumbnail",   597, 901,  60,  90 },
    { "squash (width)",    300, 450, 210, 450 },
    { "stretch (height)",  300, 450, 300, 517 },
    { "squash (height)",   300, 450, 300, 371 },
    { "1 px strip",          1, 300,  40, 300 },
    { "1 px row",          300,   1, 300,  17 },
    { "odd up and down",    37,  50,  91,  23 },
    { "odd down and up",    91,  23,  37,  50 },
    { "same size",          45,  67,  45,  67 },
    { "to 1x1",             45,  67,   1,   1 },
}
local TYPES = BB and {
    { "BB8", BB.TYPE_BB8 }, { "BB8A", BB.TYPE_BB8A },
    { "RGB24", BB.TYPE_BBRGB24 }, { "RGB32", BB.TYPE_BBRGB32 },
} or { { "BB8" }, { "BB8A" }, { "RGB24" }, { "RGB32" } }

for _, ty in ipairs(TYPES) do
    for _, c in ipairs(SIZES) do
        t.test(ty[1] .. " " .. c[1] .. ": byte for byte what Blitbuffer:scale gives", function()
            need()
            check(ty[2], c[2], c[3], c[4], c[5])
        end)
    end
    t.test(ty[1] .. " rotated source: byte for byte", function()
        need()
        for rot = 1, 3 do
            check(ty[2], 120, 77, 50, 130, function(s) s:setRotation(rot) end)
            check(ty[2], 59, 31, 40, 20, function(s) s:setRotation(rot) end)
        end
    end)
    t.test(ty[1] .. " inverted source: falls back, byte for byte", function()
        need()
        check(ty[2], 120, 77, 50, 130, function(s) s:setInverse(1) end)
        -- and it really does fall back: the C path would ignore the flag
        local src = BB.new(20, 20, ty[2]); src:setInverse(1)
        assert(not pcall(nearestNoLua, src, 10, 10), "an inverted source took the C path")
        src:free()
    end)
end

t.test("random sizes, every type: byte for byte", function()
    need()
    math.randomseed(42)
    local types = { BB.TYPE_BB8, BB.TYPE_BB8A, BB.TYPE_BBRGB24, BB.TYPE_BBRGB32 }
    for _ = 1, 60 do
        local sw, sh = math.random(1, 80), math.random(1, 80)
        check(types[math.random(1, 4)], sw, sh, math.random(1, 120), math.random(1, 120))
    end
end)

t.test("no C blitter in use: falls back, byte for byte", function()
    need()
    BB:setUseCBB(false)
    local ok, err = pcall(function()
        local src = BB.new(30, 40, BB.TYPE_BB8); fillrand(src)
        assert(not pcall(nearestNoLua, src, 10, 10), "took the C path with the C blitter off")
        same(src:scale(17, 23), Scale.nearest(src, 17, 23))
    end)
    BB:setUseCBB(true)
    assert(ok, err)
end)

t.test("an unchecked type (BB4) falls back", function()
    need()
    local src = BB.new(30, 40, BB.TYPE_BB4)
    assert(not pcall(nearestNoLua, src, 10, 10), "BB4 took the C path")
end)

t.done()
