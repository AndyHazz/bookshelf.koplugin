-- lib/bookshelf_book_size.lua
-- A book's Size, from Arrange: a percentage of the size its shelf gives it,
-- kept per shelf as { [pose key] = pct } in the facts database
-- (lib/bookshelf_shelf_looks; the key a hand-set look uses: SpineShelf.poseKey). From MIN to MAX in steps of STEP; 100
-- is stored as nothing. The planner scales the book's height and thickness
-- by it, held to the row (SpineShelf.plan); it wins over Book sizes. On its
-- own so Arrange can read it without the spine planner.
local M = {}

M.MIN, M.MAX, M.STEP = 70, 130, 5

-- pct(sizes, key) -> the book's Size: 100 when unset or not a number, else
-- held to MIN..MAX.
function M.pct(sizes, key)
    local v = type(sizes) == "table" and key ~= nil and tonumber(sizes[key]) or nil
    if not v then return 100 end
    return math.max(M.MIN, math.min(M.MAX, v))
end

-- scale(sizes, key) -> the factor the book is scaled by, or nil for its
-- usual size.
function M.scale(sizes, key)
    local p = M.pct(sizes, key)
    if p == 100 then return nil end
    return p / 100
end

-- snap(pct) -> pct rounded to a STEP and held to MIN..MAX.
function M.snap(pct)
    pct = math.floor((tonumber(pct) or 100) / M.STEP + 0.5) * M.STEP
    return math.max(M.MIN, math.min(M.MAX, pct))
end

return M
