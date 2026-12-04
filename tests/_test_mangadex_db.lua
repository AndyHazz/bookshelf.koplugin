-- tests/_test_mangadex_db.lua
-- The MangaDex stores' SQLite files (lib/bookshelf_mangadex_db), and the
-- store's use of them (lib/bookshelf_mangadex_store), driven against REAL
-- SQLite: what is worth claiming here is what SQLite does with the rows.
--
-- Needs KOReader's tree for ljsqlite3, and ffi/loadlib must be required FIRST.
-- Skips cleanly under a plain interpreter so run.sh stays green:
--   /usr/lib/koreader/luajit tests/_test_mangadex_db.lua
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
local TMP = TMPDIR .. "/bookshelf_mangadex_db_test"
package.loaded["datastorage"] = { getSettingsDir = function() return TMP .. "/settings" end,
                                  getDataDir = function() return TMP .. "/data" end }

local DB = require("lib/bookshelf_mangadex_db")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1 else
        fail = fail + 1
        print("FAIL  " .. name .. "\n  " .. tostring(err))
    end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
end
local function isFile(p)
    local f = io.open(p, "rb")
    if f then f:close() return true end
    return false
end
local CACHE, USER = TMP .. "/cache", TMP .. "/user"
local function fresh()
    DB.closeAll()
    DB._disabled, DB._now = false, nil
    os.execute("rm -rf '" .. TMP .. "' && mkdir -p '" .. CACHE .. "' '" .. USER .. "'")
end

-- ── The module ───────────────────────────────────────────────────────────

test("db: each store opens its own file in its own folder", function()
    fresh()
    assert(DB.open("cache", CACHE))
    assert(DB.open("user", USER))
    assert(isFile(CACHE .. "/" .. DB.CACHE_NAME), "no cache file")
    assert(isFile(USER .. "/" .. DB.USER_NAME), "no user file")
    assert(not isFile(CACHE .. "/" .. DB.USER_NAME), "user data in the cache folder")
end)

test("db: a failed open is remembered, and close forgets it", function()
    fresh()
    local missing = TMP .. "/no/such/dir"
    local db, why = DB.open("cache", missing)
    assert(db == nil and why == "open-failed", "opened: " .. tostring(why))
    -- The folder appears, but the session keeps its answer (no retry storm).
    os.execute("mkdir -p '" .. missing .. "'")
    assert(DB.open("cache", missing) == nil, "tried again")
    eq(DB.failed("cache"), "open-failed")
    DB.close("cache")
    assert(DB.open("cache", missing), "close did not let it try again")
end)

test("db: a failed cache store leaves the user store working", function()
    fresh()
    assert(DB.open("cache", TMP .. "/nowhere") == nil)
    assert(DB.open("user", USER), "one failure took the other store down")
end)

test("db: with() answers the default when SQLite raises", function()
    fresh()
    local v = DB.with("user", USER, function() return DB.count("user", "SELECT nope FROM nothing") end, "dflt")
    eq(v, "dflt")
    -- And the handle still works afterwards.
    eq(DB.with("user", USER, function() return DB.count("user", "SELECT COUNT(*) FROM download") end, -1), 0)
end)

test("db: tx commits its rows together, and an error rolls them all back", function()
    fresh()
    assert(DB.tx("user", USER, function()
        DB.run("user", "INSERT INTO done_local (id) VALUES (?)", "a")
        DB.run("user", "INSERT INTO done_local (id) VALUES (?)", "b")
    end))
    local ok = DB.tx("user", USER, function()
        DB.run("user", "INSERT INTO done_local (id) VALUES (?)", "c")
        error("boom")
    end)
    assert(not ok, "a failing batch reported success")
    DB.closeAll()
    eq(DB.with("user", USER, function() return DB.count("user", "SELECT COUNT(*) FROM done_local") end), 2)
end)

