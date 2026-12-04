--[[
bookshelf_mangadex_store.lua -- what the UI process knows about MangaDex.

  levels     one shelf level's titles (a list's pages so far), by cache key
  manga      title records, by manga id
  chapters   a title's chapters, volume covers and read markers, by manga id
  probe      whether a title has chapters to read here (and its first
             ones, for box sets), by manga id
  downloads  chapters on the device: chapter id -> where and what

Levels, titles, chapters and probes are a cache (cache/bookshelf/mangadex;
the probes in its SQLite file, lib/bookshelf_mangadex_db), written so a
shelf still shows when the reader is offline, and safe to lose. The
download index is not a cache: it is how a downloaded chapter is known to be
one, so it lives with the settings (settings/bookshelf/mangadex.sqlite3;
in memory only for a session where SQLite cannot open).

Everything here is in memory first and written at the end of the job that
changed it, never on a paint (the probes a few seconds after the last
change, in one batch, and on exit).

M.gen counts changes to anything a shelf is built from; the source keeps
the records it built until it moves (lib/bookshelf_mangadex_source).
M.dl_gen counts changes to the download index alone (downloads, volumes,
their sizes, chapters finished here) and M.ch_gen to the chapter lists
held, so a card built from those is not rebuilt for every cover landing.
M.sz_gen counts size fills alone (only the Downloads card shows sizes) and
M.mg_gen the stored manga records whose status, content rating or title
changed (or that are new).
]]

local Serial = require("lib/bookshelf_mangadex_serial")
local DB = require("lib/bookshelf_mangadex_db")

local M = {}

M.levels, M.manga, M.chapters, M.probe = {}, {}, {}, {}
M.downloads, M.dl_manga = nil, nil    -- loaded on first use
M.done_local = nil                    -- chapter id -> true: finished here
M.gen = 0
local function bump() M.gen = M.gen + 1 end
M.bump = bump
M.dl_gen, M.ch_gen, M.sz_gen, M.mg_gen = 0, 0, 0, 0
local function dlBump() M.dl_gen = M.dl_gen + 1; bump() end
local function chBump() M.ch_gen = M.ch_gen + 1; bump() end

-- holdManga(rec) -- keep a title's record; counts in mg_gen only when what a
-- card reads from it (status, content rating, title) is new or different.
local function holdManga(rec)
    local old = M.manga[rec.id]
    if not old or old.status ~= rec.status or old.rating ~= rec.rating
            or old.title ~= rec.title then
        M.mg_gen = M.mg_gen + 1
    end
    M.manga[rec.id] = rec
end
M.holdManga = holdManga

-- Paths. A seam for tests (they point these at a temp dir).
function M.cacheDir()
    return require("lib/bookshelf_paths").cacheDir() .. "/mangadex"
end
function M.settingsDir()
    return require("lib/bookshelf_paths").settingsDir()
end

local _made = {}
-- mkdirs(path): make a folder and its parents. The path may be relative:
-- on Kindle and Kobo KOReader's data dir is ".", so the cache is
-- "./cache/...", and building it up from "/" made "/./cache", under the
-- read-only root, where every mkdir failed. Remembered only once it exists.
local function mkdirs(path)
    if _made[path] then return end
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok and lfs) then
        os.execute("mkdir -p " .. require("lib/bookshelf_http").shellQuote(path))
        return
    end
    local acc = (path:sub(1, 1) == "/") and "" or nil
    for part in path:gmatch("[^/]+") do
        acc = acc and (acc .. "/" .. part) or part
        if lfs.attributes(acc, "mode") ~= "directory" then lfs.mkdir(acc) end
    end
    _made[path] = lfs.attributes(path, "mode") == "directory" or nil
end
M._mkdirs = mkdirs

local function exists(path)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok and lfs then return lfs.attributes(path, "mode") == "file" end
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end
M.exists = exists

-- djb2 of a cache key, for its file name.
local function hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return string.format("%08x", h)
end
M.hash = hash

local function safeId(id) return (tostring(id):gsub("[^%w%-]", "")) end

-- ── Covers ────────────────────────────────────────────────────────────────

-- coverPath(manga_id, file_name) -> where a title's (or a volume's) cover
-- thumbnail is kept on the device.
function M.coverPath(manga_id, file_name)
    if not (manga_id and file_name) then return nil end
    return M.cacheDir() .. "/covers/" .. safeId(manga_id) .. "/"
        .. (tostring(file_name):gsub("[^%w%-%._]", "_")) .. ".512.jpg"
end

-- coverIfHeld(manga_id, file_name) -> the path when the file is there.
-- Asked per record on every fetch, so it remembers answers (a cover never
-- goes away while Bookshelf runs, except through clearCache).
local _cover_known = {}   -- id \0 file -> path, or false
function M.coverIfHeld(manga_id, file_name)
    if not (manga_id and file_name) then return nil end
    local key = manga_id .. "\0" .. file_name
    local known = _cover_known[key]
    if known == nil then
        local p = M.coverPath(manga_id, file_name)
        known = (p and exists(p)) and p or false
        _cover_known[key] = known
    end
    return known or nil
end
-- coverArrived(manga_id, file_name) -- a cover job fetched it.
function M.coverArrived(manga_id, file_name)
    _cover_known[manga_id .. "\0" .. file_name] = M.coverPath(manga_id, file_name)
    bump()
end

-- ── Levels ────────────────────────────────────────────────────────────────

local function levelFile(key) return M.cacheDir() .. "/levels/" .. hash(key) .. ".lua" end

-- level(key) -> the held level, read from disk on first ask.
-- used(path) -- a cache file read: its time moves, so the prune (below)
-- counts it as in use. Once per file a session, on its first read.
local function used(path)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok and lfs and lfs.touch then pcall(lfs.touch, path) end
end

function M.level(key)
    M.schedulePrune()
    M.scheduleReconcile()
    local l = M.levels[key]
    if l == nil then
        l = Serial.readFile(levelFile(key))
        if type(l) == "table" and type(l.items) == "table" then
            l.from_disk = true
            used(levelFile(key))
            for _i, rec in ipairs(l.items) do
                if type(rec) == "table" and rec.id and not M.manga[rec.id] then holdManga(rec) end
            end
        else
            l = false
        end
        M.levels[key] = l
    end
    return l or nil
end

