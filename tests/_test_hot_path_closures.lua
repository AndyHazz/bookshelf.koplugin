-- tests/_test_hot_path_closures.lua
-- Helpers that run for every book a page lays out, or every spacing a paint
-- works out, made a new function on each call (pcall over a closure). Each
-- one is garbage, and under LuaJIT a trace that reaches it is abandoned
-- ("NYI: bytecode 51", closure creation): the PW5's trace census counted
-- some 200 such aborts in lib/bookshelf_manga and 140 in lib/bookshelf_space
-- in four minutes of paging. They now call pcall on the function itself.
--
-- Measured as memory: with the collector stopped, the calls must not grow
-- the heap by anything like a closure a call. Runs under lua and luajit.
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local store = {}
package.loaded["lib/bookshelf_settings_store"] = {
    nilOrTrue = function(k) return store[k] ~= false end,
}
local rtl_answer = { ["/manga.cbz"] = true }
package.loaded["lib/bookshelf_published"] = {
    rtl = function(b) return rtl_answer[b.filepath] or false end,
}
local screen = {}
function screen:getWidth() return 1236 end
function screen:getHeight() return 1648 end
function screen:scaleBySize(px) return math.ceil(px * 2.06) end
package.loaded["device"] = { screen = screen }

local Manga = dofile("lib/bookshelf_manga.lua")
local Space = dofile("lib/bookshelf_space.lua")

local N = 20000
-- grown(fn) -> KB the heap grew by over N calls, the collector stopped.
local function grown(fn)
    for _i = 1, 100 do fn() end          -- anything made once, made now
    collectgarbage("collect")
    collectgarbage("stop")
    local before = collectgarbage("count")
    for _i = 1, N do fn() end
    local after = collectgarbage("count")
    collectgarbage("restart")
    return after - before
end
-- A closure a call grew it by well over 1 MB (1.5-6 MB measured).
local LIMIT_KB = 64

local manga = { filepath = "/manga.cbz" }
local book = { filepath = "/book.epub" }
local box = { _series_box = true, books = { manga, { filepath = "/m2.cbz" } } }
rtl_answer["/m2.cbz"] = true

t.test("the answers are what they were", function()
    eq(Manga.enabled(), true)
    eq(Manga.rtl(manga), true)
    eq(Manga.rtl(book), false)
    eq(Manga.rtl(box), true)
    eq(Manga.rtl({ reads_rtl = true }), true)
    store.manga_detect = false
    eq(Manga.enabled(), false)
    eq(Manga.rtl(manga), false)
    store.manga_detect = nil
    -- a store or reader that throws reads as "no"
    local S = package.loaded["lib/bookshelf_settings_store"]
    local real = S.nilOrTrue
    S.nilOrTrue = function() error("boom") end
    eq(Manga.enabled(), false)
    S.nilOrTrue = real
    local P = package.loaded["lib/bookshelf_published"]
    local prtl = P.rtl
    P.rtl = function() error("boom") end
    eq(Manga.rtl(manga), false)
    eq(Manga.rtl(box), false)
    P.rtl = prtl
    eq(Space.px(10), 21)
end)

t.test("Manga.enabled and Manga.rtl make nothing per call", function()
    local kb = grown(function() Manga.enabled(); Manga.rtl(manga); Manga.rtl(book) end)
    assert(kb < LIMIT_KB, string.format("heap grew %.0f KB over %d calls", kb, N))
end)

t.test("a series box's direction makes nothing per call", function()
    local kb = grown(function() Manga.rtl(box) end)
    assert(kb < LIMIT_KB, string.format("heap grew %.0f KB over %d calls", kb, N))
end)

t.test("Space.px makes nothing per call", function()
    local kb = grown(function() Space.px(10) end)
    assert(kb < LIMIT_KB, string.format("heap grew %.0f KB over %d calls", kb, N))
end)

t.done()