test("db: disabled, every open fails as if there were no SQLite", function()
    fresh()
    DB._disabled = true
    assert(DB.open("user", USER) == nil)
    eq(DB.failed("user"), "disabled")
end)

test("db: soon() batches writers into one scheduled flush", function()
    fresh()
    local scheduled, unscheduled = 0, 0
    local saved = package.loaded["ui/uimanager"]
    package.loaded["ui/uimanager"] = {
        scheduleIn = function(_s, _d, _f) scheduled = scheduled + 1 end,
        unschedule = function() unscheduled = unscheduled + 1 end,
    }
    local runs = 0
    DB.soon("w", function() runs = runs + 1 end)
    DB.soon("w", function() runs = runs + 10 end)
    DB.soon("x", function() runs = runs + 100 end)
    eq(runs, 0, "ran before the delay")
    assert(DB.pending())
    eq(DB.flush(), 2, "writers run")
    eq(runs, 110, "the later ask replaces the earlier one")
    assert(not DB.pending())
    package.loaded["ui/uimanager"] = saved
end)

test("db: the cache file can be deleted and comes back empty", function()
    fresh()
    assert(DB.tx("cache", CACHE, function()
        DB.run("cache", "INSERT INTO probe (manga_id, at, seen, data) VALUES (?,?,?,?)", "m", 1, 1, "{}")
    end))
    DB.close("cache")
    os.execute("rm -rf '" .. CACHE .. "' && mkdir -p '" .. CACHE .. "'")
    eq(DB.with("cache", CACHE, function() return DB.count("cache", "SELECT COUNT(*) FROM probe") end, -1), 0)
end)

-- ── The store's probes ───────────────────────────────────────────────────

local Serial = require("lib/bookshelf_mangadex_serial")
local Store = require("lib/bookshelf_mangadex_store")
local A = require("lib/bookshelf_mangadex_api")
Store.cacheDir = function() return CACHE end
Store.settingsDir = function() return USER end
Store._write_now = true

-- A new session: nothing held in memory, the files closed.
local function session()
    Store.flush()
    DB.closeAll()
    Store._reset()
end
local function storeFresh()
    fresh()
    Store._reset()
end
local function probeRows()
    return DB.with("cache", CACHE, function() return DB.count("cache", "SELECT COUNT(*) FROM probe") end, -1)
end

test("probes: an answer survives a restart, every field of it", function()
    storeFresh()
    Store.putProbe({ m1 = { readable = 3, first = 12, complete = true, count = 1,
                            chapters = { { id = "c1", chapter = "12", pages = 20 } } } })
    session()
    local p = Store.probeOf("m1")
    assert(p, "lost")
    eq(p.readable, 3); eq(p.first, 12); eq(p.complete, true); eq(p.count, 1)
    eq(p.chapters[1].id, "c1"); eq(p.chapters[1].pages, 20)
    assert(math.abs(p.at - os.time()) < 5, "at not kept: " .. tostring(p.at))
end)

test("probes: no whole probes file is written any more", function()
    storeFresh()
    Store.putProbe({ m1 = { readable = 1 } })
    Store.flush()
    assert(not isFile(CACHE .. "/probes.lua"), "probes.lua written")
    eq(probeRows(), 1)
end)

test("probes: a stale answer stays stale, and a failed one failed, across a restart", function()
    storeFresh()
    Store.putProbe({ s = { readable = 2, stale = true }, f = { failed = true } })
    session()
    eq(Store.probeOf("s").at, 0, "a stale answer came back fresh")
    eq(Store.probeOf("s").stale, nil)
    eq(Store.probeOf("f").failed, true)
end)

test("probes: the part-way rule still reads where a title starts after a restart", function()
    storeFresh()
    Store.putProbe({ late = { readable = 30, first = A.PARTWAY_FROM + 70 },
                     early = { readable = 30, first = 1 } })
    session()
    Store.prefetchProbes({ "late", "early" })
    assert(Store.probeOf("late").first >= A.PARTWAY_FROM, "part-way start lost")
    assert(Store.probeOf("early").first < A.PARTWAY_FROM)
end)

