--[[--
The last few shelf pages a page turn left, kept so turning back to one costs
no rebuild: its row widgets as built (their own render caches with them) and
the page state the build set on the shelf (where the next page starts, the
books shown, the badges). A page turn back and forth is the common case this
serves; one that builds a page from nothing is unchanged.

The cache is only ever right between plain page turns. Anything else that
changes a shelf (a rebuild, a refresh of covers or statuses, a setting, the
selection, a non-turn swap) clears it, and the key carries what a page shows
(the shelf, the drill, the cursor, the items, the data generation, night
mode, the geometry), so a stale page is a miss, never a hit.

  local PageCache = require("lib/bookshelf_page_cache")
  local pc = PageCache.new()
  PageCache.put(pc, { key = k, rows = rows, state = state })
  local e = PageCache.take(pc, k)   -- removed from the cache: it is live again
  PageCache.clear(pc)               -- frees every kept page
]]

local M = {}

-- Six pages: the one just left, the one built ahead of the next turn, and
-- the pages of the shelves switched away from (each switch also builds the
-- new shelf's next page ahead, so four left room for one other shelf).
-- Each holds its row widgets and their renders; a turn's page its pixels
-- too (2 MB on a PW5), a page kept by a switch none.
M.MAX = 6

-- Off switch, for tests and the rig's comparison runs.
M.enabled = true

-- Kept pages are a convenience, so they only hold memory the system has to
-- spare: below this much available the oldest pixel copies go first, then
-- the oldest pages. MAX stays the ceiling. A pixel copy is 2 MB on a PW5 but
-- about 6 MB on a 32-bit colour screen (issue 658: a Clara Colour rose
-- 6-10 MB a swipe until the cache was full).
M.MIN_FREE_BYTES = 64 * 1024 * 1024
M.MIN_FREE_SHARE = 0.10

-- memInfo() -> available, total in bytes, or nil when unknown (off Linux,
-- tests): then nothing is dropped for memory. KOReader's util.calcFreeMem
-- reads /proc/meminfo, with the MemAvailable fallback for old kernels.
function M.memInfo()
    local ok, util = pcall(require, "util")
    if not (ok and type(util) == "table" and util.calcFreeMem) then return nil end
    local ok2, avail, total = pcall(util.calcFreeMem)
    if ok2 and tonumber(avail) and tonumber(total) and total > 0 then return avail, total end
    return nil
end

-- shortBy() -> bytes below the floor, or nil when there is room (or no
-- telling).
local function shortBy()
    local avail, total = M.memInfo()
    if not avail then return nil end
    local need = math.max(M.MIN_FREE_BYTES, total * M.MIN_FREE_SHARE) - avail
    return need > 0 and need or nil
end

local function pxBytes(px)
    local bb = px and px.bb
    if not bb then return 0 end
    local ok, n = pcall(function() return bb:getWidth() * bb:getHeight() * bb:getBpp() / 8 end)
    return ok and tonumber(n) or 0
end

function M.new()
    return { list = {} }
end

local function free(entry)
    for _i, w in ipairs(entry.rows or {}) do
        if w and w.free then pcall(function() w:free() end) end
    end
    entry.rows = nil
    if entry.px and entry.px.bb and entry.px.bb.free then pcall(function() entry.px.bb:free() end) end
    entry.px = nil
end
M._free = free

-- take(pc, key) -> the entry kept under key, removed from the cache; nil on
-- a miss (or with the cache switched off).
function M.take(pc, key)
    if not (pc and key and M.enabled) then return nil end
    for i, e in ipairs(pc.list) do
        if e.key == key then
            table.remove(pc.list, i)
            return e
        end
    end
    return nil
end

-- has(pc, key) -> true when a page is kept under key (left in the cache).
function M.has(pc, key)
    if not (pc and key and M.enabled) then return false end
    for _i, e in ipairs(pc.list) do
        if e.key == key then return true end
    end
    return false
end

-- put(pc, entry): keep entry (newest first); the oldest beyond MAX is freed.
-- An entry under a key already kept replaces it.
function M.put(pc, entry)
    if not (pc and entry and entry.key and M.enabled) then
        if entry then free(entry) end
        return
    end
    for i = #pc.list, 1, -1 do
        if pc.list[i].key == entry.key then
            free(table.remove(pc.list, i))
        end
    end
    table.insert(pc.list, 1, entry)
    while #pc.list > M.MAX do
        free(table.remove(pc.list))
    end
    M._fitMemory(pc)
end

-- _fitMemory(pc): drop what the cache keeps, oldest first, until the system
-- has its floor available again: pixel copies first (their size is known,
-- and the page can still be shown from its rows), then whole pages, asking
-- again after each, since what a page's rows held is not known.
function M._fitMemory(pc)
    local need = shortBy()
    if not need then return end
    for i = #pc.list, 1, -1 do
        local e = pc.list[i]
        if e.px then
            need = need - pxBytes(e.px)
            if e.px.bb and e.px.bb.free then pcall(function() e.px.bb:free() end) end
            e.px = nil
            if need <= 0 then return end
        end
    end
    while #pc.list > 0 do
        free(table.remove(pc.list))
        if not shortBy() then return end
    end
end

-- clear(pc): free every kept page.
function M.clear(pc)
    if not pc then return end
    for _i, e in ipairs(pc.list) do free(e) end
    pc.list = {}
end

function M.size(pc) return pc and #pc.list or 0 end

return M
