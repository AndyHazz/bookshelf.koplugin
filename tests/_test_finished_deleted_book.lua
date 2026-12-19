-- tests/_test_finished_deleted_book.lua
-- The Reddit report's exact path, end to end: a book is finished, its file is
-- deleted, and KOReader keeps it in reading history (ReadHistory:fileDeleted
-- dims the entry rather than removing it). Reading goals then asks
-- Repo.readProgress about that history entry; with no sidecar left, the read
-- has no status. That must leave the finished record alone: the book counts on
-- the first refresh AND on every later one, and %books_read keeps it.
--
-- Repo.readProgress, finishedOn, _ledgerSeen and _finishedEntry are the real
-- functions, lifted out of the repository source; only KOReader is faked.
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

-- The finished-books half of the facts store, in memory.
local store = {}
package.loaded["lib/bookshelf_book_facts_db"] = {
    finishedRows = function()
        local out = {}
        for _k, r in pairs(store) do out[#out + 1] = { key = r.key, fp = r.fp, on = r.on } end
        return out
    end,
    finishedKeyFor = function(fp)
        for k, r in pairs(store) do if r.fp == fp then return k end end
    end,
    finishedRow = function(key) return store[key] end,
    putFinished = function(key, fp, on)
        local r = store[key]
        if r and r.fp == fp and r.on == on then return false end
        store[key] = { key = key, fp = fp, on = on }
        return true
    end,
    dropFinished = function(key) store[key] = nil end,
    flushSoon = function() end,
}

-- The disk: files, and the sidecars beside them.
local files, sidecars = {}, {}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(fp, what)
        if not files[fp] then return nil end
        if what == "mode" then return "file" end
        return { mode = "file" }
    end,
}
local docsettings = {
    open = function(_self, fp)
        local sc = sidecars[fp]
        return { readSetting = function(_s, k) return sc and sc[k] end }
    end,
}
package.loaded["lib/bookshelf_spine_shelf"] = { shownPages = function() return nil end }

local src = io.open("lib/bookshelf_book_repository.lua"):read("*a")
local function body(name)
    local b = src:match("\n(function Repo%." .. name .. "%(.-\nend)\n")
    assert(b, name .. " moved")
    return b
end
local Repo = { _md5_memo = {} }
local env = setmetatable({
    Repo = Repo,
    _progress_cache = {},
    _finished_on = {},
    getDocSettings = function() return docsettings end,
    _isRemotePath = function() return false end,
    _stablePagesOn = function() return false end,
    _writeProgressCache = function() end,
    pageCountFromFilename = function() return nil end,
}, { __index = _G })
for _i, n in ipairs({ "readProgress", "finishedOn", "_ledgerSeen", "_finishedEntry" }) do
    assert(load(body(n), n, "t", env))()
end
Repo._progressFacts = function() return nil end   -- no cached progress
Repo._sidecarMd5 = function(fp)
    local sc = sidecars[fp]
    return sc and sc.partial_md5_checksum or nil
end
package.loaded["lib/bookshelf_book_repository"] = Repo

local now = os.time()
local today = os.date("%Y-%m-%d", now)
local hist = { { file = "/books/gone.epub", time = now } }
package.loaded["readhistory"] = { hist = hist }
package.loaded["lib/bookshelf_settings_store"] = { read = function(_k, d) return d end, save = function() end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ffi/util"] = { template = function(s) return s end }
local X = dofile("micromodules/reading_goal.lua")._test
assert(X.countFinishedBooks, "reading_goal exposes no countFinishedBooks hook")
local Ledger = require("lib/bookshelf_finished_ledger")

local now_t = os.date("*t", now)
local year_start = os.time{ year = now_t.year, month = 1, day = 1, hour = 0 }
local function goals()
    -- A later refresh: the progress cache has expired.
    env._progress_cache, env._finished_on = {}, {}
    local month, year = X.countFinishedBooks(now_t, year_start)
    return year, month
end

t.test("finished: counted while the file is there", function()
    files["/books/gone.epub"] = true
    sidecars["/books/gone.epub"] = { partial_md5_checksum = "g", percent_finished = 1,
        summary = { status = "complete", modified = today } }
    local year, month = goals()
    eq(year, 1); eq(month, 1)
    assert(store.g, "the finished book was not recorded")
end)

t.test("deleted, still in history: counted on the first refresh and every later one", function()
    files["/books/gone.epub"], sidecars["/books/gone.epub"] = nil, nil
    for i = 1, 3 do
        local year, month = goals()
        eq(year, 1, "refresh " .. i .. " lost the deleted book")
        eq(month, 1)
    end
    assert(store.g, "reading the deleted book's empty sidecar forgot it")
end)

t.test("deleted: %books_read keeps it", function()
    -- What _finishedCountWalked counts: the walk finds nothing for it now.
    eq(#Ledger.counted({}), 1)
end)

t.test("an unmounted card is the same as a deleted file", function()
    files["/sd/b.epub"] = true
    sidecars["/sd/b.epub"] = { partial_md5_checksum = "sd", summary = { status = "complete", modified = today } }
    Repo.readProgress("/sd/b.epub")
    files["/sd/b.epub"], sidecars["/sd/b.epub"] = nil, nil
    env._progress_cache = {}
    Repo.readProgress("/sd/b.epub")
    assert(store.sd, "a book on an unmounted card was forgotten")
end)

t.test("marked unread with the file there: forgotten", function()
    files["/books/r.epub"] = true
    sidecars["/books/r.epub"] = { partial_md5_checksum = "r", summary = { status = "complete", modified = today } }
    Repo.readProgress("/books/r.epub")
    assert(store.r)
    sidecars["/books/r.epub"].summary = { status = "reading", modified = today }
    env._progress_cache = {}
    Repo.readProgress("/books/r.epub")
    eq(store.r, nil)
end)

t.done()
