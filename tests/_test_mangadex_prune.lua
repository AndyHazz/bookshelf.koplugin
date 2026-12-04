-- tests/_test_mangadex_prune.lua
-- The MangaDex cache kept bounded (lib/bookshelf_mangadex_store prune):
-- list files and chapter lists past a count or a month unused, covers past a
-- size, oldest first, a few at a time, never what a download or this session
-- needs. Drives the real filesystem through KOReader's lfs, so it needs
-- KOReader's luajit (and sqlite, for the read marks a pruned list takes):
--   /usr/lib/koreader/luajit tests/_test_mangadex_prune.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local KO = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
local function have_koreader()
    local f = io.open(KO .. "/common/lua-ljsqlite3/init.lua", "r")
    if f then f:close(); return true end
    return false
end
if not have_koreader() then
    print("SKIP: no KOReader tree at " .. KO .. " (set KOREADER_DIR); needs lfs")
    os.exit(0)
end
package.path  = KO .. "/frontend/?.lua;" .. KO .. "/common/?.lua;"
             .. KO .. "/common/?/init.lua;" .. KO .. "/?.lua;" .. package.path
package.cpath = KO .. "/common/?.so;" .. KO .. "/libs/?.so;"
             .. KO .. "/?.so;" .. package.cpath
if not pcall(require, "ffi/loadlib") then
    print("SKIP: ffi/loadlib unavailable"); os.exit(0)
end
local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs then print("SKIP: no lfs"); os.exit(0) end

package.loaded["logger"] = { dbg=function() end, info=function() end,
                             warn=function() end, err=function() end }
local TMPDIR = os.getenv("TMPDIR") or "/tmp"
local TMP = TMPDIR .. "/bookshelf_mangadex_prune_test"
local CACHE, USER = TMP .. "/cache", TMP .. "/user"
package.loaded["datastorage"] = { getSettingsDir = function() return USER end,
                                  getDataDir = function() return TMP end }

local DB = require("lib/bookshelf_mangadex_db")
local Serial = require("lib/bookshelf_mangadex_serial")
local Store = require("lib/bookshelf_mangadex_store")
Store.cacheDir = function() return CACHE end
Store.settingsDir = function() return USER end
Store._write_now = true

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
local function isFile(p) return lfs.attributes(p, "mode") == "file" end

local NOW = os.time()
local DAY = 86400
local function put(path, bytes, age)
    local f = assert(io.open(path, "wb"))
    f:write(string.rep("x", bytes or 10))
    f:close()
    lfs.touch(path, NOW - (age or 0), NOW - (age or 0))
    return path
end
local saved = { Store.LEVELS_MAX_FILES, Store.CHAPTERS_MAX_FILES, Store.FILES_MAX_AGE_S, Store.COVERS_MAX_BYTES }
local function fresh()
    DB.closeAll()
    Store._reset()
    Store.LEVELS_MAX_FILES, Store.CHAPTERS_MAX_FILES, Store.FILES_MAX_AGE_S, Store.COVERS_MAX_BYTES =
        saved[1], saved[2], saved[3], saved[4]
    os.execute("rm -rf '" .. TMP .. "' && mkdir -p '" .. CACHE .. "/levels' '" .. CACHE
        .. "/chapters' '" .. CACHE .. "/covers' '" .. USER .. "' '" .. TMP .. "/books'")
end
local function levels(n, step)
    local out = {}
    for i = 1, n do
        out[i] = put(CACHE .. "/levels/l" .. i .. ".lua", 10, i * (step or 60))
    end
    return out
end

test("prune: list files past the cap go, oldest first", function()
    fresh()
    Store.LEVELS_MAX_FILES = 4
    local files = levels(10)
    Store.pruneNow()
    for i = 1, 4 do assert(isFile(files[i]), "a newer list went: " .. i) end
    for i = 5, 10 do assert(not isFile(files[i]), "an older list stayed: " .. i) end
end)

test("prune: a stray probes file from before the database goes", function()
    fresh()
    put(CACHE .. "/probes.lua", 100)
    Store.pruneNow()
    assert(not isFile(CACHE .. "/probes.lua"))
end)

test("prune: a list unused for a month goes, under the cap too", function()
    fresh()
    local young = put(CACHE .. "/levels/young.lua", 10, 2 * DAY)
    local old = put(CACHE .. "/levels/old.lua", 10, 31 * DAY)
    Store.pruneNow()
    assert(isFile(young) and not isFile(old))
end)