-- putLevel(key, result, append) -- a list job's answer. A paged list grows
-- by appending; anything else replaces.
function M.putLevel(key, res, append)
    local l = append and M.levels[key] or nil
    local items = {}
    if l and type(l.items) == "table" and not l.from_disk then
        for _i, id in ipairs(l.items) do items[#items + 1] = id end
    end
    local seen = {}
    for _i, rec in ipairs(items) do seen[rec.id] = true end
    local added = 0
    for _i, rec in ipairs(res.items or {}) do
        holdManga(rec)
        if not seen[rec.id] then
            seen[rec.id] = true
            items[#items + 1] = rec
            added = added + 1
        end
    end
    l = { items = items, total = res.total or #items, complete = res.complete or nil,
          at = os.time(), name = res.name }
    if not res.complete and #items >= (res.total or 0) then l.complete = true end
    -- A further page that brought nothing new is the end, whatever the
    -- total said: asking again would bring nothing again, on every redraw.
    if append and added == 0 then l.complete = true end
    M.levels[key] = l
    bump()
    mkdirs(M.cacheDir() .. "/levels")
    Serial.writeFile(levelFile(key), l)
    return l
end

function M.dropLevel(key)
    M.levels[key] = false
    bump()
    os.remove(levelFile(key))
end

-- ── Chapters ──────────────────────────────────────────────────────────────
-- The list is a file per title (read when the title is first opened). Its
-- read marks are rows in the cache database (chapter_read), so a mark is a
-- row, not a rewrite of the whole list: 200 KB for a long series, on every
-- chapter marked. The file says whether the marks are known (`read_db`; a
-- list fetched signed out has none). Without SQLite the marks stay in the
-- file, as before.

local function chaptersFile(id) return M.cacheDir() .. "/chapters/" .. safeId(id) .. ".lua" end

-- The cache database's functions are defined with the probes, below.
local cacheDb

-- marksOf(manga_id) -> { [chapter_id] = true } from the database, or nil.
local function marksOf(manga_id)
    return DB.with("cache", M.cacheDir(), function()
        local read = {}
        for _i, r in ipairs(DB.rows("cache", "SELECT chapter_id FROM chapter_read WHERE manga_id=?", manga_id)) do
            read[r[1]] = true
        end
        return read
    end, nil)
end

-- replaceMarks(manga_id, read) -> true when the title's marks are now
-- exactly `read`.
local function replaceMarks(manga_id, read)
    return DB.tx("cache", M.cacheDir(), function()
        DB.run("cache", "DELETE FROM chapter_read WHERE manga_id=?", manga_id)
        for id, v in pairs(read or {}) do
            if v then DB.run("cache", "INSERT OR IGNORE INTO chapter_read (manga_id, chapter_id) VALUES (?,?)",
                manga_id, tostring(id)) end
        end
    end)
end

-- writeChapters(manga_id, c) -- the list file; the marks only where they
-- cannot go to the database.
local function writeChapters(manga_id, c)
    mkdirs(M.cacheDir() .. "/chapters")
    if c.read_db then
        Serial.writeFile(chaptersFile(manga_id), { chapters = c.chapters, volume_covers = c.volume_covers,
                                                   at = c.at, read_db = true })
    else
        Serial.writeFile(chaptersFile(manga_id), { chapters = c.chapters, volume_covers = c.volume_covers,
                                                   at = c.at, read = c.read })
    end
end

function M.chaptersOf(manga_id)
    local c = M.chapters[manga_id]
    if c == nil then
        c = Serial.readFile(chaptersFile(manga_id))
        if type(c) ~= "table" or type(c.chapters) ~= "table" then c = false
        else
            c.from_disk = true
            used(chaptersFile(manga_id))
            if c.read_db then
                -- Known, and in the database. When it cannot be read now the
                -- list shows none, but still says they are there: a mark set
                -- meanwhile is added to them, never put in their place.
                c.read = cacheDb() and marksOf(manga_id) or nil
            elseif type(c.read) == "table" and cacheDb() and replaceMarks(manga_id, c.read) then
                -- A list written with its marks inside (before the database,
                -- or a session without it): taken across once.
                c.read_db = true
                writeChapters(manga_id, c)
            end
        end
        M.chapters[manga_id] = c
    end
    return c or nil
end

function M.putChapters(manga_id, res)
    local c = { chapters = res.chapters or {}, volume_covers = res.volume_covers or {},
                read = res.read, at = os.time() }
    -- Marks the server sent replace the title's; none sent (signed out)
    -- leaves the list without any.
    if cacheDb() and replaceMarks(manga_id, res.read) then
        c.read_db = res.read ~= nil or nil
    end
    M.chapters[manga_id] = c
    chBump()
    writeChapters(manga_id, c)
    return c
end

-- Marks waiting to be written: manga id -> { [chapter id] = true / false }.
local _marks_dirty = {}
local function writeMarks()
    local dirty = _marks_dirty
    if next(dirty) == nil then return end
    _marks_dirty = {}
    if not cacheDb() then return end
    DB.tx("cache", M.cacheDir(), function()
        for mid, ids in pairs(dirty) do
            for id, read in pairs(ids) do
                if read then
                    DB.run("cache", "INSERT OR IGNORE INTO chapter_read (manga_id, chapter_id) VALUES (?,?)", mid, id)
                else
                    DB.run("cache", "DELETE FROM chapter_read WHERE manga_id=? AND chapter_id=?", mid, id)
                end
            end
        end
    end)
end

-- setRead(manga_id, ids, read) -- after a mark-read the server took.
function M.setRead(manga_id, ids, read)
    local c = M.chaptersOf(manga_id)
    if not c then return end
    local first = c.read == nil
    c.read = c.read or {}
    for _i, id in ipairs(ids) do c.read[id] = read and true or nil end
    bump()
    if not c.read_db and first and cacheDb() and replaceMarks(manga_id, c.read) then
        -- The list had no marks (fetched signed out): it says it has now.
        c.read_db = true
        writeChapters(manga_id, c)
        return
    end
    if c.read_db then
        -- Row by row: the title's other marks are left as they are.
        local d = _marks_dirty[manga_id] or {}
        _marks_dirty[manga_id] = d
        for _i, id in ipairs(ids) do d[id] = read and true or false end
        if M._write_now then writeMarks() else DB.soon("marks", writeMarks) end
        return
    end
    writeChapters(manga_id, c)
end

-- ── Probes (is there anything to read; box-set spines before opening) ────
-- One row per title in the cache database (lib/bookshelf_mangadex_db), read
-- a shelf at a time (prefetchProbes) or a title at a time, and written in
-- one batch a few seconds after the last answer. A row costs the same
-- whatever the rest holds, so there is no cap on titles: answers go by age.
-- Without SQLite the answers are kept for the session only.

M.PROBE_TTL = 24 * 3600
M.PROBE_FAILED_TTL = 3600
M.FLUSH_DELAY_S = 5
-- Answers not seen for this long go, and past this many rows the oldest.
M.PROBE_KEEP_S = 30 * 86400
M.PROBE_MAX_ROWS = 5000
M.PROBE_PRUNE_EVERY = 50  -- batches between those checks
-- Answers held in memory past this many are let go (not ones waiting to be
-- written) before the next shelf's are read: the database has them.
M.PROBE_MEMO_MAX = 600

-- cacheDb() -> true when the cache database is open. Its folder is made
-- once a session.
local _cache_db = nil      -- cache dir -> true / false, this session
cacheDb = function()
    if M._detached or not DB.available() then return false end
    local dir = M.cacheDir()
    local known = _cache_db and _cache_db[dir]
    if known ~= nil then return known and DB.open("cache", dir) ~= nil end
    mkdirs(dir)
    local ok = DB.open("cache", dir) ~= nil
    _cache_db = { [dir] = ok }
    return ok
end
M._cacheDb = cacheDb

local _probe_dirty = {}
local _probe_writes = 0     -- batches written this session

local function rowToProbe(row)
    local e = Serial.decode(row[2])
    if type(e) ~= "table" then return false end
    e.at = tonumber(row[3]) or e.at
    return e
end

function M.probeOf(manga_id)
    local p = M.probe[manga_id]
    if p == nil then
        p = false
        if manga_id and cacheDb() then
            p = DB.with("cache", M.cacheDir(), function()
                local r = DB.rows("cache", "SELECT manga_id, data, at FROM probe WHERE manga_id=?", manga_id)[1]
                return r and rowToProbe(r) or false
            end, false)
        end
        M.probe[manga_id] = p
    end
    return p or nil
end

-- prefetchProbes(ids) -> how many were found: a shelf's probes in one
-- query, so each title's probeOf after it is a table lookup. A title not
-- found is remembered as having none.
function M.prefetchProbes(ids)
    if type(ids) ~= "table" then return 0 end
    local want = {}
    for _i, id in ipairs(ids) do
        if type(id) == "string" and M.probe[id] == nil then want[#want + 1] = id end
    end
    if #want == 0 then return 0 end
    local found = 0
    if cacheDb() then
        local n = 0
        for _id in pairs(M.probe) do n = n + 1 end
        if n + #want > M.PROBE_MEMO_MAX then
            -- Kept: those waiting to be written, and this shelf's own.
            local keep = {}
            for id in pairs(_probe_dirty) do keep[id] = M.probe[id] end
            for _i, id in ipairs(ids) do keep[id] = M.probe[id] end
            M.probe = keep
        end
        found = DB.with("cache", M.cacheDir(), function()
            local n = 0
            local CHUNK = 200   -- SQLite's limit on parameters is finite
            local unpack_fn = unpack or table.unpack
            for from = 1, #want, CHUNK do
                local to = math.min(from + CHUNK - 1, #want)
                local marks, args = {}, {}
                for i = from, to do marks[#marks + 1] = "?"; args[#args + 1] = want[i] end
                -- NOT `unpack and unpack(args)`: `a and f()` keeps only the
                -- first value, and the shelf would come back with one row.
                for _i, r in ipairs(DB.rows("cache", "SELECT manga_id, data, at FROM probe WHERE manga_id IN ("
                        .. table.concat(marks, ",") .. ")", unpack_fn(args))) do
                    M.probe[r[1]] = rowToProbe(r)
                    n = n + 1
                end
            end
            return n
        end, 0)
    end
    for _i, id in ipairs(want) do
        if M.probe[id] == nil then M.probe[id] = false end
    end
    return found
end

local function writeProbes()
    local dirty = _probe_dirty
    if next(dirty) == nil then return end
    _probe_dirty = {}
    if not cacheDb() then return end
    local now = os.time()
    DB.tx("cache", M.cacheDir(), function()
        for id in pairs(dirty) do
            local e = M.probe[id]
            if type(e) == "table" then
                DB.run("cache", "INSERT OR REPLACE INTO probe (manga_id, at, seen, data) VALUES (?,?,?,?)",
                    id, tonumber(e.at) or 0, now, Serial.encode(e))
            end
        end
        -- Kept bounded, with the first batch of a session and every so many
        -- after: by age, then the oldest past the row limit (a reader
        -- browsing thousands of titles a month). Not every batch: the count
        -- reads the whole table.
        if _probe_writes % M.PROBE_PRUNE_EVERY == 0 then
            DB.run("cache", "DELETE FROM probe WHERE seen < ?", now - M.PROBE_KEEP_S)
            local n = DB.count("cache", "SELECT COUNT(*) FROM probe")
            if n > M.PROBE_MAX_ROWS then
                DB.run("cache", "DELETE FROM probe WHERE manga_id IN (SELECT manga_id FROM probe "
                    .. "ORDER BY seen ASC, at ASC LIMIT ?)", n - M.PROBE_MAX_ROWS)
            end
        end
        _probe_writes = _probe_writes + 1
    end)
end

-- flush() -- write what waits (on exit; the probes, the read marks).
function M.flush() DB.flush() end
M.flushProbes = M.flush

-- putProbe(map) -- answers from a probe job (or a title just opened). A
-- quick answer (is there anything?) never replaces a fuller one that also
-- knows the first chapters, while it agrees on how many uploads there are;
-- a different number means the fuller one's list is out of date, so it
-- goes, and the next whole shelf asks again.
function M.putProbe(map)
    local t = os.time()
    for id, entry in pairs(map or {}) do
        if type(entry) == "table" then
            local old = M.probeOf(id)
            if old and old.chapters and not entry.chapters and not entry.failed
                    and (entry.readable or 0) > 0 and entry.readable == old.readable then
                old.readable, old.at = entry.readable, t
                old.first = entry.first or old.first
            else
                -- `stale`: an answer that must not count as fresh (a title
                -- opened before any shelf probed it).
                entry.at = entry.stale and 0 or t
                entry.stale = nil
                M.probe[id] = entry
            end
            _probe_dirty[id] = true
        end
    end
    bump()
    -- Written a little later, once, however many jobs land meanwhile.
    if M._write_now then
        writeProbes()
    else
        DB.soon("probes", writeProbes)
    end
end

-- ── Downloads ─────────────────────────────────────────────────────────────


local _by_path = {}
-- Whole volumes downloaded as one book (Source.downloadVolume):
--   M.volumes[manga_id .. "|" .. volume] = { path, manga_id, volume, title,
--       pages, lang, at, chapters = { { id, chapter, title, start, last } } }
-- with their paths, and each chapter in one, indexed.
local _vol_by_path, _vol_by_ch = {}, {}
local function volKey(manga_id, volume) return tostring(manga_id) .. "|" .. tostring(volume) end
M.volKey = volKey
local function indexVolume(key, v)
    _vol_by_path[v.path] = key
    for _i, r in ipairs(v.chapters or {}) do
        if type(r) == "table" and r.id then _vol_by_ch[r.id] = { key = key, start = r.start } end
    end
end

-- ── Where the index is kept ──────────────────────────────────────────────
-- In the user database (lib/bookshelf_mangadex_db), a row per chapter,
-- volume, title and queued mark, each written as it changes. The tables in
-- memory stay what everything reads; touch() names the rows a change made,
-- and saveDownloads writes those, in one transaction, at once, not a few
-- seconds later as the cache does: a crash of KOReader just after a chapter
-- lands keeps it. (synchronous=NORMAL: the commit survives KOReader going
-- down, but power lost in the same moment can take the last commits.)
--
-- Without SQLite, or when the database will not open, the session runs
-- from memory: what it downloads is found again from the files by the next
-- session that has the database (reconcile, below). Tests that run without
-- SQLite stand a table in for the database (M._persist).

local _user_db = nil       -- settings dir -> true / false, this session
local _dl_db = false       -- this session's index is in the database
local _dl_dirty = {}       -- table -> { key = true }
M._persist = nil

local function touch(tbl, key)
    if key == nil then return end
    local t = _dl_dirty[tbl]
    if not t then t = {}; _dl_dirty[tbl] = t end
    t[key] = true
end

local function enc(v) return Serial.encode(v) end

-- writeRows(dirty) -- the named rows, as the index holds them now (absent:
-- deleted). Inside a transaction.
local function writeRows(dirty)
    local function each(tbl, fn) for key in pairs(dirty[tbl] or {}) do fn(key) end end
    -- put(present, sql_put, sql_del, key, ...) -- the row as it is now.
    local function put(present, sql_put, sql_del, key, ...)
        if present then DB.run("user", sql_put, key, ...) else DB.run("user", sql_del, key) end
    end
    local function idOf(v) return v ~= nil and tostring(v) or nil end
    each("download", function(id)
        local d = M.downloads[id]
        put(type(d) == "table", "INSERT OR REPLACE INTO download (id, manga_id, data) VALUES (?,?,?)",
            "DELETE FROM download WHERE id=?", id, d and idOf(d.manga_id), d and enc(d))
    end)
    each("volume", function(key)
        local v = M.volumes[key]
        put(type(v) == "table", "INSERT OR REPLACE INTO volume (key, manga_id, data) VALUES (?,?,?)",
            "DELETE FROM volume WHERE key=?", key, v and idOf(v.manga_id), v and enc(v))
    end)
    each("manga", function(id)
        local m = M.dl_manga[id]
        put(type(m) == "table", "INSERT OR REPLACE INTO dl_manga (id, data) VALUES (?,?)",
            "DELETE FROM dl_manga WHERE id=?", id, m and enc(m))
    end)
    each("done", function(id)
        put(M.done_local[id] == true, "INSERT OR IGNORE INTO done_local (id) VALUES (?)",
            "DELETE FROM done_local WHERE id=?", id)
    end)
    each("sread", function(id)
        local q = M.sync.read[id]
        put(type(q) == "table", "INSERT OR REPLACE INTO sync_read (id, manga_id, r) VALUES (?,?,?)",
            "DELETE FROM sync_read WHERE id=?", id, q and idOf(q.m), q and (q.r and 1 or 0))
    end)
    each("sstart", function(id)
        local st = M.sync.start[id]
        put(type(st) == "string", "INSERT OR REPLACE INTO sync_start (manga_id, status) VALUES (?,?)",
            "DELETE FROM sync_start WHERE manga_id=?", id, st)
    end)
    each("started", function(id)
        local st = M.sync.started[id]
        put(type(st) == "string", "INSERT OR REPLACE INTO sync_started (manga_id, status) VALUES (?,?)",
            "DELETE FROM sync_started WHERE manga_id=?", id, st)
    end)
end

local function indexTables()
    return { chapters = M.downloads, manga = M.dl_manga, read = M.done_local, sync = M.sync,
             volumes = M.volumes }
end

local function saveDownloads()
    -- Nothing at all once the plugin's files are deleted (detachStorage).
    if M._detached then return end
    if not _dl_db then
        if M._persist then M._persist.index = Serial.decode(Serial.encode(indexTables())) end
        _dl_dirty = {}
        return
    end
    local dirty = _dl_dirty
    if next(dirty) == nil then return end
    -- Kept when it failed: the next change, or the flush on exit, writes them.
    if DB.tx("user", M.settingsDir(), function() writeRows(dirty) end) then _dl_dirty = {} end
end

-- flush() also writes index rows a failed write left waiting (a busy or
-- full disk as a chapter landed), on exit and wherever else it is called.
local flushCache = M.flush
function M.flush()
    flushCache()
    if _dl_db and next(_dl_dirty) ~= nil then saveDownloads() end
end
M.flushProbes = M.flush

-- userDb() -> true when this session's index is in the database.
local function userDb()
    if M._detached or not DB.available() then return false end
    local dir = M.settingsDir()
    local known = _user_db and _user_db[dir]
    if known ~= nil then return known end
    mkdirs(dir)
    local ok = DB.open("user", dir) ~= nil
    _user_db = { [dir] = ok }
    return ok
end

local function decodeRow(text)
    local v = Serial.decode(text)
    return type(v) == "table" and v or nil
end

-- readDb() -> the index tables, from the database, or nil.
local function readDb()
    return DB.with("user", M.settingsDir(), function()
        local t = { chapters = {}, manga = {}, read = {}, volumes = {},
                    sync = { read = {}, start = {}, started = {} } }
        for _i, r in ipairs(DB.rows("user", "SELECT id, data FROM download")) do t.chapters[r[1]] = decodeRow(r[2]) end
        for _i, r in ipairs(DB.rows("user", "SELECT key, data FROM volume")) do t.volumes[r[1]] = decodeRow(r[2]) end
        for _i, r in ipairs(DB.rows("user", "SELECT id, data FROM dl_manga")) do t.manga[r[1]] = decodeRow(r[2]) end
        for _i, r in ipairs(DB.rows("user", "SELECT id FROM done_local")) do t.read[r[1]] = true end
        for _i, r in ipairs(DB.rows("user", "SELECT id, manga_id, r FROM sync_read")) do
            t.sync.read[r[1]] = { m = r[2], r = tonumber(r[3]) == 1 }
        end
        for _i, r in ipairs(DB.rows("user", "SELECT manga_id, status FROM sync_start")) do t.sync.start[r[1]] = r[2] end
        for _i, r in ipairs(DB.rows("user", "SELECT manga_id, status FROM sync_started")) do t.sync.started[r[1]] = r[2] end
        return t
    end, nil)
end

-- Read once a session, and checked against the disk then (a chapter deleted
-- from the file browser stops counting) with one listing per title folder,
-- not a stat per chapter. After that the index is trusted: Bookshelf tells
-- the source when a book's file changes (invalidate), and open() checks the
-- one file it is about to open.
local function loadDownloads()
    if M.downloads then return end
    _dl_dirty = {}
    local t
    _dl_db = userDb()
    if _dl_db then t = readDb() end
    if not t then
        _dl_db = false
        t = M._persist and Serial.decode(Serial.encode(M._persist.index or {})) or nil
    end
    M.downloads = type(t) == "table" and type(t.chapters) == "table" and t.chapters or {}
    M.dl_manga = type(t) == "table" and type(t.manga) == "table" and t.manga or {}
    M.done_local = type(t) == "table" and type(t.read) == "table" and t.read or {}
    local sy = type(t) == "table" and type(t.sync) == "table" and t.sync or {}
    M.sync = { read = type(sy.read) == "table" and sy.read or {},
               start = type(sy.start) == "table" and sy.start or {},
               started = type(sy.started) == "table" and sy.started or {} }
    M.volumes = type(t) == "table" and type(t.volumes) == "table" and t.volumes or {}
    _by_path, _vol_by_path, _vol_by_ch = {}, {}, {}
    local listed, gone = {}, false
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    local function present(d)
        if not (type(d) == "table" and type(d.path) == "string") then return false end
        local dir, name = d.path:match("^(.*)/([^/]+)$")
        if dir and ok and lfs then
            local names = listed[dir]
            if names == nil then
                names = false
                if lfs.attributes(dir, "mode") == "directory" then
                    names = {}
                    for f in lfs.dir(dir) do names[f] = true end
                end
                listed[dir] = names
            end
            return names and names[name] or false
        elseif not (ok and lfs) then
            return exists(d.path)
        end
        return false
    end
    for id, d in pairs(M.downloads) do
        if present(d) then
            _by_path[d.path] = id
        else
            M.downloads[id] = nil
            touch("download", id)
            gone = true
        end
    end
    for key, v in pairs(M.volumes) do
        if present(v) then
            indexVolume(key, v)
        else
            M.volumes[key] = nil
            touch("volume", key)
            gone = true
        end
    end
    -- Books an older version left get their metadata brought up to date,
    -- each once (amendPending).
    M.amendPending()
    if gone then saveDownloads() end
end

-- amendPending() -- the downloads not yet brought up to date (no meta_v
-- of the current version on their index entry: an older version's, or one
-- the lost-files pass found again) handed to Source.amend, which runs after
-- the shelf is shown and marks each it finishes. Marked per book, so a
-- book found later is seen to as well.
-- opts (a reader's refresh): manga_id limits it to one title's downloads,
-- now starts it on the next tick, done() runs when the pass has. Returns
-- true when there was something to do.
function M.amendPending(opts)
    if not (M.amend and M.downloads) then return false end
    opts = opts or {}
    local want = M.META_V or 1
    local items = {}
    local function add(kind, key, e)
        if type(e) == "table" and (tonumber(e.meta_v) or 0) < want
           and (not opts.manga_id or e.manga_id == opts.manga_id) then
            items[#items + 1] = { kind = kind, key = key, entry = e,
                                  manga = M.dl_manga[e.manga_id] or M.manga[e.manga_id] }
        end
    end
    for id, d in pairs(M.downloads) do add("download", id, d) end
    for key, v in pairs(M.volumes) do add("volume", key, v) end
    if #items == 0 then return false end
    local index = M.downloads
    pcall(M.amend, items, function(it)
        -- Not for an index read again since (the store reset).
        if M.downloads ~= index then return end
        M.markMeta(it.kind, it.key, it.entry)
    end, function()
        if M.downloads == index then saveDownloads() end
        if opts.done then opts.done() end
    end, opts.now and { now = true } or nil)
    return true
end

-- fillDownloadedManga(manga_id) -> the downloaded title's record, its
-- missing fields (genres and their ids, rating, cover, blurb) filled in from the title as
-- cached, when it is: a record made from a file's ComicInfo has only the
-- name, authors and blurb.
local FILL = { "tags", "tag_ids", "score", "rating", "cover_file", "description", "original_language", "related" }
function M.fillDownloadedManga(manga_id)
    loadDownloads()
    local d, c = M.dl_manga[manga_id], M.manga[manga_id]
    if type(d) ~= "table" then return type(c) == "table" and c or nil end
    if type(c) ~= "table" or c == d then return d end
    local did = false
    for _i, k in ipairs(FILL) do
        if d[k] == nil and c[k] ~= nil then d[k], did = c[k], true end
    end
    if did then
        touch("manga", manga_id)
        saveDownloads()
    end
    return d
end

-- markMeta(kind, key, entry) -- that download's metadata is up to date.
function M.markMeta(kind, key, entry)
    local t = kind == "volume" and M.volumes or M.downloads
    if not (t and key ~= nil and t[key] == entry and type(entry) == "table") then return end
    entry.meta_v = M.META_V or 1
    touch(kind == "volume" and "volume" or "download", key)
    saveDownloads()
end

-- inVolume(chapter_id) -> an entry for a chapter that came down inside a
-- whole volume: the volume's file, the page the chapter starts on.
local function inVolume(chapter_id)
    local at = _vol_by_ch[chapter_id]
    local v = at and M.volumes[at.key]
    if not v then return nil end
    for _i, r in ipairs(v.chapters or {}) do
        if r.id == chapter_id then
            return { path = v.path, manga_id = v.manga_id, volume = v.volume, chapter = r.chapter,
                     title = r.title, in_volume = at.key, start = r.start, at = v.at }
        end
    end
end

-- download(chapter_id) -> the index entry, or nil: the chapter's own file,
-- or the volume it came down in (entry.in_volume). Not checked against the
-- disk (see loadDownloads); downloadChecked is for the moment of opening.
function M.download(chapter_id)
    loadDownloads()
    return M.downloads[chapter_id] or inVolume(chapter_id)
end

function M.downloadChecked(chapter_id)
    loadDownloads()
    local d = M.download(chapter_id)
    if d and not exists(d.path) then
        M.removeDownload(chapter_id)
        return nil
    end
    return d
end

-- ── Whole volumes ─────────────────────────────────────────────────────────

function M.volumeDownload(manga_id, volume)
    loadDownloads()
    return M.volumes[volKey(manga_id, volume)]
end

function M.volumeChecked(manga_id, volume)
    local v = M.volumeDownload(manga_id, volume)
    if v and not exists(v.path) then
        M.removeVolume(volKey(manga_id, volume))
        return nil
    end
    return v
end

-- volumeByPath(path) -> key, entry for a downloaded volume's file.
function M.volumeByPath(path)
    loadDownloads()
    local key = _vol_by_path[path]
    return key, key and M.volumes[key] or nil
end

-- addVolume(manga, volume, path, res) -- res: title, pages, ranges, lang,
-- bytes (the file's size, when the worker knew it).
function M.addVolume(manga, volume, path, res)
    loadDownloads()
    local key = volKey(manga.id, volume)
    local v = {
        path = path, manga_id = manga.id, volume = volume, title = res.title,
        pages = res.pages, lang = res.lang, at = os.time(), chapters = res.ranges or {},
        bytes = tonumber(res.bytes),
    }
    M.volumes[key] = v
    indexVolume(key, v)
    -- Chapters downloaded one by one before stay as they are: their own
    -- files, read and synced as before.
    M.dl_manga[manga.id] = manga
    touch("volume", key); touch("manga", manga.id)
    dlBump()
    saveDownloads()
    return v
end

function M.removeVolume(key)
    loadDownloads()
    local v = M.volumes[key]
    M.volumes[key] = nil
    touch("volume", key)
    if v then
        _vol_by_path[v.path] = nil
        for _i, r in ipairs(v.chapters or {}) do
            if r.id and _vol_by_ch[r.id] and _vol_by_ch[r.id].key == key then _vol_by_ch[r.id] = nil end
        end
        local still = false
        for _id, other in pairs(M.downloads) do
            if other.manga_id == v.manga_id then still = true break end
        end
        for _k, other in pairs(M.volumes) do
            if other.manga_id == v.manga_id then still = true break end
        end
        if not still then M.dl_manga[v.manga_id] = nil; touch("manga", v.manga_id) end
    end
    dlBump()
    saveDownloads()
    return v
end

-- hasDownloads(manga_id) -> true when any chapter or volume of the title is
-- on the device (the index, as download() trusts it). One pass over the
-- index per change (M.gen), not one per title asked.
local _has, _has_gen = nil, -1
function M.hasDownloads(manga_id)
    loadDownloads()
    if _has_gen ~= M.gen or not _has then
        _has, _has_gen = {}, M.gen
        for _id, d in pairs(M.downloads) do if d.manga_id then _has[d.manga_id] = true end end
        for _k, v in pairs(M.volumes) do if v.manga_id then _has[v.manga_id] = true end end
    end
    return _has[manga_id] == true
end

-- titleDirOf(manga_id) -> the folder a title's downloads are in, from any
-- chapter or volume of it already on the device, or nil. New downloads go
-- there too: the folder's name is not worked out again (a change to how
-- names are cut must not split a title over two folders).
function M.titleDirOf(manga_id)
    if not manga_id then return nil end
    loadDownloads()
    local function dirOf(p) return type(p) == "string" and p:match("^(.*)/[^/]+$") or nil end
    for _id, d in pairs(M.downloads or {}) do
        if d.manga_id == manga_id and dirOf(d.path) then return dirOf(d.path) end
    end
    for _k, v in pairs(M.volumes or {}) do
        if v.manga_id == manga_id and dirOf(v.path) then return dirOf(v.path) end
    end
    return nil
end

-- downloadByPath(path) -> chapter id, entry.
function M.downloadByPath(path)
    loadDownloads()
    local id = _by_path[path]
    return id, id and M.downloads[id] or nil
end

-- forgetIfGone(path) -> true when an indexed chapter's or volume's file
-- has gone.
function M.forgetIfGone(path)
    local id = M.downloadByPath(path)
    if id and not exists(path) then
        M.removeDownload(id)
        return true
    end
    local key = M.volumeByPath(path)
    if key and not exists(path) then
        M.removeVolume(key)
        return true
    end
    return false
end

-- addDownload(chapter, manga, path, bytes) -- bytes: the file's size, when
-- the worker knew it (older entries have none; see fillSizes).
function M.addDownload(chapter, manga, path, bytes)
    loadDownloads()
    M.downloads[chapter.id] = {
        path = path, manga_id = manga.id, volume = chapter.volume, chapter = chapter.chapter,
        title = chapter.title, pages = chapter.pages, groups = chapter.groups,
        lang = chapter.lang, at = os.time(), bytes = tonumber(bytes),
    }
    _by_path[path] = chapter.id
    -- The title's record too, so the Downloaded shelf needs no network.
    M.dl_manga[manga.id] = manga
    touch("download", chapter.id); touch("manga", manga.id)
    dlBump()
    saveDownloads()
end

function M.removeDownload(chapter_id)
    loadDownloads()
    -- A chapter that came down in a volume goes with its volume.
    if not M.downloads[chapter_id] and _vol_by_ch[chapter_id] then
        return M.removeVolume(_vol_by_ch[chapter_id].key)
    end
    local d = M.downloads[chapter_id]
    M.downloads[chapter_id] = nil
    touch("download", chapter_id)
    if d then
        _by_path[d.path] = nil
        local still = false
        for _id, other in pairs(M.downloads) do
            if other.manga_id == d.manga_id then still = true break end
        end
        for _k, other in pairs(M.volumes) do
            if other.manga_id == d.manga_id then still = true break end
        end
        if not still then M.dl_manga[d.manga_id] = nil; touch("manga", d.manga_id) end
    end
    dlBump()
    saveDownloads()
    return d
end

-- finishedHere(chapter_id) -> the reader finished it on this device (kept
-- after its download is deleted, and without a MangaDex sign-in).
function M.finishedHere(chapter_id)
    loadDownloads()
    return M.done_local[chapter_id] == true
end
-- anyFinishedHere() -> a chapter has been finished on this device: when
-- not, a count of finished chapters is 0 without asking each one.
function M.anyFinishedHere()
    loadDownloads()
    return next(M.done_local) ~= nil
end
function M.setFinishedHere(chapter_id, done)
    loadDownloads()
    if (M.done_local[chapter_id] == true) == (done and true or false) then return end
    M.done_local[chapter_id] = done and true or nil
    touch("done", chapter_id)
    dlBump()
    saveDownloads()
end

-- ── What waits to go up to the reader's MangaDex account ─────────────────
-- Kept with the download index, so it survives a restart, being offline and
-- not being signed in yet (bookshelf_mangadex_source syncNow sends it).
--   sync.read[chapter_id]  = { m = manga_id, r = true (read) / false (unread) }
--   sync.start[manga_id]   = "reading" / "plan_to_read": the library status
--                            it should have at least
--   sync.started[manga_id] = the status already sent, so it goes up once

M.SYNC_READ_CAP = 2000
local STATUS_RANK = { plan_to_read = 1, reading = 2 }

function M.queueRead(chapter_id, manga_id, read)
    loadDownloads()
    local q = M.sync.read
    local cur = q[chapter_id]
    if cur and cur.r == (read and true or false) then return end
    if not cur then
        local n = 0
        for _k in pairs(q) do n = n + 1 end
        if n >= M.SYNC_READ_CAP then return end
    end
    q[chapter_id] = { m = manga_id, r = read and true or false }
    touch("sread", chapter_id)
    saveDownloads()
end

function M.queueStart(manga_id, status)
    loadDownloads()
    local rank = STATUS_RANK[status]
    if not rank then return end
    if (STATUS_RANK[M.sync.started[manga_id]] or 0) >= rank then return end
    if (STATUS_RANK[M.sync.start[manga_id]] or 0) >= rank then return end
    M.sync.start[manga_id] = status
    touch("sstart", manga_id)
    saveDownloads()
end

-- startedHere(manga_id) -> true when the reader has read the title here: a
-- reading status queued or sent for it, or a chapter of it marked read.
function M.startedHere(manga_id)
    loadDownloads()
    if M.sync.start[manga_id] or M.sync.started[manga_id] then return true end
    for _id, q in pairs(M.sync.read) do
        if type(q) == "table" and q.m == manga_id and q.r then return true end
    end
    return false
end

-- pendingSync() -> read queue, start queue (the live tables: do not edit)
function M.pendingSync()
    loadDownloads()
    return M.sync.read, M.sync.start
end

-- readSynced(ids, read) -- sent: off the queue, unless it changed meanwhile.
function M.readSynced(ids, read)
    loadDownloads()
    for _i, id in ipairs(ids) do
        local q = M.sync.read[id]
        if q and q.r == (read and true or false) then M.sync.read[id] = nil; touch("sread", id) end
    end
    saveDownloads()
end

function M.startSynced(manga_id, status)
    loadDownloads()
    if M.sync.start[manga_id] == status then M.sync.start[manga_id] = nil; touch("sstart", manga_id) end
    if (STATUS_RANK[status] or 0) > (STATUS_RANK[M.sync.started[manga_id]] or 0) then
        M.sync.started[manga_id] = status
        touch("started", manga_id)
    end
    saveDownloads()
end

-- downloadedManga() -> { { manga = rec, chapters = { {id=, entry}...} } }
-- Every title with a chapter on the device, its chapters in reading order.
function M.downloadedManga()
    loadDownloads()
    local by = {}
    local function group(manga_id)
        local g = by[manga_id]
        if not g then
            g = { manga = M.dl_manga[manga_id] or M.manga[manga_id]
                          or { id = manga_id, title = "", authors = {} },
                  chapters = {}, volumes = {} }
            by[manga_id] = g
        end
        return g
    end
    for key, v in pairs(M.volumes) do
        local g = group(v.manga_id)
        g.volumes[#g.volumes + 1] = { key = key, volume = v.volume, path = v.path, pages = v.pages,
                                      lang = v.lang, at = v.at, chapters = v.chapters }
    end
    for id, d in pairs(M.downloads) do
        local g = group(d.manga_id)
        g.chapters[#g.chapters + 1] = {
            id = id, volume = d.volume, chapter = d.chapter, title = d.title,
            pages = d.pages, groups = d.groups, lang = d.lang, path = d.path, at = d.at,
        }
    end
    local A = require("lib/bookshelf_mangadex_api")
    local out = {}
    for _id, g in pairs(by) do
        table.sort(g.chapters, A.chapterLess)
        table.sort(g.volumes, function(a, b)
            local ka, kb = A.numKey(a.volume), A.numKey(b.volume)
            if ka ~= kb then return ka < kb end
            return tostring(a.volume) < tostring(b.volume)
        end)
        out[#out + 1] = g
    end
    table.sort(out, function(a, b) return (a.manga.title or ""):lower() < (b.manga.title or ""):lower() end)
    return out
end

function M.downloadCount()
    loadDownloads()
    local n = 0
    for _ in pairs(M.downloads) do n = n + 1 end
    for _ in pairs(M.volumes) do n = n + 1 end
    return n
end

-- downloadBytes() -> total_bytes, unknown_count: the size of everything on
-- the device that has one recorded, and how many entries have none yet
-- (downloaded before sizes were recorded).
function M.downloadBytes()
    loadDownloads()
    local total, unknown = 0, 0
    local function add(e)
        local b = tonumber(e.bytes)
        if b then total = total + b else unknown = unknown + 1 end
    end
    for _id, d in pairs(M.downloads) do add(d) end
    for _k, v in pairs(M.volumes) do add(v) end
    return total, unknown
end

-- fillSizes(n) -> how many entries are still without a size, after
-- reading the sizes of up to n of them from the disk (a local stat each,
-- no network). A file that has gone counts as 0. The index is saved once,
-- when the last one is filled (any other save before then keeps them too).
function M.fillSizes(n)
    loadDownloads()
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    local function size(path)
        if ok and lfs then return tonumber(lfs.attributes(path, "size")) or 0 end
        local f = io.open(path, "rb")
        if not f then return 0 end
        local sz = f:seek("end")
        f:close()
        return sz or 0
    end
    local done, left = 0, 0
    local function fill(e, tbl, key)
        if tonumber(e.bytes) then return end
        if done < n then
            -- No path to read: 0, so the count of unknown ones can reach 0.
            e.bytes = type(e.path) == "string" and size(e.path) or 0
            touch(tbl, key)
            done = done + 1
        else
            left = left + 1
        end
    end
    for id, d in pairs(M.downloads) do fill(d, "download", id) end
    for k, v in pairs(M.volumes) do fill(v, "volume", k) end
    -- Sizes only: nothing a shelf is built from, so not M.gen, and not
    -- dl_gen either (Continue shows no sizes); the Downloads card keys on sz_gen.
    if done > 0 then M.sz_gen = M.sz_gen + 1 end
    if done > 0 and left == 0 then saveDownloads() end
    return left
end

-- ── Finding downloads the index lost ─────────────────────────────────────
-- A net under a lost or reset database and a session without one: once a
-- session, a while after the first MangaDex shelf, the download folder is
-- looked through a few files at a time on a timer, off any paint, for CBZs
-- the index does not know, and each one MangaDex made is put back from what
-- it carries: its ComicInfo.xml names the chapter (Web .../chapter/<id>) or,
-- for a whole volume, the title (.../title/<id>), with Series, Number,
-- Volume, Title, pages, language and groups. Never the network. Only a
-- file Bookshelf named (its name and folder are what Bookshelf would call
-- that chapter or volume of that series) is taken, and only under a title
-- it can be sure of: the one its ComicInfo links to (a volume's Web, a
-- chapter's Notes), or else an indexed download's in the same folder. A
-- series name alone is not enough, and other tools' CBZs are left alone.

M.RECONCILE_DELAY_S = 20
M.RECONCILE_TICK_S = 2
M.RECONCILE_BATCH = 4      -- file system calls (a CBZ opened is one) a tick
-- downloadDir(): where downloads go (Source sets it as it loads).
M.downloadDir = nil

local function xmlText(s)
    return (s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&amp;", "&"))
end

-- parseComicInfo(xml) -> { tag = text } for the tags read back.
function M.parseComicInfo(xml)
    if type(xml) ~= "string" then return nil end
    local t = {}
    for _i, tag in ipairs({ "Title", "Series", "Number", "Volume", "Summary", "Writer", "Translator",
                            "LanguageISO", "PageCount", "Web", "Notes" }) do
        local v = xml:match("<" .. tag .. ">(.-)</" .. tag .. ">")
        if v then t[tag] = xmlText(v) end
    end
    return t
end

-- readComicInfo(path) -> the CBZ's ComicInfo.xml text, or nil. A seam.
function M.readComicInfo(path)
    local ok, Archiver = pcall(require, "ffi/archiver")
    if not (ok and Archiver and Archiver.Reader) then return nil end
    local r = Archiver.Reader:new()
    if not r:open(path) then return nil end
    local text
    for entry in r:iterate() do
        if entry.path == "ComicInfo.xml" then
            text = r:extractToMemory(entry.path)
            break
        end
    end
    r:close()
    return text
end

local function split(v)
    local out = {}
    for raw in tostring(v or ""):gmatch("[^,]+") do
        local part = raw:gsub("^%s+", ""):gsub("%s+$", "")
        if part ~= "" then out[#out + 1] = part end
    end
    return out
end

local _recon_co, _recon_scheduled = nil, false

local function reconcilePass(op)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    local root = M.downloadDir and M.downloadDir()
    if not (ok and lfs and type(root) == "string") then return end
    loadDownloads()
    local site = require("lib/bookshelf_mangadex_api").SITE
    -- Every CBZ in the folder and the title folders in it.
    local cbz = {}
    local function scan(dir, depth)
        op()
        if lfs.attributes(dir, "mode") ~= "directory" then return end
        local subdirs = {}
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." then
                local p = dir .. "/" .. name
                if name:lower():match("%.cbz$") then cbz[#cbz + 1] = p
                elseif depth > 0 then subdirs[#subdirs + 1] = p end
            end
        end
        for _i, d in ipairs(subdirs) do
            if lfs.attributes(d, "mode") == "directory" then scan(d, depth - 1) end
        end
    end
    scan(root, 1)
    local function folderOf(p) return p:match("^(.*)/[^/]+$") end
    local function folderTitle(dir)
        for _id, d in pairs(M.downloads) do
            if type(d.path) == "string" and folderOf(d.path) == dir and d.manga_id then return d.manga_id end
        end
        for _k, v in pairs(M.volumes) do
            if type(v.path) == "string" and folderOf(v.path) == dir and v.manga_id then return v.manga_id end
        end
    end
    local A = require("lib/bookshelf_mangadex_api")
    -- named(path, info, kind, id) -> true when Bookshelf would have given
    -- this file its name and folder.
    local function named(path, info, kind, id)
        local dir, name = path:match("^(.*)/([^/]+)$")
        local folder = dir and dir:match("([^/]+)$")
        if not (name and info.Series) then return false end
        if folder ~= A.safeName(info.Series, 60) then return false end
        if kind == "title" then
            return info.Volume ~= nil and name == A.volumeFileName(info.Series, info.Volume)
        end
        return name == A.chapterFileName(info.Series, { volume = info.Volume, chapter = info.Number,
                                                        title = info.Title, id = id })
    end
    -- Files looked into before and not taken, by path: "mtime:size" then.
    -- Each is opened again only once it changes (cache database; without
    -- it, once a session).
    local seen, rejected = {}, {}
    if cacheDb() then
        seen = DB.with("cache", M.cacheDir(), function()
            local t = {}
            for _i, r in ipairs(DB.rows("cache", "SELECT path, stamp FROM cbz_seen")) do t[r[1]] = r[2] end
            return t
        end, {})
    end
    -- ourName(path) -> the name could be one Bookshelf gave: it starts with
    -- its folder's name (the series) and ends as a chapter or volume does.
    local function ourName(path)
        local folder, name = path:match("([^/]+)/([^/]+)$")
        if not (folder and name and name:sub(1, #folder + 1) == folder .. " ") then return false end
        return name:match(" Vol%.[^ ]+%.[cC][bB][zZ]$") or name:match(" Ch%.[^ ]+%.[cC][bB][zZ]$")
            or name:match(" [%w%-][%w%-][%w%-][%w%-][%w%-][%w%-][%w%-][%w%-]%.[cC][bB][zZ]$")
    end
    local added = 0
    for _i, path in ipairs(cbz) do
        if not (_by_path[path] or _vol_by_path[path]) and ourName(path) then
            op()
            local a0 = lfs.attributes(path) or {}
            local stamp = tostring(a0.modification) .. ":" .. tostring(a0.size)
            local opened = seen[path] ~= stamp
            local info = opened and M.parseComicInfo(M.readComicInfo(path)) or nil
            local before = added
            local web = info and info.Web
            -- Taken since (a download that just finished): left as it is.
            local kind, id
            if web and web:sub(1, #site) == site then kind, id = web:match("/(%a+)/([%w%-]+)$") end
            if kind and named(path, info, kind, id) and not (_by_path[path] or _vol_by_path[path]) then
                local a = lfs.attributes(path) or {}
                local function record(manga_id)
                    if not M.dl_manga[manga_id] then
                        M.dl_manga[manga_id] = (type(M.manga[manga_id]) == "table" and M.manga[manga_id])
                            or { id = manga_id, title = info.Series or "", authors = split(info.Writer),
                                 description = info.Summary }
                        touch("manga", manga_id)
                    end
                end
                if kind == "title" and info.Volume then
                    local key = volKey(id, info.Volume)
                    if not M.volumes[key] then
                        local v = { path = path, manga_id = id, volume = info.Volume, title = info.Title,
                                    pages = tonumber(info.PageCount), lang = info.LanguageISO,
                                    at = a.modification or os.time(), chapters = {}, bytes = a.size }
                        M.volumes[key] = v
                        indexVolume(key, v)
                        touch("volume", key)
                        record(id)
                        added = added + 1
                    end
                elseif kind == "chapter" and not M.downloads[id] then
                    local manga_id = (info.Notes or ""):match("/title/([%w%-]+)") or folderTitle(folderOf(path))
                    if manga_id then
                        M.downloads[id] = {
                            path = path, manga_id = manga_id, volume = info.Volume, chapter = info.Number,
                            title = info.Title, pages = tonumber(info.PageCount), groups = split(info.Translator),
                            lang = info.LanguageISO, at = a.modification or os.time(), bytes = a.size,
                        }
                        _by_path[path] = id
                        touch("download", id)
                        record(manga_id)
                        added = added + 1
                    end
                end
            end
            if opened and added == before then rejected[path] = stamp end
        end
    end
    if added > 0 then
        dlBump()
        saveDownloads()
        -- What was found again has an older version's metadata, or none of
        -- the manga's name, span and cover: brought up to date now, not on
        -- the next launch.
        M.amendPending()
    end
    -- What was looked into and left, remembered; files gone forgotten.
    if cacheDb() then
        local present = {}
        for _i, p in ipairs(cbz) do present[p] = true end
        DB.tx("cache", M.cacheDir(), function()
            for p, stamp in pairs(rejected) do
                DB.run("cache", "INSERT OR REPLACE INTO cbz_seen (path, stamp) VALUES (?,?)", p, stamp)
            end
            for p in pairs(seen) do
                if not present[p] then DB.run("cache", "DELETE FROM cbz_seen WHERE path=?", p) end
            end
        end)
    end
end

function M._reconcileStart()
    _recon_co = coroutine.create(function()
        reconcilePass(function() coroutine.yield() end)
    end)
end
function M._reconcileStep(budget)
    if not _recon_co then return false end
    for _i = 1, budget or M.RECONCILE_BATCH do
        local ok, err = coroutine.resume(_recon_co)
        if not ok then
            pcall(function() require("logger").warn("[bookshelf] mangadex reconcile:", tostring(err)) end)
            _recon_co = nil
            return false
        end
        if coroutine.status(_recon_co) == "dead" then
            _recon_co = nil
            return false
        end
    end
    return true
end

-- reconcileNow() -- the whole pass at once (tests, scripts).
function M.reconcileNow()
    M._reconcileStart()
    while M._reconcileStep(1000) do end
end

-- reconcileRun(done) -- the pass now, a few files a tick, for a reader's
-- refresh of the Downloaded shelf; done() at the end. Never the network.
function M.reconcileRun(done)
    local UI = package.loaded["ui/uimanager"]
    M._reconcileStart()
    if not (UI and UI.nextTick) then
        while M._reconcileStep(1000) do end
        if done then done() end
        return
    end
    local function tick()
        if M._reconcileStep(M.RECONCILE_BATCH) then UI:nextTick(tick) return end
        if done then done() end
    end
    UI:nextTick(tick)
end

-- scheduleReconcile() -- once a session, a while after the first shelf.
function M.scheduleReconcile()
    if _recon_scheduled then return end
    _recon_scheduled = true
    local UI = package.loaded["ui/uimanager"]
    if not (UI and UI.scheduleIn) then return end
    local function tick()
        if M._reconcileStep(M.RECONCILE_BATCH) then UI:scheduleIn(M.RECONCILE_TICK_S, tick) end
    end
    UI:scheduleIn(M.RECONCILE_DELAY_S, function()
        M._reconcileStart()
        tick()
    end)
end

-- ── Keeping the cache bounded ────────────────────────────────────────────
-- Nothing else bounds the list files, the chapter lists or the covers (67 MB
-- of covers on the maintainer's PW5). Once a session, a while after the
-- first MangaDex shelf, a pass runs a few files at a time on a timer, off
-- any paint: list files and chapter lists not used for a month go, and past
-- a count the least recently used; covers go least recently used first while
-- they add up to more than the cap. A file's time is when it was last
-- written or read (used(), above; covers count from when they came down).
-- Never touched: anything held this session (a list, a title's chapters, a
-- cover asked for) and the chapter list and covers of a title with a
-- download, which the Downloaded shelf shows offline.

M.LEVELS_MAX_FILES = 200
M.CHAPTERS_MAX_FILES = 200
M.FILES_MAX_AGE_S = 30 * 86400
M.COVERS_MAX_BYTES = 40 * 1024 * 1024
M.PRUNE_DELAY_S = 30      -- after the first shelf
M.PRUNE_TICK_S = 2
M.PRUNE_BATCH = 8         -- file system calls a tick
-- At most this often: a pass looks at every cover (about 500 stats over a
-- couple of minutes of ticks on the maintainer's PW5, every session), and
-- the cache does not outgrow its caps in a day.
M.PRUNE_EVERY_S = 24 * 3600

local _prune_co, _prune_scheduled = nil, false

-- The pass, as a coroutine: op() counts a file system call and yields when
-- the tick's budget is spent.
local function prunePass(op)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok and lfs) then return end
    -- Probes were one Lua file in test builds before the database: cache.
    os.remove(M.cacheDir() .. "/probes.lua")
    local now = os.time()
    local function list(dir)
        op()
        local names = {}
        if lfs.attributes(dir, "mode") ~= "directory" then return names end
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." then names[#names + 1] = name end
        end
        return names
    end
    local function remove(path)
        op()
        os.remove(path)
    end
    -- files(dir, keep) -> { {path, name, t, size} }, keep(name) excluded.
    local function files(dir, keep)
        local out = {}
        for _i, name in ipairs(list(dir)) do
            if not keep(name) then
                op()
                local a = lfs.attributes(dir .. "/" .. name)
                if a and a.mode == "file" then
                    out[#out + 1] = { path = dir .. "/" .. name, name = name, size = a.size or 0,
                                      t = math.max(a.modification or 0, a.access or 0) }
                end
            end
        end
        table.sort(out, function(x, y) return x.t > y.t end)
        return out
    end
    local function byCountAndAge(dir, cap, keep, gone)
        for i, f in ipairs(files(dir, keep)) do
            if i > cap or now - f.t > M.FILES_MAX_AGE_S then
                -- Asked about again before its turn (held since): kept.
                if not keep(f.name) then
                    remove(f.path)
                    if gone then gone(f.name) end
                end
            end
        end
    end

    -- List files: those held this session are by hash of their key.
    local held_levels = function(name)
        for key, l in pairs(M.levels) do
            if l and name == hash(key) .. ".lua" then return true end
        end
        return name:sub(-4) ~= ".lua"
    end
    byCountAndAge(M.cacheDir() .. "/levels", M.LEVELS_MAX_FILES, held_levels)

    -- Chapter lists, and with each its read marks.
    local function titleOf(name) return name:match("^(.+)%.lua$") end
    local held_chapters = function(name)
        local id = titleOf(name)
        if not id then return true end
        return M.chapters[id] ~= nil and M.chapters[id] ~= false or M.hasDownloads(id)
    end
    local gone_ids = {}
    byCountAndAge(M.cacheDir() .. "/chapters", M.CHAPTERS_MAX_FILES, held_chapters,
        function(name) gone_ids[#gone_ids + 1] = titleOf(name) end)
    -- Not for a title opened since its file went (the pass runs over many
    -- ticks): its list was written again, with fresh marks.
    if #gone_ids > 0 then op() end   -- the last tick's turn ends here
    local drop = {}
    for _i, id in ipairs(gone_ids) do
        if not held_chapters(id .. ".lua") then drop[#drop + 1] = id end
    end
    if #drop > 0 and cacheDb() then
        DB.tx("cache", M.cacheDir(), function()
            for _i, id in ipairs(drop) do DB.run("cache", "DELETE FROM chapter_read WHERE manga_id=?", id) end
        end)
    end

    -- Covers: one folder per title. Those a download needs, and any asked
    -- for this session, are kept and do not count against the cap.
    local root = M.cacheDir() .. "/covers"
    local in_use = {}
    for _k, path in pairs(_cover_known) do if path then in_use[path] = true end end
    local all, total = {}, 0
    local dirs = {}
    for _i, id in ipairs(list(root)) do
        if not M.hasDownloads(id) then
            local dir = root .. "/" .. id
            dirs[#dirs + 1] = dir
            for _j, f in ipairs(files(dir, function(name) return in_use[dir .. "/" .. name] end)) do
                all[#all + 1] = f
                total = total + f.size
            end
        end
    end
    if total > M.COVERS_MAX_BYTES then
        table.sort(all, function(x, y) return x.t < y.t end)
        for _i, f in ipairs(all) do
            if total <= M.COVERS_MAX_BYTES then break end
            if not in_use[f.path] then
                remove(f.path)
                total = total - f.size
            end
        end
        for _i, dir in ipairs(dirs) do
            op()
            lfs.rmdir(dir)   -- only goes when empty
        end
    end
end

-- _pruneStart() / _pruneStep(budget) -> true while there is more to do.
function M._pruneStart()
    _prune_co = coroutine.create(function()
        prunePass(function() coroutine.yield() end)
    end)
end
function M._pruneStep(budget)
    if not _prune_co then return false end
    for _i = 1, budget or M.PRUNE_BATCH do
        local ok, err = coroutine.resume(_prune_co)
        if not ok then
            pcall(function() require("logger").warn("[bookshelf] mangadex prune:", tostring(err)) end)
            _prune_co = nil
            return false
        end
        if coroutine.status(_prune_co) == "dead" then
            _prune_co = nil
            return false
        end
    end
    return true
end

-- pruneNow() -- the whole pass at once (tests, scripts).
function M.pruneNow()
    M._pruneStart()
    while M._pruneStep(1000) do end
end

-- prunedAt() / markPruned(): when the last whole pass finished, kept in
-- the cache database (without it, every session prunes).
local function prunedAt()
    if not cacheDb() then return 0 end
    return DB.with("cache", M.cacheDir(), function()
        local r = DB.rows("cache", "SELECT v FROM meta WHERE k='pruned_at'")[1]
        return r and tonumber(r[1]) or 0
    end, 0)
end
local function markPruned()
    if not cacheDb() then return end
    DB.tx("cache", M.cacheDir(), function()
        DB.run("cache", "INSERT OR REPLACE INTO meta (k, v) VALUES ('pruned_at', ?)", tostring(os.time()))
    end)
end

-- schedulePrune() -- a while after the first shelf of a session, unless a
-- pass finished less than PRUNE_EVERY_S ago.
function M.schedulePrune()
    if _prune_scheduled then return end
    _prune_scheduled = true
    local UI = package.loaded["ui/uimanager"]
    if not (UI and UI.scheduleIn) then return end
    local function tick()
        if M._pruneStep(M.PRUNE_BATCH) then
            UI:scheduleIn(M.PRUNE_TICK_S, tick)
        else
            markPruned()
        end
    end
    UI:scheduleIn(M.PRUNE_DELAY_S, function()
        local at = prunedAt()
        if at > 0 and os.time() - at < M.PRUNE_EVERY_S then return end
        M._pruneStart()
        tick()
    end)
end

-- ── Housekeeping ──────────────────────────────────────────────────────────

-- clearCache() -- forget every list, title and cover (not downloads).
function M.clearCache()
    M.levels, M.manga, M.chapters, M.probe = {}, {}, {}, {}
    _cover_known = {}
    _probe_dirty, _probe_writes, _made, _cache_db = {}, 0, {}, nil
    _marks_dirty = {}
    -- The cache database is in the folder about to go: closed first, and
    -- opened again (empty) on the next ask.
    DB.close("cache")
    chBump()
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok and lfs) then return end
    local function rm(dir)
        if lfs.attributes(dir, "mode") ~= "directory" then return end
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." then
                local p = dir .. "/" .. name
                if lfs.attributes(p, "mode") == "directory" then rm(p) else os.remove(p) end
            end
        end
        lfs.rmdir(dir)
    end
    rm(M.cacheDir())
end

-- close() -- KOReader is quitting or going to sleep: what waits is
-- written, and the databases are checkpointed and closed (opened again on
-- the next ask).
function M.close()
    pcall(M.flush)
    DB.closeAll()
end

-- detachStorage() -- the plugin's files were just deleted (main.lua
-- deletePluginSettings): close the databases, and write nothing more this
-- session, so a job finishing later cannot make them again with part of
-- what was there.
function M.detachStorage()
    M._detached = true
    DB.closeAll()
end

-- Tests.
M._closeDb = DB.closeAll
function M._reset()
    M._detached = nil
    M.levels, M.manga, M.chapters, M.probe = {}, {}, {}, {}
    M.downloads, M.dl_manga, M.done_local, M.sync, M.volumes = nil, nil, nil, nil, nil
    _user_db, _dl_db, _dl_dirty = nil, false, {}
    _vol_by_path, _vol_by_ch = {}, {}
    _cover_known, _by_path, _made = {}, {}, {}
    _probe_dirty, _probe_writes, _cache_db = {}, 0, nil
    _marks_dirty = {}
    _prune_co, _prune_scheduled = nil, false
    _recon_co, _recon_scheduled = nil, false
    -- A new session: the files are opened again on the next ask (a test
    -- that wipes its temp dir gets new ones, not the unlinked old ones).
    DB.closeAll()
    dlBump(); chBump()
end

return M