test("probes: a quick answer keeps the fuller one's chapters, read back from the file", function()
    storeFresh()
    Store.putProbe({ m = { readable = 5, first = 1, chapters = { { id = "a" } }, complete = false } })
    session()
    -- Not read this session: the merge must still see the stored chapters.
    Store.putProbe({ m = { readable = 5 } })
    session()
    local p = Store.probeOf("m")
    assert(p.chapters and p.chapters[1].id == "a", "the quick answer replaced the fuller one")
    eq(p.first, 1)
end)

test("probes: one shelf is one query, and a miss is remembered", function()
    storeFresh()
    Store.putProbe({ a = { readable = 1 }, b = { readable = 2 } })
    session()
    local real = DB.rows
    local queries = 0
    DB.rows = function(...) queries = queries + 1 return real(...) end
    eq(Store.prefetchProbes({ "a", "b", "c" }), 2)
    eq(Store.probeOf("a").readable, 1)
    eq(Store.probeOf("b").readable, 2)
    eq(Store.probeOf("c"), nil)
    DB.rows = real
    eq(queries, 1, "per-title queries after the shelf's one")
end)

test("probes: no 300-title cap any more", function()
    storeFresh()
    local map = {}
    for i = 1, 400 do map["m" .. i] = { readable = i } end
    Store.putProbe(map)
    session()
    eq(probeRows(), 400)
    eq(Store.probeOf("m1").readable, 1)
end)

test("probes: answers not seen for a month go, and the oldest past the row limit", function()
    storeFresh()
    local now = os.time()
    assert(DB.tx("cache", CACHE, function()
        for i = 1, 5 do
            DB.run("cache", "INSERT INTO probe (manga_id, at, seen, data) VALUES (?,?,?,?)",
                "old" .. i, now - 40 * 86400, now - 40 * 86400, "{readable=1}")
        end
        for i = 1, 8 do
            DB.run("cache", "INSERT INTO probe (manga_id, at, seen, data) VALUES (?,?,?,?)",
                "new" .. i, now - i, now - i, "{readable=1}")
        end
    end))
    session()
    local saved = Store.PROBE_MAX_ROWS
    Store.PROBE_MAX_ROWS = 6
    Store.putProbe({ fresh = { readable = 1 } })
    Store.flush()
    Store.PROBE_MAX_ROWS = saved
    eq(probeRows(), 6)
    local left = DB.with("cache", CACHE, function()
        local t = {}
        for _i, r in ipairs(DB.rows("cache", "SELECT manga_id FROM probe")) do t[r[1]] = true end
        return t
    end)
    assert(left.fresh and left.new1 and left.new5, "kept the wrong ones")
    assert(not left.old1 and not left.new8, "an old one stayed")
end)

test("probes: the old probes file is not read", function()
    storeFresh()
    Serial.writeFile(CACHE .. "/probes.lua", { x = { readable = 4, first = 9, at = 1000 } })
    eq(Store.probeOf("x"), nil)
    eq(probeRows(), 0)
end)

test("probes: the answers held in memory stay bounded, and still answer", function()
    storeFresh()
    local map = {}
    for i = 1, 30 do map["m" .. i] = { readable = i } end
    Store.putProbe(map)
    session()
    local saved = Store.PROBE_MEMO_MAX
    Store.PROBE_MEMO_MAX = 12
    local function held() local n = 0 for _k in pairs(Store.probe) do n = n + 1 end return n end
    for shelf = 0, 2 do
        local ids = {}
        for i = 1, 10 do ids[i] = "m" .. (shelf * 10 + i) end
        Store.prefetchProbes(ids)
        for i, id in ipairs(ids) do eq(Store.probeOf(id).readable, shelf * 10 + i) end
        assert(held() <= 12, "held " .. held())
    end
    eq(Store.probeOf("m1").readable, 1, "a let-go answer did not come back")
    Store.PROBE_MEMO_MAX = saved
end)

