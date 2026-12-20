-- tests/_test_book_facts_db.lua
-- The per-book facts store, driven against REAL SQLite.
--
-- Stubbing the database would prove nothing: the claims worth making here are
-- about what SQLite does (upsert merging, a batched IN read, NULLing one
-- column and leaving its neighbours), so a fake would only assert my own
-- assumptions back at me.
--
-- Needs KOReader's tree for ljsqlite3, and ffi/loadlib must be required FIRST.
-- Skips cleanly under a plain interpreter so run.sh stays green:
--   /usr/lib/koreader/luajit tests/_test_book_facts_db.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local KO = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
local function have_koreader()
    local f = io.open(KO .. "/common/lua-ljsqlite3/init.lua", "r")
    if f then f:close(); return true end
    return false
end
if not have_koreader() then
    print("SKIP: no KOReader tree at " .. KO .. " (set KOREADER_DIR); needs real sqlite")
    os.exit(0)
end
package.path  = KO .. "/frontend/?.lua;" .. KO .. "/common/?.lua;"
             .. KO .. "/common/?/init.lua;" .. KO .. "/?.lua;" .. package.path
package.cpath = KO .. "/common/?.so;" .. KO .. "/libs/?.so;"
             .. KO .. "/?.so;" .. package.cpath
if not pcall(require, "ffi/loadlib") then
    print("SKIP: ffi/loadlib unavailable"); os.exit(0)
end
if not pcall(require, "lua-ljsqlite3/init") then
    print("SKIP: ljsqlite3 will not load here"); os.exit(0)
end

package.loaded["logger"] = { dbg=function() end, info=function() end,
                             warn=function() end, err=function() end }
local TMPDIR = os.getenv("TMPDIR") or "/tmp"
local DBDIR = TMPDIR .. "/bookshelf_facts_db_test"
-- The store lives in settings/bookshelf/ (lib/bookshelf_paths), which the
-- paths module makes once per session; a test that wipes it makes it again.
os.execute("rm -rf '" .. DBDIR .. "' && mkdir -p '" .. DBDIR .. "/bookshelf'")
package.loaded["datastorage"] = { getSettingsDir = function() return DBDIR end }

local Facts = require("lib/bookshelf_book_facts_db")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1 else
        fail = fail + 1
        io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n")
    end
end
local function fresh()
    Facts.close()
    -- The store lives in settings/bookshelf/ (lib/bookshelf_paths), which the
-- paths module makes once per session; a test that wipes it makes it again.
os.execute("rm -rf '" .. DBDIR .. "' && mkdir -p '" .. DBDIR .. "/bookshelf'")
    Facts.forgetMemo()
end

test("facts: a page count survives a flush and a reopen", function()
    fresh()
    Facts.put("/b/a.epub", { p = 312, psrc = "page-list" })
    Facts.flush()
    Facts.close()
    Facts.forgetMemo()          -- next read must come off disk, not memory
    local e = Facts.get("/b/a.epub")
    assert(e and e.p == 312, "got " .. tostring(e and e.p))
    assert(e.psrc == "page-list", "got " .. tostring(e and e.psrc))
end)

test("facts: a look and a count merge onto one row", function()
    fresh()
    Facts.put("/b/a.epub", { p = 100 })
    Facts.put("/b/a.epub", { r = 10, g = 20, b = 30, a = 1.5 })
    Facts.flush()
    Facts.forgetMemo()
    local e = Facts.get("/b/a.epub")
    assert(e.p == 100, "the count was lost when the look was written")
    assert(e.r == 10 and e.g == 20 and e.b == 30, "the look did not land")
    assert(math.abs((e.a or 0) - 1.5) < 0.001, "aspect lost: " .. tostring(e.a))
end)

test("facts: status and sidecar mtime round-trip", function()
    fresh()
    Facts.put("/b/a.epub", { s = "reading", sk = true, m = 1234 })
    Facts.flush()
    Facts.forgetMemo()
    local e = Facts.get("/b/a.epub")
    assert(e.s == "reading", "got " .. tostring(e.s))
    assert(e.sk == true, "status_known did not round-trip: " .. tostring(e.sk))
    assert(e.m == 1234, "got " .. tostring(e.m))
end)

test("facts: dropping a book removes it", function()
    fresh()
    Facts.put("/b/a.epub", { p = 1 })
    Facts.flush()
    Facts.drop("/b/a.epub")
    Facts.flush()
    Facts.forgetMemo()
    assert(Facts.get("/b/a.epub") == nil, "the row is still there")
end)

