-- lib/bookshelf_scale.lua
-- Scale.cover(src, w, h) -> a new w x h copy of a cover; src is untouched.
--
-- Two scalers, each cheaper for a different job. Nearest neighbour
-- (M.nearest below) costs by the OUTPUT; MuPDF's follows the SOURCE (10-14 ms
-- for a 597x901 cover, whatever the target). So MuPDF for a downscale to more
-- than a twentieth of the source, nearest neighbour for a small thumbnail --
-- and for every upscale, the direction MuPDF is documented to corrupt on
-- Kindle. (The crossover was measured against Blitbuffer:scale's Lua loop,
-- ~0.4 us an output pixel on a PW5; M.nearest is cheaper still.)
local M = {}

-- MuPDF once the output is more than 1/RATIO of the source (the measured
-- crossover: a 597x901 cover breaks even near a 130x195 target).
local RATIO = 20

local Mupdf -- nil = not tried, false = unavailable

function M.cover(src, w, h)
    w, h = math.floor(w), math.floor(h)
    local sw, sh = src:getWidth(), src:getHeight()
    if w <= sw and h <= sh and w * h * RATIO > sw * sh then
        if Mupdf == nil then
            local ok, m = pcall(require, "ffi/mupdf")
            Mupdf = ok and m or false
        end
        if Mupdf then
            local ok, out = pcall(Mupdf.scaleBlitBuffer, src, w, h)
            if ok and out then return out end
        end
    end
    return M.nearest(src, w, h)
end

-- Scale.nearest(src, w, h) -> exactly what src:scale(w, h) returns, built
-- from the C blitter instead of Blitbuffer:scale's per-pixel Lua loop.
--
-- Nearest neighbour picks source column floor(x * sw / w) for output column
-- x (and the same for rows), so the output is runs of whole source columns
-- and rows: each run of output columns that reads consecutive source
-- columns is one blitFrom of a rectangle, and so is each run of rows. A
-- repeated row (an upscale) is a plain copy of the finished row before it.
--
-- Falls back on src:scale whenever the C blitter would not give the same
-- bytes: no C blitter, an inverted source (Android's C blit ignores the
-- invert flag that Blitbuffer:scale honours), a type this has not been
-- checked against, or anything that is not a real blitbuffer.
local BB, ffi -- nil = not tried, false = unavailable
local NEAREST_TYPES -- types checked byte for byte against Blitbuffer:scale

local function _cblit()
    if BB == nil then
        local ok_b, b = pcall(require, "ffi/blitbuffer")
        local ok_f, f = pcall(require, "ffi")
        if ok_b and ok_f and type(b) == "table" and b.has_cblitbuffer
                and b.TYPE_BB8 and b.TYPE_BB8A and b.TYPE_BBRGB24 and b.TYPE_BBRGB32 then
            BB, ffi = b, f
            NEAREST_TYPES = { [b.TYPE_BB8] = 1, [b.TYPE_BB8A] = 2,
                              [b.TYPE_BBRGB24] = 3, [b.TYPE_BBRGB32] = 4 }
        else
            BB = false
        end
    end
    return BB
end

-- First output index of each run whose source indexes are consecutive:
-- calls fn(out_start, src_start, run_length) once per run.
local function _runs(n_out, n_src, fn)
    local i = 0
    while i < n_out do
        local s = math.floor(i * n_src / n_out)
        local j = i + 1
        while j < n_out and math.floor(j * n_src / n_out) == s + (j - i) do
            j = j + 1
        end
        fn(i, s, j - i)
        i = j
    end
end

local function _nearest(src, w, h)
    local sw, sh = src:getWidth(), src:getHeight()
    local ty = src:getType()
    local bpp = NEAREST_TYPES[ty]
    if h >= sh then
        -- Columns into a w x sh buffer (straight into the output when the
        -- height stays), then each output row is a copy of its source row.
        local dst = BB.new(w, h, ty)
        local cols = (h == sh) and dst or BB.new(w, sh, ty)
        _runs(w, sw, function(x, sx, n)
            cols:blitFrom(src, x, 0, sx, 0, n, sh)
        end)
        if cols ~= dst then
            local row = w * bpp
            local dp = ffi.cast("uint8_t *", dst.data)
            local cp = ffi.cast("uint8_t *", cols.data)
            local ds, cs = tonumber(dst.stride), tonumber(cols.stride)
            for y = 0, h - 1 do
                ffi.copy(dp + y * ds, cp + math.floor(y * sh / h) * cs, row)
            end
            cols:free()
        end
        return dst
    end
    -- A shorter output: rows first (fewer of them to carry through the
    -- column pass), straight into the output when the width stays.
    local dst = BB.new(w, h, ty)
    local rows = (w == sw) and dst or BB.new(sw, h, ty)
    _runs(h, sh, function(y, sy, n)
        rows:blitFrom(src, 0, y, 0, sy, sw, n)
    end)
    if rows ~= dst then
        _runs(w, sw, function(x, sx, n)
            dst:blitFrom(rows, x, 0, sx, 0, n, h)
        end)
        rows:free()
    end
    return dst
end

function M.nearest(src, w, h)
    if type(src) == "cdata" and _cblit() and type(w) == "number" and type(h) == "number"
            and w >= 1 and h >= 1 and w == math.floor(w) and h == math.floor(h) then
        local ok_c, usable = pcall(function()
            return src:canUseCbb() and src:getInverse() == 0
                and NEAREST_TYPES[src:getType()] ~= nil
                and src:getWidth() >= 1 and src:getHeight() >= 1
        end)
        if ok_c and usable then
            local ok, out = pcall(_nearest, src, w, h)
            if ok and out then return out end
        end
    end
    M._fallbacks = M._fallbacks + 1
    return src:scale(w, h)
end
M._fallbacks = 0 -- for the tests: how often nearest fell back on the Lua loop

return M