test("probes: without SQLite they are kept for the session, and nothing breaks", function()
    storeFresh()
    DB._disabled = true
    Store.putProbe({ m = { readable = 7 } })
    Store.flush()
    eq(Store.probeOf("m").readable, 7)
    assert(not isFile(CACHE .. "/probes.lua"))
    DB._disabled = false
end)

test("probes: clearing the cache empties them, and they are kept again after", function()
    storeFresh()
    Store.putProbe({ m = { readable = 7 } })
    Store.clearCache()
    eq(Store.probeOf("m"), nil)
    Store.putProbe({ n = { readable = 1 } })
    session()
    eq(Store.probeOf("n").readable, 1)
    eq(Store.probeOf("m"), nil)
end)

-- ── The store's download index ───────────────────────────────────────────

local DLFILE = USER .. "/mangadex_downloads.lua"
local BOOKS = TMP .. "/books"
local function book(name)
    os.execute("mkdir -p '" .. BOOKS .. "'")
    local p = BOOKS .. "/" .. name
    local f = assert(io.open(p, "wb")); f:write("PK12345"); f:close()
    return p
end
local MANGA = { id = "m1", title = "A Title", authors = { "Someone" }, cover_file = "c.jpg" }
local function chapter(id, n) return { id = id, chapter = tostring(n), volume = "1", pages = 20, groups = { "g" }, lang = "en" } end
local function rowCount(tbl)
    return DB.with("user", USER, function() return DB.count("user", "SELECT COUNT(*) FROM " .. tbl) end, -1)
end
Store.amend, Store.META_V = nil, nil

test("downloads: a chapter and its title survive a restart, and no index file is written", function()
    storeFresh()
    local p = book("c1.cbz")
    local g = Store.dl_gen
    Store.addDownload(chapter("c1", 1), MANGA, p, 7)
    assert(Store.dl_gen > g, "dl_gen did not move")
    assert(not isFile(DLFILE), "the whole index was written")
    session()
    local d = Store.download("c1")
    assert(d, "lost")
    eq(d.path, p); eq(d.manga_id, "m1"); eq(d.chapter, "1"); eq(d.bytes, 7); eq(d.groups[1], "g")
    eq(Store.downloadByPath(p), "c1")
    eq(Store.downloadedManga()[1].manga.title, "A Title")
    eq(Store.downloadCount(), 1)
end)

test("downloads: removing the last chapter forgets its title too, across a restart", function()
    storeFresh()
    Store.addDownload(chapter("c1", 1), MANGA, book("c1.cbz"))
    Store.addDownload(chapter("c2", 2), MANGA, book("c2.cbz"))
    session()
    Store.removeDownload("c1")
    session()
    assert(not Store.download("c1") and Store.download("c2"))
    eq(rowCount("dl_manga"), 1)
    Store.removeDownload("c2")
    session()
    eq(Store.downloadCount(), 0)
    eq(rowCount("dl_manga"), 0, "the title outlived its last chapter")
end)

