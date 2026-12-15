-- lib/bookshelf_spine_colors.lua
-- Spine colors, a Spines shelf's choice (its Books page): where a spine's
-- colour comes from.
--
--   cover    the cover's own colour (the default; the plan's look as is)
--   rainbow  a full spectrum along each row
--   ombre    one colour, light at the row's start to dark at its end
--   random   a colour of its own for each book, from a palette, fixed by the
--            book's path so it is the same wherever and whenever it stands
--   one      every spine one colour
--
-- Applied per row, as the row is built (SpineShelf.rowWidget): the row is
-- what a reader sees as a run of colour, and only then are its books known.
-- A book's cover look is kept aside (_cover_look) and put back for "cover",
-- so the plan's cached entries never keep a colour the shelf has left.
-- Every colour is held at or under MAX_LUMA, the ceiling that keeps the
-- spines' light lettering legible (the same as a cover's colour), hue kept.
-- Face-out covers, shelf modules and spine-out series boxes (their spines
-- take the strip of the cover behind them) keep their own looks.
local M = {}

M.MODES = { "cover", "rainbow", "ombre", "random", "one" }
M.MAX_LUMA = 110
-- One color's and Ombre's starting colour when none is picked yet.
M.DEFAULT_HEX = "#2F5D8C"

-- Book-cloth colours for Random: deep enough for white lettering, apart
-- enough to tell neighbours apart (on a greyscale screen too: their lumas
-- spread over the band).
local PALETTE = {
    { 122, 30, 36 },   -- oxblood
    { 31, 52, 94 },    -- navy
    { 34, 84, 58 },    -- forest
    { 150, 112, 24 },  -- mustard
    { 22, 98, 104 },   -- teal
    { 88, 42, 96 },    -- plum
    { 150, 64, 30 },   -- rust
    { 70, 82, 96 },    -- slate
    { 96, 98, 40 },    -- olive
    { 58, 40, 30 },    -- walnut
    { 128, 88, 60 },   -- tan
    { 40, 40, 44 },    -- charcoal
}

local function luma(r, g, b) return 0.299 * r + 0.587 * g + 0.114 * b end

-- capped(r, g, b) -> r, g, b with luma at most MAX_LUMA, hue kept.
local function capped(r, g, b)
    local L = luma(r, g, b)
    if L > M.MAX_LUMA then
        local f = M.MAX_LUMA / L
        r, g, b = r * f, g * f, b * f
    end
    local function c(v) return math.floor(math.max(0, math.min(255, v)) + 0.5) end
    return c(r), c(g), c(b)
end

-- hsv(h, s, v) -> r, g, b (0..255); h in degrees.
local function hsv(h, s, v)
    h = (h % 360) / 60
    local i = math.floor(h)
    local f = h - i
    local p, q, u = v * (1 - s), v * (1 - s * f), v * (1 - s * (1 - f))
    local r, g, b
    if i == 0 then r, g, b = v, u, p
    elseif i == 1 then r, g, b = q, v, p
    elseif i == 2 then r, g, b = p, v, u
    elseif i == 3 then r, g, b = p, q, v
    elseif i == 4 then r, g, b = u, p, v
    else r, g, b = v, p, q end
    return r * 255, g * 255, b * 255
end

-- hueOf(look) -> degrees (0..360): a look's hue, for tests and anyone
-- comparing colours.
function M.hueOf(c)
    local r, g, b = c.r / 255, c.g / 255, c.b / 255
    local mx, mn = math.max(r, g, b), math.min(r, g, b)
    local d = mx - mn
    if d == 0 then return 0 end
    local h
    if mx == r then h = ((g - b) / d) % 6
    elseif mx == g then h = (b - r) / d + 2
    else h = (r - g) / d + 4 end
    return math.floor(h * 60 + 0.5) % 360
end

local function hexRGB(hex)
    hex = type(hex) == "string" and hex:match("^#?(%x%x%x%x%x%x)$")
    if not hex then hex = M.DEFAULT_HEX:sub(2) end
    return tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
end

local function pathHash(fp)
    local h = 5381
    fp = tostring(fp or "?")
    for i = 1, #fp do h = (h * 33 + fp:byte(i)) % 2147483647 end
    return h
end

-- colorAt(spec, i, n, fp) -> r, g, b: the i-th of n spines on a row.
function M.colorAt(spec, i, n, fp)
    local mode = spec.mode
    local t = (n > 1) and (i - 1) / (n - 1) or 0
    if mode == "rainbow" then
        -- Red through violet, not back to red: the row's ends differ.
        return capped(hsv(300 * t, 0.62, 0.78))
    elseif mode == "ombre" then
        -- The colour's hue, its luma stepped from the ceiling down to a
        -- deep shade.
        local r, g, b = hexRGB(spec.hex)
        local L = math.max(1, luma(r, g, b))
        local target = M.MAX_LUMA - (M.MAX_LUMA - 28) * t
        local f = target / L
        return capped(r * f, g * f, b * f)
    elseif mode == "random" then
        local c = PALETTE[pathHash(fp) % #PALETTE + 1]
        return capped(c[1], c[2], c[3])
    elseif mode == "one" then
        return capped(hexRGB(spec.hex))
    end
end

local function painted(e)
    return e and not e.face_out and not e.shelf_module and not e.series_box
end

-- apply(entries, first, last, spec): colour the row entries[first..last] by
-- spec = { mode = one of MODES, hex = "#RRGGBB" for ombre and one }, or
-- nil / mode "cover" for the covers' own colours. A stack's books count one
-- by one along the row.
function M.apply(entries, first, last, spec)
    local mode = spec and spec.mode
    local on = mode and mode ~= "cover"
    local books = {}
    for k = first, last do
        local e = entries[k]
        if e and e.stack and e.stack.books then
            for _, b in ipairs(e.stack.books) do books[#books + 1] = b end
            books[#books + 1] = e   -- the stack's own look: its top book's
        elseif painted(e) then
            books[#books + 1] = e
        end
    end
    -- The stack entry itself carries the top book's look; it takes the top
    -- book's colour rather than a place of its own.
    local placed, n = {}, 0
    for _, b in ipairs(books) do
        if not (b.stack and b.stack.books) then n = n + 1; placed[#placed + 1] = b end
    end
    local IC = require("lib/bookshelf_image_contrast")
    for i, b in ipairs(placed) do
        if b._cover_look == nil then b._cover_look = b.look or false end
        if on then
            local cover = b._cover_look or {}
            local r, g, bl = M.colorAt(spec, i, n, b.book and b.book.filepath)
            b.look = IC.spineLook({ r = r, g = g, b = bl, aspect = cover.aspect,
                                    sampled = true, flat_ramp = cover.flat_ramp }, M.MAX_LUMA)
        elseif b._cover_look ~= false then
            b.look = b._cover_look
        end
    end
    for _, b in ipairs(books) do
        if b.stack and b.stack.books then
            local top = b.stack.books[#b.stack.books]
            if b._cover_look == nil then b._cover_look = b.look or false end
            if on and top then b.look = top.look
            elseif b._cover_look ~= false then b.look = b._cover_look end
        end
    end
end

return M