test("prune: reading a list counts as using it", function()
    fresh()
    local key = "some list"
    local path = CACHE .. "/levels/" .. Store.hash(key) .. ".lua"
    Serial.writeFile(path, { items = {}, total = 0 })
    lfs.touch(path, NOW - 40 * DAY, NOW - 40 * DAY)
    assert(Store.level(key))
    Store._reset()
    Store.pruneNow()
    assert(isFile(path), "a list just read was pruned as unused")
end)

test("prune: a list held this session is kept", function()
    fresh()
    local key = "held"
    Store.putLevel(key, { items = {}, total = 0 })
    local path = CACHE .. "/levels/" .. Store.hash(key) .. ".lua"
    lfs.touch(path, NOW - 40 * DAY, NOW - 40 * DAY)
    Store.pruneNow()
    assert(isFile(path))
end)

test("prune: a scheduled pass runs at most once a day", function()
    fresh()
    Store.LEVELS_MAX_FILES = 0
    local pending = {}
    local savedUI = package.loaded["ui/uimanager"]
    package.loaded["ui/uimanager"] = { scheduleIn = function(_s, _d, f) pending[#pending + 1] = f end,
                                       unschedule = function() end }
    local function runAll()
        while #pending > 0 do table.remove(pending, 1)() end
    end
    local function session()
        Store._reset()
        Store.schedulePrune()
        runAll()
    end
    levels(3)
    session()
    assert(not isFile(CACHE .. "/levels/l1.lua"), "the first pass did not run")
    levels(3)
    session()
    assert(isFile(CACHE .. "/levels/l1.lua"), "pruned again the same day")
    -- A day on: again.
    DB.with("cache", CACHE, function()
        DB.run("cache", "UPDATE meta SET v=? WHERE k='pruned_at'", tostring(NOW - 2 * DAY))
    end)
    session()
    assert(not isFile(CACHE .. "/levels/l1.lua"), "not pruned after a day")
    package.loaded["ui/uimanager"] = savedUI
end)

test("prune: chapter lists go past the cap, but never a downloaded title's", function()
    fresh()
    Store.CHAPTERS_MAX_FILES = 2
    for i = 1, 5 do put(CACHE .. "/chapters/t" .. i .. ".lua", 10, i * 60) end
    local p = put(TMP .. "/books/c.cbz", 10)
    Store.addDownload({ id = "ch", chapter = "1" }, { id = "t5", title = "T" }, p)
    Store.pruneNow()
    assert(isFile(CACHE .. "/chapters/t1.lua") and isFile(CACHE .. "/chapters/t2.lua"))
    assert(not isFile(CACHE .. "/chapters/t3.lua") and not isFile(CACHE .. "/chapters/t4.lua"))
    assert(isFile(CACHE .. "/chapters/t5.lua"), "a downloaded title's chapter list went")
end)

test("prune: a pruned chapter list takes its read marks with it", function()
    fresh()
    Store.putChapters("gone", { chapters = { { id = "a" } }, volume_covers = {}, read = { a = true } })
    Store.putChapters("kept", { chapters = { { id = "b" } }, volume_covers = {}, read = { b = true } })
    lfs.touch(CACHE .. "/chapters/gone.lua", NOW - 40 * DAY, NOW - 40 * DAY)
    Store._reset()
    Store.pruneNow()
    assert(not isFile(CACHE .. "/chapters/gone.lua"))
    local function marks(mid)
        return DB.with("cache", CACHE, function()
            return DB.count("cache", "SELECT COUNT(*) FROM chapter_read WHERE manga_id=?", mid)
        end, -1)
    end
    eq(marks("gone"), 0, "its marks stayed")
    eq(marks("kept"), 1)
end)

test("prune: a title opened while the pass runs keeps its fresh marks", function()
    fresh()
    Store.putChapters("t", { chapters = { { id = "a" } }, volume_covers = {}, read = { a = true } })
    lfs.touch(CACHE .. "/chapters/t.lua", NOW - 40 * DAY, NOW - 40 * DAY)
    Store._reset()
    Store._pruneStart()
    local more = true
    while more and isFile(CACHE .. "/chapters/t.lua") do more = Store._pruneStep(1) end
    assert(not isFile(CACHE .. "/chapters/t.lua"), "the list was not pruned")
    -- Opened now, between its file going and the marks being dropped.
    Store.putChapters("t", { chapters = { { id = "a" } }, volume_covers = {}, read = { a = true } })
    while Store._pruneStep(1) do end
    local n = DB.with("cache", CACHE, function()
        return DB.count("cache", "SELECT COUNT(*) FROM chapter_read WHERE manga_id=?", "t")
    end, -1)
    eq(n, 1, "the fresh marks were dropped")
end)

test("prune: covers past the size cap go, least recently used first", function()
    fresh()
    Store.COVERS_MAX_BYTES = 2500
    for i = 1, 5 do
        os.execute("mkdir -p '" .. CACHE .. "/covers/m" .. i .. "'")
        put(CACHE .. "/covers/m" .. i .. "/f.512.jpg", 1000, i * 60)
    end
    Store.pruneNow()
    assert(isFile(CACHE .. "/covers/m1/f.512.jpg") and isFile(CACHE .. "/covers/m2/f.512.jpg"))
    for i = 3, 5 do assert(not isFile(CACHE .. "/covers/m" .. i .. "/f.512.jpg"), "kept " .. i) end
    -- Its folder too, once empty.
    assert(lfs.attributes(CACHE .. "/covers/m5", "mode") == nil, "an empty folder stayed")
end)

test("prune: covers a download or this session needs are kept, whatever their age", function()
    fresh()
    Store.COVERS_MAX_BYTES = 100
    for _i, id in ipairs({ "dl", "shown", "other" }) do
        os.execute("mkdir -p '" .. CACHE .. "/covers/" .. id .. "'")
    end
    put(CACHE .. "/covers/dl/f.512.jpg", 1000, 50 * DAY)
    put(CACHE .. "/covers/dl/v1.512.jpg", 1000, 50 * DAY)
    put(Store.coverPath("shown", "s.jpg"), 1000, 50 * DAY)
    put(CACHE .. "/covers/other/o.512.jpg", 1000, 1)
    local p = put(TMP .. "/books/c.cbz", 10)
    Store.addDownload({ id = "ch", chapter = "1" }, { id = "dl", title = "T" }, p)
    assert(Store.coverIfHeld("shown", "s.jpg"), "the cover is there")
    Store.pruneNow()
    assert(isFile(CACHE .. "/covers/dl/f.512.jpg") and isFile(CACHE .. "/covers/dl/v1.512.jpg"),
        "a downloaded title's covers went")
    assert(isFile(Store.coverPath("shown", "s.jpg")), "a cover on screen went")
    assert(not isFile(CACHE .. "/covers/other/o.512.jpg"))
end)

test("prune: a few at a time, each step within its budget", function()
    fresh()
    Store.LEVELS_MAX_FILES = 0
    levels(12)
    local removes, real = 0, os.remove
    os.remove = function(p) if p:find("/levels/") then removes = removes + 1 end return real(p) end
    Store._pruneStart()
    local steps = 0
    while Store._pruneStep(3) do
        steps = steps + 1
        assert(removes <= 3 * steps, "a step went over its budget")
        assert(steps < 200, "never finished")
    end
    os.remove = real
    eq(removes, 12)
    assert(steps >= 4, "all at once")
end)

test("prune: the first shelf schedules it once, after a delay", function()
    fresh()
    local scheduled = {}
    local savedUI = package.loaded["ui/uimanager"]
    package.loaded["ui/uimanager"] = { scheduleIn = function(_s, d, f) scheduled[#scheduled + 1] = { d, f } end,
                                       unschedule = function() end }
    Store.level("a")
    Store.level("b")
    package.loaded["ui/uimanager"] = savedUI
    eq(#scheduled, 2, "scheduled (prune and reconcile)")
    assert(scheduled[1][1] >= 5, "right away")
end)

-- ── Finding downloads the index lost ─────────────────────────────────────

local A = require("lib/bookshelf_mangadex_api")
local ok_arch, Archiver = pcall(require, "ffi/archiver")
local MDIR = TMP .. "/Manga"
Store.downloadDir = function() return MDIR end
local TITLE = { id = "aaaa1111-0000-4000-8000-00000000000a", title = "Lantern Road",
                authors = { "Some Author" }, description = "Made up.", original_language = "ja" }
-- cbz(name, chapter_or_nil, volume) -> a CBZ as the worker makes one: a
-- ComicInfo.xml first, then a page.
local function cbz(name, ch, info)
    os.execute("mkdir -p '" .. MDIR .. "/Lantern Road'")
    local path = MDIR .. "/Lantern Road/" .. name
    local w = Archiver.Writer:new{}
    assert(w:open(path, "zip"))
    if info ~= false then w:addFileFromMemory("ComicInfo.xml", info or A.comicInfo(TITLE, ch), os.time()) end
    w:addFileFromMemory("001.jpg", "\255\216\255\224fake", os.time())
    w:close()
    return path
end
local function reconFresh()
    fresh()
    os.execute("rm -rf '" .. MDIR .. "'")
end

if not (ok_arch and Archiver.Writer and Archiver.Reader) then
    print("SKIP reconcile tests: no ffi/archiver")
else

test("reconcile: a chapter the index lost is put back from its ComicInfo", function()
    reconFresh()
    local p1 = cbz("Lantern Road Ch.001.cbz", { id = "c1", chapter = "1" })
    Store.addDownload({ id = "c1", chapter = "1" }, TITLE, p1)
    local p2 = cbz("Lantern Road Vol.01 Ch.002.cbz", { id = "d0000002-0000-4000-8000-000000000002", chapter = "2",
        volume = "1", title = "A Chapter, With Comma", pages = 18, groups = { "Example Scans", "Other" }, lang = "en" })
    Store.reconcileNow()
    local d = Store.download("d0000002-0000-4000-8000-000000000002")
    assert(d, "not put back")
    eq(d.path, p2); eq(d.manga_id, TITLE.id); eq(d.chapter, "2"); eq(d.volume, "1")
    eq(d.title, "A Chapter, With Comma"); eq(d.pages, 18); eq(d.groups[2], "Other"); eq(d.lang, "en")
    assert(d.bytes and d.bytes > 0, "no size")
    DB.closeAll(); Store._reset()
    assert(Store.download("d0000002-0000-4000-8000-000000000002"), "not written to the index")
end)

test("reconcile: a whole volume comes back under its title, its record from the file", function()
    reconFresh()
    local p = cbz("Lantern Road Vol.02.cbz", nil,
        A.comicInfo(TITLE, { title = "Lantern Road, Volume 2", volume = "2", pages = 60, lang = "en" }))
    Store.reconcileNow()
    local v = Store.volumeDownload(TITLE.id, "2")
    assert(v and v.path == p, "the volume was not put back")
    eq(Store.dl_manga[TITLE.id].title, "Lantern Road")
    eq(Store.downloadedManga()[1].manga.title, "Lantern Road")
end)

-- A file found again carries an older version's metadata (a bare "Volume
-- 2" title, no span, the CBZ's first page as its cover): it is handed to the
-- metadata pass as it is taken, not left for the next launch.
test("reconcile: what is found again goes to the metadata pass at once", function()
    reconFresh()
    local p = cbz("Lantern Road Vol.02.cbz", nil,
        A.comicInfo(TITLE, { title = "Lantern Road, Volume 2", volume = "2", pages = 60, lang = "en" }))
    local got = {}
    Store.META_V = 1
    Store.amend = function(items, mark, done)
        for _i, it in ipairs(items) do got[#got + 1] = it; mark(it) end
        done()
    end
    Store.reconcileNow()
    Store.amend, Store.META_V = nil, nil
    local hit
    for _i, it in ipairs(got) do if it.entry.path == p then hit = it end end
    assert(hit, "the volume found again was not brought up to date")
    eq(hit.kind, "volume"); eq(hit.manga.title, "Lantern Road")
    eq(Store.volumeDownload(TITLE.id, "2").meta_v, 1, "not marked")
end)

-- oldInfo(ch) -> a chapter's ComicInfo as earlier versions wrote it, with
-- no link to its title.
local function oldInfo(ch)
    return (A.comicInfo(TITLE, ch):gsub("<Notes>[^<]*</Notes>", "<Notes>Downloaded from MangaDex.</Notes>"))
end

test("reconcile: a chapter carrying its title link is put back with no download beside it", function()
    reconFresh()
    cbz("Lantern Road Ch.005.cbz", { id = "c5", chapter = "5" })
    Store.reconcileNow()
    eq((Store.download("c5") or {}).manga_id, TITLE.id)
end)

test("reconcile: a series name alone is not enough to take a chapter", function()
    reconFresh()
    Store.holdManga(TITLE)                     -- a stored title of that name
    cbz("Lantern Road Ch.005.cbz", nil, oldInfo({ id = "c5", chapter = "5" }))
    Store.reconcileNow()
    eq(Store.downloadCount(), 0)
end)

test("reconcile: other tools' CBZs are left alone, MangaDex links or not", function()
    reconFresh()
    local p1 = cbz("Lantern Road Ch.001.cbz", { id = "c1", chapter = "1" })
    Store.addDownload({ id = "c1", chapter = "1" }, TITLE, p1)
    -- Named another way, though its ComicInfo is MangaDex's.
    cbz("Lantern Road - c002.cbz", { id = "c2", chapter = "2" })
    -- Named as Bookshelf would, but another site's, or no ComicInfo.
    cbz("Lantern Road Ch.003.cbz", nil, "<ComicInfo><Series>Lantern Road</Series><Number>3</Number>"
        .. "<Web>https://example.org/chapter/c3</Web></ComicInfo>")
    cbz("Lantern Road Ch.004.cbz", nil, false)
    -- In another folder than its series'.
    os.execute("mkdir -p '" .. MDIR .. "/Elsewhere'")
    local w = Archiver.Writer:new{}
    assert(w:open(MDIR .. "/Elsewhere/Lantern Road Ch.006.cbz", "zip"))
    w:addFileFromMemory("ComicInfo.xml", A.comicInfo(TITLE, { id = "c6", chapter = "6" }), os.time())
    w:close()
    Store.reconcileNow()
    eq(Store.downloadCount(), 1, "a file Bookshelf did not name was taken")
end)

test("reconcile: an older chapter with an indexed download beside it is put back", function()
    reconFresh()
    local p1 = cbz("Lantern Road Ch.001.cbz", { id = "c1", chapter = "1" })
    Store.addDownload({ id = "c1", chapter = "1" }, TITLE, p1)
    cbz("Lantern Road Ch.002.cbz", nil, oldInfo({ id = "c2", chapter = "2" }))
    Store.reconcileNow()
    eq((Store.download("c2") or {}).manga_id, TITLE.id)
end)

test("reconcile: downloads a deleted database lost come back from their files", function()
    reconFresh()
    Store.addDownload({ id = "c1", chapter = "1" }, TITLE, cbz("Lantern Road Ch.001.cbz", { id = "c1", chapter = "1" }))
    Store.addVolume(TITLE, "2", cbz("Lantern Road Vol.02.cbz", nil,
        A.comicInfo(TITLE, { title = "Lantern Road, Volume 2", volume = "2", pages = 60 })), { pages = 60 })
    DB.closeAll(); Store._reset()
    os.remove(USER .. "/" .. DB.USER_NAME)
    eq(Store.downloadCount(), 0)
    Store.reconcileNow()
    assert(Store.download("c1"), "the chapter did not come back")
    assert(Store.volumeDownload(TITLE.id, "2"), "the volume did not come back")
end)

test("reconcile: a few files at a time", function()
    reconFresh()
    local p1 = cbz("Lantern Road Ch.001.cbz", { id = "c1", chapter = "1" })
    Store.addDownload({ id = "c1", chapter = "1" }, TITLE, p1)
    for i = 2, 7 do cbz("Lantern Road Ch.00" .. i .. ".cbz", { id = "c" .. i, chapter = tostring(i) }) end
    local opened, real = 0, Store.readComicInfo
    Store.readComicInfo = function(p) opened = opened + 1 return real(p) end
    Store._reconcileStart()
    local steps = 0
    while Store._reconcileStep(2) do
        steps = steps + 1
        assert(opened <= 2 * steps, "a step went over its budget")
    end
    Store.readComicInfo = real
    eq(opened, 6); eq(Store.downloadCount(), 7)
end)

test("reconcile: a file is opened once until it changes, and one not named so never", function()
    reconFresh()
    local p = cbz("Lantern Road Ch.005.cbz", nil, oldInfo({ id = "c5", chapter = "5" }))   -- not taken
    cbz("Lantern Road - c006.cbz", { id = "c6", chapter = "6" })                           -- not ours
    cbz("Lantern Road Ch.007.cbz", nil, false)                                             -- no ComicInfo
    local opened, real = {}, Store.readComicInfo
    Store.readComicInfo = function(path) opened[#opened + 1] = path return real(path) end
    Store.reconcileNow()
    eq(#opened, 2, "opened: " .. table.concat(opened, ", "))
    for _i, o in ipairs(opened) do assert(not o:find("c006"), "a file named another way was opened") end
    -- The next session opens neither again.
    DB.closeAll(); Store._reset()
    opened = {}
    Store.reconcileNow()
    eq(#opened, 0, "opened again unchanged")
    -- Changed (a newer download over it): looked into again.
    local f = assert(io.open(p, "ab")); f:write("more"); f:close()
    DB.closeAll(); Store._reset()
    opened = {}
    Store.reconcileNow()
    eq(#opened, 1)
    Store.readComicInfo = real
end)

test("reconcile: the first shelf schedules it once, after a delay", function()
    reconFresh()
    local scheduled = {}
    local savedUI = package.loaded["ui/uimanager"]
    package.loaded["ui/uimanager"] = { scheduleIn = function(_s, d, f) scheduled[#scheduled + 1] = d end,
                                       unschedule = function() end }
    Store.level("a"); Store.level("b")
    package.loaded["ui/uimanager"] = savedUI
    eq(#scheduled, 2, "prune and reconcile, once each")
    for _i, d in ipairs(scheduled) do assert(d >= 5, "right away") end
end)

end

print(string.format("mangadex prune: %d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