test("facts: prefetch serves a whole page from one read", function()
    fresh()
    local fps = {}
    for i = 1, 40 do
        local fp = string.format("/b/p%02d.epub", i)
        fps[#fps + 1] = fp
        Facts.put(fp, { p = i * 10 })
    end
    Facts.flush()
    Facts.forgetMemo()
    Facts.prefetch(fps)
    Facts.close()               -- nothing may touch the database after this
    for i = 1, 40 do
        local e = Facts.get(string.format("/b/p%02d.epub", i))
        assert(e and e.p == i * 10,
            "book " .. i .. " was not prefetched: " .. tostring(e and e.p))
    end
end)

test("facts: NO CAP - a library far past the old 1200 keeps every count", function()
    -- The bug this store exists to end: the settings-file version discarded
    -- the WHOLE table past 1200 entries, because it had to rewrite the file
    -- in full. An hour of scanning vanished, silently, on any large library.
    fresh()
    local N = 3000
    for i = 1, N do
        Facts.put(string.format("/b/%05d.epub", i), { p = i })
    end
    Facts.flush()
    Facts.forgetMemo()
    assert(Facts.countRows() == N, "expected " .. N .. " rows, got " .. tostring(Facts.countRows()))
    for _, i in ipairs({ 1, 1199, 1200, 1201, 2500, N }) do
        local e = Facts.get(string.format("/b/%05d.epub", i))
        assert(e and e.p == i, "book " .. i .. " lost its count")
    end
end)

test("facts: clearing page counts leaves the looks alone", function()
    fresh()
    Facts.put("/b/a.epub", { p = 300, psrc = "ncx", r = 1, g = 2, b = 3 })
    Facts.put("/b/b.epub", { p = 400, psrc = "render", r = 4, g = 5, b = 6 })
    Facts.flush()
    local n = Facts.clearPageCounts()
    assert(n == 2, "expected 2 counts cleared, got " .. tostring(n))
    Facts.forgetMemo()
    for _, fp in ipairs({ "/b/a.epub", "/b/b.epub" }) do
        local e = Facts.get(fp)
        assert(e, "the row itself should survive: " .. fp)
        assert(e.p == nil, fp .. " kept its count")
        assert(e.psrc == nil, fp .. " kept its count source")
        assert(e.r ~= nil, fp .. " lost its look, which reset must not touch")
    end
end)

test("facts: clearing looks leaves page counts and status alone (#537)", function()
    fresh()
    Facts.put("/b/a.epub", { p = 300, psrc = "ncx", r = 90, g = 90, b = 90, a = 1.5, s = "reading", sk = true })
    Facts.put("/b/b.epub", { p = 400, psrc = "render", r = 4, g = 5, b = 6 })
    Facts.put("/b/c.epub", { p = 500, psrc = "ncx" })
    Facts.flush()
    -- One look still only in memory, written after the last flush.
    Facts.put("/b/d.epub", { r = 7, g = 8, b = 9 })
    local n = Facts.clearLooks()
    assert(n == 3, "expected 3 looks cleared, got " .. tostring(n))
    for pass = 1, 2 do
        if pass == 2 then Facts.forgetMemo() end
        for _, fp in ipairs({ "/b/a.epub", "/b/b.epub", "/b/d.epub" }) do
            local e = Facts.get(fp)
            assert(not (e and e.r), fp .. " kept its look (pass " .. pass .. ")")
        end
        local a = Facts.get("/b/a.epub")
        assert(a and a.p == 300 and a.psrc == "ncx", "the page count went with the look")
        assert(a.s == "reading", "the cached status went with the look")
        assert(Facts.get("/b/c.epub").p == 500, "a book with no look lost its count")
    end
end)

test("facts: clearing counts on an empty store is a no-op, not an error", function()
    fresh()
    assert(Facts.clearPageCounts() == 0, "nothing to clear")
end)

test("facts: legacy spine_looks entries migrate in", function()
    fresh()
    local legacy = {
        ["/b/a.epub"] = { r = 1, g = 2, b = 3, a = 1.6, p = 250, s = "reading", sk = true, m = 99 },
        ["/b/b.epub"] = { r = 4, g = 5, b = 6 },
        ["/b/c.epub"] = { p = 111 },
        ["not a table"] = 5,
    }
    local n = Facts.migrateFrom(legacy)
    assert(n == 3, "expected 3 books migrated, got " .. tostring(n))
    Facts.flush()
    Facts.forgetMemo()
    local a = Facts.get("/b/a.epub")
    assert(a.p == 250 and a.r == 1 and a.s == "reading" and a.sk == true and a.m == 99,
        "the full legacy entry did not come across")
    assert(Facts.get("/b/b.epub").r == 4, "a look-only entry did not come across")
    assert(Facts.get("/b/c.epub").p == 111, "a count-only entry did not come across")
end)

test("facts: an unopenable database degrades instead of taking the shelf down", function()
    -- A failed open must never propagate: this plugin has already been bitten
    -- by a poisoned SQLite handle breaking an unrelated feature for a whole
    -- session. Reads answer nil, writes are kept in memory for the session.
    fresh()
    package.loaded["datastorage"] = {
        getSettingsDir = function() return "/proc/nonexistent/nope" end,
    }
    Facts.close()
    Facts.forgetMemo()
    local ok = pcall(function()
        Facts.put("/b/x.epub", { p = 7 })
        Facts.flush()
        local e = Facts.get("/b/x.epub")
        assert(e and e.p == 7, "the session memo should still answer")
    end)
    package.loaded["datastorage"] = { getSettingsDir = function() return DBDIR end }
    Facts.close()
    assert(ok, "an unopenable database must not throw")
end)

test("facts: false clears a field, absent leaves it alone", function()
    fresh()
    Facts.put("/b/a.epub", { p = 200, s = "reading", sk = true, r = 9 })
    Facts.flush()
    -- A sidecar that moved under us clears the cached STATUS only.
    Facts.put("/b/a.epub", { s = false, sk = false, m = false })
    Facts.flush()
    Facts.forgetMemo()
    local e = Facts.get("/b/a.epub")
    assert(e.s == nil, "status should have been cleared, got " .. tostring(e.s))
    assert(e.sk == nil, "status_known should have been cleared")
    assert(e.p == 200, "the page count is not the sidecar's to invalidate")
    assert(e.r == 9, "the look should be untouched")
end)

-- ── Highlight counts, for the quote of the day ─────────────────────────────

test("facts: a highlight count and its sidecar time survive a reopen", function()
    fresh()
    Facts.put("/b/q.epub", { hl = 9, hm = 1234 })
    Facts.put("/b/none.epub", { hl = 0, hm = 99 })
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    local e = Facts.get("/b/q.epub")
    assert(e and e.hl == 9 and e.hm == 1234, "the count was not kept: " .. tostring(e and e.hl))
    local found = Facts.highlightBooks()
    assert(found["/b/q.epub"] == 9, "a book with highlights is not listed")
    assert(found["/b/none.epub"] == nil, "a book without highlights is listed")
end)

test("facts: a count written this session is listed before a flush", function()
    fresh()
    Facts.put("/b/new.epub", { hl = 3, hm = 5 })
    assert(Facts.highlightBooks()["/b/new.epub"] == 3, "an unflushed count is missing")
end)

test("facts: an older database gains the highlight columns", function()
    fresh()
    Facts.close()
    local SQ3 = require("lua-ljsqlite3/init")
    local db = SQ3.open(DBDIR .. "/bookshelf/book_facts.sqlite3")
    db:exec([[CREATE TABLE book_facts (fp TEXT PRIMARY KEY, pages INTEGER, pages_src TEXT,
        r INTEGER, g INTEGER, b INTEGER, aspect REAL, status TEXT, status_known INTEGER,
        sidecar_mtime INTEGER);]])
    db:exec("INSERT INTO book_facts (fp, pages) VALUES ('/b/old.epub', 300);")
    db:close()
    Facts.forgetMemo()
    local e = Facts.get("/b/old.epub")
    assert(e and e.p == 300, "the old row was lost")
    Facts.put("/b/old.epub", { hl = 2, hm = 7 })
    Facts.flush(); Facts.forgetMemo()
    local e2 = Facts.get("/b/old.epub")
    assert(e2.hl == 2 and e2.p == 300, "the column was not added to the old table")
end)

test("facts: what readProgress read from a sidecar round-trips with its mtime", function()
    fresh()
    local U = string.char(31)
    local packed = table.concat({ "0.5", "reading", "", "320", "render", "12", "" }, U)
    Facts.put("/b/r.epub", { rp = packed, rpm = 99 })
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    local e = Facts.get("/b/r.epub")
    assert(e and e.rpm == 99 and e.rp == packed, tostring(e and e.rp))
    -- A page count written later leaves it alone.
    Facts.put("/b/r.epub", { p = 300 })
    Facts.flush(); Facts.forgetMemo()
    assert(Facts.get("/b/r.epub").rpm == 99)
end)

test("facts: a publication date and its file mtime round-trip; empty means looked", function()
    fresh()
    Facts.put("/b/p.epub", { pd = "1869-01-01", pdm = 42 })
    Facts.put("/b/none.epub", { pd = "", pdm = 7 })
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    local e = Facts.get("/b/p.epub")
    assert(e and e.pd == "1869-01-01" and e.pdm == 42, tostring(e and e.pd))
    local n = Facts.get("/b/none.epub")
    assert(n and n.pd == "" and n.pdm == 7, "an empty date must survive as looked-and-found-none")
    Facts.put("/b/p.epub", { p = 300 })
    Facts.flush(); Facts.forgetMemo()
    assert(Facts.get("/b/p.epub").pd == "1869-01-01", "a page count disturbed the date")
end)

test("facts: an older database gains the publication date columns", function()
    fresh()
    Facts.close()
    local SQ3 = require("lua-ljsqlite3/init")
    local db = SQ3.open(DBDIR .. "/bookshelf/book_facts.sqlite3")
    db:exec([[CREATE TABLE book_facts (fp TEXT PRIMARY KEY, pages INTEGER, pages_src TEXT,
        r INTEGER, g INTEGER, b INTEGER, aspect REAL, status TEXT, status_known INTEGER,
        sidecar_mtime INTEGER, highlights INTEGER, highlights_mtime INTEGER,
        rprog TEXT, rprog_mtime INTEGER);]])
    db:exec("INSERT INTO book_facts (fp, pages) VALUES ('/b/old.epub', 300);")
    db:close()
    Facts.forgetMemo()
    Facts.put("/b/old.epub", { pd = "2001" })
    Facts.flush(); Facts.forgetMemo()
    local e = Facts.get("/b/old.epub")
    assert(e and e.pd == "2001" and e.p == 300, "the column was not added to the old table")
end)

test("facts: publishedMap reads every stored date in one go, empty ones too", function()
    fresh()
    Facts.put("/b/p.epub", { pd = "1869-01-01", pdm = 42 })
    Facts.put("/b/none.epub", { pd = "", pdm = 7 })
    Facts.put("/b/pages.epub", { p = 300 })
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    local m = Facts.publishedMap()
    assert(m and m["/b/p.epub"] and m["/b/p.epub"].pd == "1869-01-01" and m["/b/p.epub"].pdm == 42,
        "a stored date is missing")
    assert(m["/b/none.epub"] and m["/b/none.epub"].pd == "", "a book read and found dateless must be known")
    assert(m["/b/pages.epub"] == nil, "a row with no date read is not in the map")
    assert(Facts.publishedMap() == m, "the map is read once a session")
end)

test("facts: put and drop keep publishedMap current", function()
    fresh()
    local m = Facts.publishedMap()
    Facts.put("/b/new.epub", { pd = "1923", pdm = 5 })
    assert(m["/b/new.epub"] and m["/b/new.epub"].pd == "1923", "a new date did not reach the map")
    Facts.put("/b/new.epub", { p = 10 })
    assert(m["/b/new.epub"].pd == "1923", "a page count disturbed the map's date")
    Facts.put("/b/new.epub", { pd = false, pdm = false })
    assert(m["/b/new.epub"] == nil, "a cleared date stayed in the map")
    Facts.put("/b/gone.epub", { pd = "2001" })
    Facts.drop("/b/gone.epub")
    assert(m["/b/gone.epub"] == nil, "a dropped book stayed in the map")
end)

test("facts: reading direction survives a flush, 0 included, and reaches the map", function()
    fresh()
    Facts.put("/m/manga.cbz", { pd = "2019", pdm = 1, rtl = 1 })
    Facts.put("/b/novel.epub", { pd = "", pdm = 2, rtl = 0 })
    Facts.put("/b/unread.epub", { p = 120 })
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    assert(Facts.get("/m/manga.cbz").rtl == 1, "rtl 1 lost")
    assert(Facts.get("/b/novel.epub").rtl == 0, "rtl 0 must be stored, not dropped as nil")
    assert(Facts.get("/b/unread.epub").rtl == nil, "an unread book has no direction")
    local m = Facts.publishedMap()
    assert(m["/m/manga.cbz"].rtl == 1 and m["/b/novel.epub"].rtl == 0, "the map carries it")
    Facts.put("/m/manga.cbz", { rtl = false })
    assert(m["/m/manga.cbz"].rtl == nil and m["/m/manga.cbz"].pd == "2019", "cleared alone, date kept")
end)

-- Books seen finished (lib/bookshelf_finished_ledger): a finished book must
-- keep counting after its file, its sidecar and its book_facts row are gone.
local function finishedByKey()
    local t = {}
    for _i, r in ipairs(Facts.finishedRows()) do t[r.key] = r end
    return t
end

test("finished: a record survives a flush and a reopen", function()
    fresh()
    assert(Facts.putFinished("md5a", "/b/a.epub", "2026-03-01") == true)
    assert(Facts.putFinished("md5a", "/b/a.epub", "2026-03-01") == false, "an unchanged record reported a change")
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    local r = finishedByKey().md5a
    assert(r and r.fp == "/b/a.epub" and r.on == "2026-03-01", "the record did not come back off disk")
    assert(Facts.finishedKeyFor("/b/a.epub") == "md5a")
end)

test("finished: one row per book; a move updates its path", function()
    fresh()
    Facts.putFinished("md5m", "/old/m.epub", "2026-01-01")
    Facts.flush()
    Facts.putFinished("md5m", "/new/m.epub", "2026-05-01")
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    local rows = Facts.finishedRows()
    assert(#rows == 1, "a book finished twice or moved has " .. #rows .. " rows")
    assert(rows[1].fp == "/new/m.epub" and rows[1].on == "2026-05-01")
    assert(Facts.finishedKeyFor("/old/m.epub") == nil, "the old path still maps to the book")
end)

test("finished: a forgotten record is gone from disk", function()
    fresh()
    Facts.putFinished("md5f", "/b/f.epub", "2026-01-01")
    Facts.flush()
    Facts.dropFinished("md5f")
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    assert(finishedByKey().md5f == nil)
end)

test("finished: dropping a book's facts leaves its finished record", function()
    fresh()
    Facts.put("/b/d.epub", { p = 100 })
    Facts.putFinished("md5d", "/b/d.epub", "2026-02-02")
    Facts.flush()
    Facts.drop("/b/d.epub")
    Facts.clearPageCounts(); Facts.clearLooks()
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    assert(Facts.get("/b/d.epub") == nil)
    assert(finishedByKey().md5d, "the finished record went with the book's facts")
end)

test("finished: a database made before the table gains it", function()
    fresh()
    local SQ3 = require("lua-ljsqlite3/init")
    local old = SQ3.open(DBDIR .. "/bookshelf/" .. Facts.DB_NAME)
    -- book_facts as it shipped before finished_books existed.
    old:exec("CREATE TABLE book_facts (fp TEXT PRIMARY KEY, pages INTEGER, pages_src TEXT, "
        .. "r INTEGER, g INTEGER, b INTEGER, aspect REAL, status TEXT, status_known INTEGER, "
        .. "sidecar_mtime INTEGER, highlights INTEGER, highlights_mtime INTEGER);")
    old:close()
    Facts.putFinished("md5o", "/b/o.epub", "2026-01-01")
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    assert(finishedByKey().md5o, "no finished_books table in an older database")
end)

test("finished: a failed read is tried again, not empty all session", function()
    fresh()
    Facts.putFinished("md5w", "/b/w.epub", "2026-01-01")
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    local SQ3 = require("lua-ljsqlite3/init")
    local path = DBDIR .. "/bookshelf/" .. Facts.DB_NAME
    Facts.open()
    local other = SQ3.open(path)
    other:exec("ALTER TABLE finished_books RENAME TO finished_books_away;")
    local clock = os.time()
    Facts._now = function() return clock end
    assert(#Facts.finishedRows() == 0)
    other:exec("ALTER TABLE finished_books_away RENAME TO finished_books;")
    other:close()
    -- Not again straight away: a sidecar parse asks two to four times.
    assert(finishedByKey().md5w == nil, "a failed read was retried on the very next ask")
    clock = clock + 59
    assert(finishedByKey().md5w == nil, "retried inside the minute")
    clock = clock + 2
    assert(finishedByKey().md5w, "one failed read left the record empty for the session")
    Facts._now = os.time
end)

test("finished: no finish date is stored as none", function()
    fresh()
    Facts.putFinished("md5n", "/b/n.epub", nil)
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    local r = Facts.finishedRow("md5n")
    assert(r and r.fp == "/b/n.epub" and r.on == nil, "got " .. tostring(r and r.on))
end)

test("finished: the ledger counts a deleted book across a restart", function()
    fresh()
    local L = require("lib/bookshelf_finished_ledger")
    L.seen("/b/gone.epub", "complete", "md5g", "2026-04-04")
    L.seen("/b/here.epub", "complete", "md5h", "2026-04-05")
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    local live = { { fp = "/b/here.epub", md5 = "md5h", on = "2026-04-05" } }
    local got = L.counted(live, nil, function(fp) return fp == "/b/here.epub" end)
    assert(#got == 2, "counted " .. #got .. ", not the live book and the deleted one")
end)

test("facts: a comic's ComicInfo fields survive a flush, \"\" included, and reach their map", function()
    fresh()
    Facts.put("/c/saga.cbz", { pd = "2012", pdm = 1, rtl = 0, ci = "Title\31Saga" })
    Facts.put("/c/bare.cbz", { pd = "", pdm = 2, rtl = 0, ci = "" })
    Facts.put("/b/novel.epub", { pd = "2001", pdm = 3, rtl = 0 })
    Facts.flush(); Facts.close(); Facts.forgetMemo()
    assert(Facts.get("/c/saga.cbz").ci == "Title\31Saga", "fields lost")
    assert(Facts.get("/c/bare.cbz").ci == "", "\"\" (read, none) must be stored, not dropped as nil")
    assert(Facts.get("/b/novel.epub").ci == nil, "a book that is not a comic has none")
    assert(Facts.get("/c/saga.cbz").rtl == 0 and Facts.get("/c/saga.cbz").pd == "2012", "neighbours kept")
    local m = Facts.comicMap()
    assert(m["/c/saga.cbz"] == "Title\31Saga" and m["/c/bare.cbz"] == "", "the map carries both")
    assert(m["/b/novel.epub"] == nil, "only comics in the map")
    Facts.put("/c/saga.cbz", { ci = false })
    assert(m["/c/saga.cbz"] == nil and Facts.get("/c/saga.cbz").pd == "2012", "cleared alone, date kept")
    Facts.put("/c/new.cbz", { ci = "X" })
    assert(m["/c/new.cbz"] == "X", "a new read reaches the map")
end)

-- A read left on its row keeps the connection's read transaction open: no
-- checkpoint can finish and the -wal grows without end (audit 2026-12-20: 126
-- MB after a page-count scan of 30,000 books). Every read must let go.
test("reads let go: a checkpoint can truncate the log after them", function()
    fresh()
    for i = 1, 50 do Facts.put("/b/" .. i .. ".epub", { p = i }) end
    Facts.flush()
    Facts.close(); Facts.forgetMemo()
    collectgarbage("stop")   -- no finaliser may tidy up behind the test
    for i = 1, 50 do assert(Facts.get("/b/" .. i .. ".epub").p == i) end
    assert(Facts.get("/b/none.epub") == nil)
    assert(Facts.countRows() == 50)
    assert(Facts.countPageCounts() == 50)
    Facts.put("/b/x.epub", { p = 7 }); Facts.flush()
    local db = Facts.open()
    local ok, err = pcall(function() db:exec("PRAGMA wal_checkpoint(TRUNCATE);") end)
    collectgarbage("restart")
    assert(ok, "a read held the log open: " .. tostring(err))
    local f = io.open(DBDIR .. "/bookshelf/" .. Facts.DB_NAME .. "-wal", "rb")
    local size = f and f:seek("end") or 0
    if f then f:close() end
    assert(size == 0, "log not truncated: " .. size)
end)

test("close lets go of its statements and checkpoints", function()
    fresh()
    Facts.put("/b/a.epub", { p = 1 }); Facts.flush()
    assert(Facts.get("/b/a.epub"))
    Facts.close()
    local f = io.open(DBDIR .. "/bookshelf/" .. Facts.DB_NAME .. "-wal", "rb")
    assert(f == nil or f:seek("end") == 0, "close left a log behind")
    if f then f:close() end
end)

io.write(string.format("\n%d passed, %d failed\n", pass, fail))
os.exit(fail == 0 and 0 or 1)
