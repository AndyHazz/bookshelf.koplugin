-- tests/_test_spine_render_cache.lua
-- The spine slots' render cache (lib/bookshelf_spine_shelf): a byte budget,
-- oldest out first. Leaned renders (Untidy shelf > Leaning books) are kept
-- beside their books' upright renders, so they get an allowance of their
-- own on top of the cap, up to a quarter of it: the uprights keep the share
-- they have with leaning off, and a turn back to a page leaning books are
-- on finds its uprights still cached. With leaning off nothing changes.
--
-- Driven through the module's own cache functions (upvalues), with buffers
-- that only know their size.
--
-- Usage (from plugin root): lua tests/_test_spine_render_cache.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
for _, n in ipairs({ "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
                     "ui/widget/overlapgroup", "ui/widget/verticalgroup",
                     "ui/widget/verticalspan" }) do
    package.loaded[n] = package.loaded[n] or F.Widget
end
local SS = require("lib/bookshelf_spine_shelf")
F.configure(SS)

local put = F.upvalue(SS._SpineBookSlot._leanedRender, "_renderCachePut")
local cache = F.upvalue(put, "_render_cache")
local order = F.upvalue(put, "_render_order")
local CAP = 5 * 1024 * 1024        -- RENDER_CACHE_MAX_BYTES, no wallpaper
local KB100 = 1024 * 100