test("downloads: a whole volume and the chapters in it survive a restart", function()
    storeFresh()
    local p = book("v1.cbz")
    Store.addVolume(MANGA, "1", p, { title = "Vol 1", pages = 40, lang = "en", bytes = 99,
        ranges = { { id = "a", chapter = "1", start = 1, last = 20 }, { id = "b", chapter = "2", start = 21, last = 40 } } })
    session()
    local v = Store.volumeDownload("m1", "1")
    assert(v, "lost"); eq(v.bytes, 99); eq(#v.chapters, 2)
    eq(Store.download("b").start, 21, "a chapter inside the volume")
    eq(Store.volumeByPath(p), Store.volKey("m1", "1"))
    Store.removeVolume(Store.volKey("m1", "1"))
    session()
    assert(not Store.volumeDownload("m1", "1"))
    eq(rowCount("volume"), 0); eq(rowCount("dl_manga"), 0)
end)

test("downloads: finished here, the read queue and statuses survive a restart", function()
    storeFresh()
    Store.setFinishedHere("c9", true)
    Store.queueRead("c9", "m1", true)
    Store.queueRead("c8", "m1", false)
    Store.queueStart("m1", "reading")
    Store.queueStart("m2", "plan_to_read")
    Store.startSynced("m2", "plan_to_read")
    session()
    assert(Store.finishedHere("c9"))
    local reads, starts = Store.pendingSync()
    eq(reads.c9.r, true); eq(reads.c9.m, "m1"); eq(reads.c8.r, false)
    eq(starts.m1, "reading"); eq(starts.m2, nil)
    eq(Store.sync.started.m2, "plan_to_read")
    assert(Store.startedHere("m1") and Store.startedHere("m2"))
    Store.readSynced({ "c9" }, true)
    Store.setFinishedHere("c9", false)
    session()
    local reads2 = Store.pendingSync()
    eq(reads2.c9, nil); eq(reads2.c8.r, false)
    assert(not Store.finishedHere("c9"))
end)

test("downloads: sizes filled in survive a restart, on sz_gen and not dl_gen", function()
    storeFresh()
    Store.addDownload(chapter("c1", 1), MANGA, book("c1.cbz"))
    Store.addDownload(chapter("c2", 2), MANGA, book("c2.cbz"))
    session()
    local g, sz = Store.dl_gen, Store.sz_gen
    eq(select(2, Store.downloadBytes()), 2)
    eq(Store.fillSizes(1), 1)
    eq(Store.fillSizes(5), 0)
    eq(Store.dl_gen, g, "size fills moved dl_gen")
    assert(Store.sz_gen > sz, "sz_gen did not move")
    session()
    local total, unknown = Store.downloadBytes()
    eq(unknown, 0); eq(total, 14)
end)

test("downloads: a chapter whose file went is dropped from the database", function()
    storeFresh()
    local p = book("c1.cbz")
    Store.addDownload(chapter("c1", 1), MANGA, p)
    Store.addDownload(chapter("c2", 2), MANGA, book("c2.cbz"))
    session()
    os.remove(p)
    eq(Store.downloadCount(), 1)
    eq(rowCount("download"), 1)
end)

test("downloads: each book's metadata mark survives a restart", function()
    storeFresh()
    Store.addDownload(chapter("c1", 1), MANGA, book("c1.cbz"))
    Store.addDownload(chapter("c2", 2), MANGA, book("c2.cbz"))
    session()
    local seen = {}
    -- A pass cut short marks only what it finished: the rest goes again.
    Store.META_V = 1
    Store.amend = function(items, mark, done)
        for _i, it in ipairs(items) do
            seen[#seen + 1] = it.key
            if it.key == "c1" then mark(it) end
        end
        done()
    end
    Store.downloadCount()
    eq(#seen, 2)
    eq(Store.download("c1").meta_v, 1)
    session()
    seen = {}
    Store.downloadCount()
    eq(#seen, 1, "a marked book went again, or an unmarked one did not")
    eq(seen[1], "c2")
    Store.amend, Store.META_V = nil, nil
end)

test("downloads: without SQLite the session runs from memory and writes no file", function()
    storeFresh()
    DB._disabled = true
    Store.addDownload(chapter("c1", 1), MANGA, book("c1.cbz"))
    Store.queueRead("q1", "m1", true)
    eq(Store.downloadCount(), 1)
    local n = 0
    for _name in io.popen("ls '" .. USER .. "'"):lines() do n = n + 1 end
    eq(n, 0, "something was written")
    Store._reset()
    DB._disabled = true
    eq(Store.downloadCount(), 0, "kept past the session")
    DB._disabled = false
end)

test("downloads: an old index file is not read", function()
    storeFresh()
    os.execute("mkdir -p '" .. USER .. "'")
    Serial.writeFile(DLFILE, { chapters = { c1 = { path = book("c1.cbz"), manga_id = "m1" } } })
    eq(Store.downloadCount(), 0)
    assert(isFile(DLFILE), "the old file was touched")
end)

test("downloads: a write that failed is retried by the next flush (on exit)", function()
    storeFresh()
    Store.downloadCount()
    local real = DB.tx
    DB.tx = function(which, ...) if which == "user" then return false end return real(which, ...) end
    Store.addDownload(chapter("c1", 1), MANGA, book("c1.cbz"))
    DB.tx = real
    eq(rowCount("download"), 0, "written after all")
    Store.flush()
    eq(rowCount("download"), 1, "the flush did not retry it")
    session()
    assert(Store.download("c1"))
end)

test("downloads: a bulk download writes a row per chapter, not the index each time", function()
    storeFresh()
    for i = 1, 300 do Store.addDownload(chapter("b" .. i, i), MANGA, book("b" .. i .. ".cbz")) end
    eq(rowCount("download"), 300)
    assert(not isFile(DLFILE))
    session()
    eq(Store.downloadCount(), 300)
end)

-- ── Read marks ───────────────────────────────────────────────────────────

local function chFile(id) return CACHE .. "/chapters/" .. id .. ".lua" end
local CHS = { { id = "a", chapter = "1" }, { id = "b", chapter = "2" }, { id = "c", chapter = "3" } }
local function markRows(mid)
    return DB.with("cache", CACHE, function()
        return DB.count("cache", "SELECT COUNT(*) FROM chapter_read WHERE manga_id=?", mid)
    end, -1)
end
local function countWrites(fn)
    local real, n = Serial.writeFile, 0
    Serial.writeFile = function(...) n = n + 1 return real(...) end
    local ok, err = pcall(fn)
    Serial.writeFile = real
    assert(ok, err)
    return n
end

test("read marks: kept in the database, not in the chapter list file", function()
    storeFresh()
    Store.putChapters("m", { chapters = CHS, volume_covers = {}, read = { a = true } })
    local t = Serial.readFile(chFile("m"))
    assert(t and #t.chapters == 3, "the list was not written")
    assert(not (type(t.read) == "table" and t.read.a), "the marks went into the file")
    eq(markRows("m"), 1)
    session()
    local c = Store.chaptersOf("m")
    assert(c.read and c.read.a and not c.read.b, "marks lost over a restart")
end)

test("read marks: a mark writes its row, never the chapter list again", function()
    storeFresh()
    Store.putChapters("m", { chapters = CHS, volume_covers = {}, read = { a = true } })
    session()
    Store.chaptersOf("m")
    local writes = countWrites(function()
        Store.setRead("m", { "b", "c" }, true)
        Store.setRead("m", { "a" }, false)
        Store.flush()
    end)
    eq(writes, 0, "the chapter list was rewritten")
    local c = Store.chaptersOf("m")
    assert(c.read.b and c.read.c and not c.read.a, "the marks in memory")
    session()
    c = Store.chaptersOf("m")
    assert(c.read.b and c.read.c and not c.read.a, "the marks over a restart")
    eq(markRows("m"), 2)
end)

test("read marks: a list fetched signed out stays without marks, until one is set", function()
    storeFresh()
    Store.putChapters("m", { chapters = CHS, volume_covers = {} })
    session()
    eq(Store.chaptersOf("m").read, nil, "unknown marks came back as none")
    Store.setRead("m", { "a" }, true)
    session()
    assert(Store.chaptersOf("m").read.a)
end)

test("read marks: a new list from the server replaces them", function()
    storeFresh()
    Store.putChapters("m", { chapters = CHS, volume_covers = {}, read = { a = true, b = true } })
    Store.putChapters("m", { chapters = CHS, volume_covers = {}, read = { c = true } })
    session()
    local c = Store.chaptersOf("m")
    assert(c.read.c and not c.read.a and not c.read.b)
end)

test("read marks: an older chapter list's marks are taken across once", function()
    storeFresh()
    os.execute("mkdir -p '" .. CACHE .. "/chapters'")
    Serial.writeFile(chFile("old"), { chapters = CHS, volume_covers = {}, read = { b = true }, at = 5 })
    local c = Store.chaptersOf("old")
    assert(c.read.b, "the file's marks are not shown")
    eq(markRows("old"), 1)
    local t = Serial.readFile(chFile("old"))
    assert(not (type(t.read) == "table" and t.read.b), "the file still holds them")
    eq(#t.chapters, 3, "the list was lost")
    session()
    assert(Store.chaptersOf("old").read.b)
end)

test("read marks: without SQLite they are in the chapter list file, as before", function()
    storeFresh()
    DB._disabled = true
    Store.putChapters("m", { chapters = CHS, volume_covers = {}, read = { a = true } })
    Store.setRead("m", { "b" }, true)
    Store._reset()
    DB._disabled = true
    local c = Store.chaptersOf("m")
    assert(c.read.a and c.read.b)
    DB._disabled = false
end)

test("read marks: a mark set while they cannot be read is added, not put in their place", function()
    storeFresh()
    Store.putChapters("m", { chapters = CHS, volume_covers = {}, read = { a = true, b = true } })
    session()
    local real = DB.rows
    DB.rows = function(which, sql, ...)
        if sql:find("chapter_read") then error("disk I/O error") end
        return real(which, sql, ...)
    end
    local c = Store.chaptersOf("m")
    DB.rows = real
    eq(c.read, nil, "marks shown that could not be read")
    Store.setRead("m", { "c" }, true)
    session()
    c = Store.chaptersOf("m")
    assert(c.read.a and c.read.b, "the other marks were wiped")
    assert(c.read.c, "the new mark was lost")
end)

test("read marks: clearing the cache takes them too", function()
    storeFresh()
    Store.putChapters("m", { chapters = CHS, volume_covers = {}, read = { a = true } })
    Store.clearCache()
    assert(Store._cacheDb(), "the cache database did not come back")
    eq(markRows("m"), 0)
end)

-- ── Closing ───────────────────────────────────────────────────────────────

local function size(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local n = f:seek("end"); f:close()
    return n
end

test("close: the log is folded into the files and emptied, the data kept", function()
    storeFresh()
    local map = {}
    for i = 1, 50 do map["m" .. i] = { readable = i, chapters = { { id = "c" .. i, title = string.rep("t", 200) } } } end
    Store.putProbe(map)
    Store.addDownload(chapter("c1", 1), MANGA, book("c1.cbz"))
    assert((size(CACHE .. "/" .. DB.CACHE_NAME .. "-wal") or 0) > 0, "nothing in the log to begin with")
    Store.close()
    for _i, base in ipairs({ CACHE .. "/" .. DB.CACHE_NAME, USER .. "/" .. DB.USER_NAME }) do
        eq(size(base .. "-wal") or 0, 0, base .. ": log not emptied")
        assert(size(base) > 4096, base .. ": the rows are not in the file")
    end
    Store._reset()
    eq(Store.probeOf("m50").readable, 50)
    assert(Store.download("c1"))
end)

test("close: a probe batch waiting is written first, and the store opens again after", function()
    storeFresh()
    Store._write_now = nil
    local savedUI = package.loaded["ui/uimanager"]
    package.loaded["ui/uimanager"] = { scheduleIn = function() end, unschedule = function() end }
    Store.putProbe({ w = { readable = 3 } })
    Store.close()
    package.loaded["ui/uimanager"] = savedUI
    Store._write_now = true
    Store.putProbe({ x = { readable = 4 } })     -- after a close: opened again
    session()
    eq(Store.probeOf("w").readable, 3, "the waiting batch was lost")
    eq(Store.probeOf("x").readable, 4)
end)

print(string.format("mangadex db: %d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
