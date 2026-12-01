-- tests/_test_finished_ledger.lua
-- Finished books keep counting after the file is deleted (a Reddit report:
-- deleted books vanished from Bookshelf's "books read" counts, while
-- KOReader's statistics, and Bookshelf's own reading time, kept them).
--
-- Both counts (Reading goals' books this month / year, and %books_read) were
-- built from what is on disk now: reading history plus each sidecar's status,
-- or a walk of the library. KOReader's statistics database has no finished
-- flag, so Bookshelf keeps a small record of the books it has seen finished,
-- keyed by the checksum KOReader's statistics key books by, and a book whose
-- file has gone still counts from it.
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

-- A facts store in memory: the finished-books half of
-- lib/bookshelf_book_facts_db, which _test_book_facts_db drives for real.
local store, writes = {}, 0
package.loaded["lib/bookshelf_book_facts_db"] = {
    finishedRows = function()
        local out = {}
        for _k, r in pairs(store) do out[#out + 1] = { key = r.key, fp = r.fp, on = r.on } end
        table.sort(out, function(a, b) return a.key < b.key end)
        return out
    end,
    finishedKeyFor = function(fp)
        for k, r in pairs(store) do if r.fp == fp then return k end end
    end,
    finishedRow = function(key) return store[key] end,
    putFinished = function(key, fp, on)
        local r = store[key]
        if r and r.fp == fp and r.on == on then return false end
        store[key] = { key = key, fp = fp, on = on }; writes = writes + 1
        return true
    end,
    dropFinished = function(key)
        if store[key] then store[key] = nil; writes = writes + 1 end
    end,
    flushSoon = function() end,
}
local L = require("lib/bookshelf_finished_ledger")
local function reset() store, writes = {}, 0 end
local gone = {}
local function exists(fp) return not gone[fp] end
L._exists = exists   -- the ledger's own file check, for seen()
local function keys(list)
    local out = {}
    for _i, e in ipairs(list) do out[#out + 1] = e.key end
    table.sort(out)
    return table.concat(out, ",")
end

t.test("a book seen finished is recorded under its checksum, once", function()
    reset()
    L.seen("/a.epub", "complete", "md5a", "2026-03-01")
    L.seen("/a.epub", "finished", "md5a", "2026-03-01")
    eq(writes, 1, "an unchanged record was written again")
    eq(store.md5a and store.md5a.fp, "/a.epub")
    eq(store.md5a.on, "2026-03-01")
end)

t.test("a book seen not finished any more is forgotten", function()
    reset()
    L.seen("/a.epub", "complete", "md5a", "2026-03-01")
    L.seen("/a.epub", "reading", "md5a", "2026-03-04")
    eq(store.md5a, nil, "a book marked unread still counts as finished")
end)

t.test("no sidecar read, no status: the record is left alone", function()
    reset()
    L.seen("/a.epub", "complete", "md5a", "2026-03-01")
    L.seen("/a.epub", nil, nil, nil)
    assert(store.md5a, "a book whose sidecar could not be read was forgotten")
end)

t.test("no finish date: none recorded, not today's", function()
    reset()
    L.seen("/old.epub", "complete", "md5o", nil)
    eq(store.md5o and store.md5o.on, nil)
end)

t.test("a checksum learned later replaces the path record; unread removes both", function()
    reset()
    L.seen("/p.epub", "complete", nil, "2026-01-02")
    L.seen("/p.epub", "complete", "md5p", "2026-01-02")
    eq(store["fp:/p.epub"], nil, "the path record was left beside the checksum one")
    assert(store.md5p)
    -- Both there (written by an older build): marking unread clears both.
    store["fp:/p.epub"] = { key = "fp:/p.epub", fp = "/p.epub", on = "2026-01-02" }
    L.seen("/p.epub", "reading", "md5p", "2026-01-03")
    eq(store["fp:/p.epub"], nil); eq(store.md5p, nil)
end)

t.test("two copies of one book: the record stays on the copy it has", function()
    reset(); gone = {}
    L.seen("/a/c.epub", "complete", "same", "2026-02-01")
    local w = writes
    L.seen("/b/c.epub", "complete", "same", "2026-02-01")
    L.seen("/a/c.epub", "complete", "same", "2026-02-01")
    L.seen("/b/c.epub", "complete", "same", "2026-02-01")
    eq(writes, w, "the two copies keep rewriting the record")
    eq(store.same.fp, "/a/c.epub")
end)

t.test("no checksum: keyed by the path", function()
    reset()
    L.seen("/n.pdf", "complete", nil, "2026-01-02")
    assert(store["fp:/n.pdf"], "a book with no checksum was not recorded")
end)

t.test("a deleted finished book still counts", function()
    reset(); gone = { ["/gone.epub"] = true }
    L.seen("/gone.epub", "complete", "md5g", "2026-02-02")
    L.seen("/here.epub", "complete", "md5h", "2026-02-03")
    local live = { { fp = "/here.epub", md5 = "md5h", on = "2026-02-03" } }
    eq(keys(L.counted(live, nil, exists)), "md5g,md5h")
end)

t.test("a recorded book whose file is still there counts only if the live pass does", function()
    reset(); gone = {}
    store.md5x = { key = "md5x", fp = "/x.epub", on = "2026-01-01" }
    eq(#L.counted({}, nil, exists), 0, "a present book was counted from the record")
end)

t.test("a moved book counts once", function()
    reset(); gone = { ["/old/m.epub"] = true }
    store.md5m = { key = "md5m", fp = "/old/m.epub", on = "2026-01-01" }
    local live = { { fp = "/new/m.epub", md5 = "md5m", on = "2026-01-01" } }
    eq(#L.counted(live, nil, exists), 1)
    L.seen("/new/m.epub", "complete", "md5m", "2026-01-01")
    eq(store.md5m.fp, "/new/m.epub", "the record does not follow the book")
end)

t.test("the same book under two paths counts once", function()
    reset(); gone = {}
    local live = {
        { fp = "/a/b.epub", md5 = "same", on = "2026-01-01" },
        { fp = "/c/b.epub", md5 = "same", on = "2026-04-01" },
    }
    local got = L.counted(live, nil, exists)
    eq(#got, 1)
    eq(got[1].on, "2026-04-01", "the later finish is the one that counts")
end)

t.test("no finish date: counts for lifetime", function()
    reset(); gone = { ["/nd.epub"] = true }
    L.seen("/nd.epub", "complete", "nd", nil)
    eq(#L.counted({}, nil, exists), 1)
end)

t.test("a filter keeps rows out before any file is looked at", function()
    reset()
    local looked = 0
    store.old = { key = "old", fp = "/old.epub", on = "2025-06-01" }
    store.new = { key = "new", fp = "/new.epub", on = "2026-06-01" }
    local got = L.counted({}, function(r) return r.on:sub(1, 4) == "2026" end,
        function() looked = looked + 1; return false end)
    eq(keys(got), "new"); eq(looked, 1)
end)

t.test("finished dates of every shape come out as YYYY-MM-DD", function()
    eq(L.dateOf("2026-03-04"), "2026-03-04")
    eq(L.dateOf(os.time{ year = 2025, month = 6, day = 1, hour = 12 }), "2025-06-01")
    eq(L.dateOf({ year = 2024, month = 2, day = 9 }), "2024-02-09")
    eq(L.dateOf(nil), nil); eq(L.dateOf("soon"), nil)
end)

-- Reading goals: books this month / year.
package.loaded["lib/bookshelf_settings_store"] = { read = function(_k, d) return d end, save = function() end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ffi/util"] = { template = function(s) return s end }
local X = dofile("micromodules/reading_goal.lua")._test
local function ts(y, m, d) return os.time{ year = y, month = m, day = d, hour = 12 } end
local NOW = { year = 2026, month = 10, day = 1 }
local YEAR_START = ts(2026, 1, 1) - 12 * 3600

t.test("goals: a book finished this year and deleted since still counts", function()
    local hist = { { file = "/here", time = ts(2026, 10, 1) } }
    local ledger = {
        md5Of = function(fp) return ({ ["/here"] = "h" })[fp] end,
        rows = {
            { key = "g1", fp = "/gone1", on = "2026-10-01" },   -- this month
            { key = "g2", fp = "/gone2", on = "2026-02-01" },   -- this year
            { key = "g3", fp = "/gone3", on = "2025-12-30" },   -- last year
            { key = "g4", fp = "/gone4" },                      -- no finish date
            { key = "h",  fp = "/here",  on = "2026-10-01" },   -- also live
        },
        exists = function(fp) return fp == "/here" end,
    }
    local month, year = X.countFinished(hist, NOW, YEAR_START,
        function() return "finished" end, function() return "2026-10-01" end, ledger)
    eq(year, 3, "deleted books dropped, last year's counted, or a live one twice")
    eq(month, 2)
end)

t.test("goals: one book under two paths in history counts once", function()
    local hist = { { file = "/a", time = ts(2026, 5, 1) }, { file = "/b", time = ts(2026, 5, 2) } }
    local _m, year = X.countFinished(hist, NOW, YEAR_START,
        function() return "finished" end, function() return "2026-05-01" end,
        { md5Of = function() return "same" end, rows = {}, exists = function() return true end })
    eq(year, 1)
end)

t.test("the counts are wired to the record", function()
    local repo = io.open("lib/bookshelf_book_repository.lua"):read("*a")
    local walked = repo:match("\nlocal function _finishedCountWalked%(%)\n(.-)\nend\n")
    assert(walked and walked:find("bookshelf_finished_ledger", 1, true),
        "%books_read does not count recorded finished books")
    local rp = repo:match("function Repo.readProgress%(filepath%)(.-)\nend\n")
    assert(rp and rp:find("Repo._ledgerSeen(", 1, true),
        "reading a sidecar does not record a finished book")
    local goal = io.open("micromodules/reading_goal.lua"):read("*a")
    local cfb = goal:match("local function countFinishedBooks%(now_t, since%)(.-)\nend\n")
    assert(cfb and cfb:find("bookshelf_finished_ledger", 1, true),
        "Reading goals does not count recorded finished books")
end)

t.done()