-- A buffer of w x h bytes (grey) that notes when it is freed.
local freed = {}
local function buf(name, w, h)
    return { getType = function() return 1 end, getWidth = function() return w end,
             getHeight = function() return h end, free = function() freed[#freed + 1] = name end }
end
local function reset()
    SS.has_wallpaper = false
    SS.forgetLooks()
    freed = {}
end
local function leanBytes()
    local ok, n = pcall(F.upvalue, put, "_render_lean_bytes")
    return ok and n or 0
end
local function cachedBytes(pred)
    local n = 0
    for k, b in pairs(cache) do
        if pred(k) then n = n + b:getWidth() * b:getHeight() end
    end
    return n
end
local function isLean(k) return k:find("|lean", 1, true) ~= nil end

t.test("leaned renders do not push uprights out, within a quarter of the cap", function()
    reset()
    -- 51 uprights of 100 KB fill the 5 MB cap with 20 KB to spare.
    for i = 1, 51 do put("/u" .. i .. "|up", buf("u" .. i, 1024, 100)) end
    eq(#freed, 0, "the uprights fit")
    -- Leaned renders up to a quarter of the cap: every upright stays.
    local quarter = math.floor(CAP / 4 / KB100)       -- 12
    for i = 1, quarter do put("/u" .. i .. "|up|lean1.500", buf("l" .. i, 1024, 100), true) end
    eq(#freed, 0, "a leaned render within the allowance pushed an upright out")
    eq(leanBytes(), quarter * KB100, "the leaned bytes are counted")
    -- Past it, the oldest goes first again, upright or not.
    put("/u13|up|lean1.500", buf("l13", 1024, 100), true)
    put("/u14|up|lean1.500", buf("l14", 1024, 100), true)
    eq(freed[1], "u1", "past the allowance the oldest goes first")
    eq(#freed, 1)
    for i = 15, 30 do put("/u" .. i .. "|up|lean1.500", buf("l" .. i, 1024, 100), true) end
    for i = 1, #freed do eq(freed[i], "u" .. i, "oldest first") end
    eq(leanBytes(), cachedBytes(isLean), "the tally is what is cached")
    reset()
end)

t.test("the leaned tally follows every way a render leaves the cache", function()
    reset()
    put("/a|up", buf("a", 100, 10))
    put("/a|up|lean1.500", buf("al", 100, 20), true)
    put("/b|up", buf("b", 100, 10))
    put("/b|up|lean-1.200", buf("bl", 100, 30), true)
    eq(leanBytes(), 5000)
    -- Put again under the same key: counted once.
    put("/b|up|lean-1.200", buf("bl2", 100, 30), true)
    eq(leanBytes(), 5000, "a render put again is counted once")
    SS.invalidateRender("/a")
    eq(leanBytes(), 3000, "invalidateRender")
    eq(leanBytes(), cachedBytes(isLean))
    -- Eviction: fill past the cap with uprights until the leaned one goes.
    for i = 1, 70 do put("/f" .. i .. "|up", buf("f" .. i, 1024, 100)) end
    eq(cache["/b|up|lean-1.200"], nil, "evicted")
    eq(leanBytes(), 0, "eviction")
    put("/c|up|lean2.000", buf("cl", 100, 10), true)
    eq(leanBytes(), 1000)
    SS.forgetLooks()
    eq(leanBytes(), 0, "forgetLooks")
    eq(#order, 0)
    reset()
end)

t.test("a render put again keeps one place in the order", function()
    reset()
    put("/x|up", buf("x1", 1024, 100))
    put("/y|up", buf("y", 1024, 100))
    put("/x|up", buf("x2", 1024, 100))
    eq(#order, 2, "one place each")
    eq(order[#order], "/x|up", "put again, it is the newest")
    -- 51 renders of 100 KB fit the cap; the 52nd sends the oldest, y.
    for i = 1, 49 do put("/z" .. i .. "|up", buf("z" .. i, 1024, 100)) end
    freed = {}
    put("/z50|up", buf("z50", 1024, 100))
    eq(freed[1], "y", "the oldest render went first")
    assert(cache["/x|up"], "the render put again was dropped early")
    eq(#freed, 1)
    reset()
end)

-- With leaning off: the renders freed, in order, for a fixed run of puts of
-- varied sizes over the cap, with and without a wallpaper, as before the
-- allowance (recorded at 0e8e6bf7; re-recorded when a render put again
-- began keeping one place in the order, which only moves those).
local GOLDEN = {
    "o12,o21,o29,o44,o46,o1,o2,o3,o4,o5,o6,o7,o8,o9,o10,o63,o11,o67,o13,o14,o15,o16,o17,o18,o19,o20,o22,o23,o80,o21b,o24,o25,o26,o27,o28,o30,o31,o32,o33,o90,o34,o35,o36,o37,o38,o39,o40,o41,o42,o97,o43,o45,o44b,o47,o48,o49,o50,o51,o52,o53,o54,o55,o56,o113,o57,o58,o59,o60,o61,o62,o114,o64,o65,o66,o68,o69,o67b,o70,o71,o72,o73,o131,o74,o75,o76,o77,o136,o78,o79,o81",
    "56",
    "o12,o21,o29,o44,o46,o63,o67,o80,o1,o2,o3,o4,o5,o6,o7,o8,o9,o90,o10,o11,o13,o14,o15,o16,o17,o18,o19,o97,o20,o22,o23,o21b,o24,o25,o26,o27,o28,o30,o31,o113,o32,o33,o34,o35,o36,o37,o38,o114,o39,o40,o41,o42,o43,o45,o44b,o47,o48,o49,o131,o50,o51,o52,o53,o136,o54,o55,o56",
    "79",
}
local function offRun()
    local out = {}
    for _, wall in ipairs({ false, true }) do
        reset()
        SS.has_wallpaper = wall
        for i = 1, 140 do
            local w = 300 + (i * 37) % 900
            put("/o" .. i .. "|up", buf("o" .. i, w, 100 + (i * 13) % 50))
            if i % 17 == 0 then SS.invalidateRender("/o" .. (i - 5)) end
            if i % 23 == 0 then put("/o" .. (i - 2) .. "|up", buf("o" .. (i - 2) .. "b", w, 90)) end
        end
        out[#out + 1] = table.concat(freed, ",")
        out[#out + 1] = tostring(#order)
    end
    reset()
    return out
end

t.test("leaning off, the cache evicts as it did", function()
    if os.getenv("GEN") then
        for _, s in ipairs(offRun()) do print(("    %q,"):format(s)) end
        return
    end
    local got = offRun()
    eq(#got, #GOLDEN)
    for i = 1, #GOLDEN do eq(got[i], GOLDEN[i], "run " .. i) end
    eq(leanBytes(), 0, "nothing leaned is counted")
end)

t.done()
