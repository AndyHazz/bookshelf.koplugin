-- lib/bookshelf_book_facts_db.lua
-- SQLite storage for the small facts the shelf works out per book: the page
-- count the scan found, the colour sampled off the cover, and the read status
-- last seen in the sidecar.
--
-- WHY A DATABASE, having been a key in the settings file. All of this lived in
-- `spine_looks`, one Lua table rewritten in full on every flush -- and a flush
-- happens as you browse, because each newly sampled cover dirties it. Measured
-- on the maintainer's PW5: 250 books cost 106KB, about 425 bytes a book. So:
--
--     1,200 books   ~0.5 MB
--     5,000 books   ~2 MB
--    30,000 books   ~12 MB     rewritten, in full, every few page turns
--
-- The sibling store already learned this. bookshelf_opds_db's header records
-- 306ms to parse a 4.7MB window file at launch and 399ms PER SAVE, against
-- 0.8ms to append a page once it was SQLite. The shape here is the same and
-- the conclusion is the same.
--
-- AND IT IS WHY THE CAP EXISTED. The old store discarded the WHOLE table past
-- 1200 entries -- not because anyone wanted a library truncated, but because
-- the file had to be rewritten in full and something had to bound it. Once
-- page counts moved in beside the colours, that cap quietly threw away an
-- hour of scanning on any library over ~1200 books, which is not an unusual
-- library (issue 388's reporter has 1228; libraries of 30,000 exist).
-- Maintainer's ruling: no cap on anything. Rows here are written one at a
-- time, so there is nothing to bound.
--
-- READ SHAPE. The shelf wants the 30-50 books on the page it is building, so
-- prefetch() takes them in one statement and fills a session memo; every
-- per-book read after that is a table lookup. Loading the whole library into
-- memory at startup would just move the problem to RAM.
--
-- OUR OWN FILE, not CoverBrowser's bookinfo_cache: that database belongs to
-- another plugin, and these facts are ours.

local logger = require("logger")

local M = {}

M.DB_NAME = "book_facts.sqlite3"   -- in settings/bookshelf/ (lib/bookshelf_paths)

local SCHEMA = [[
CREATE TABLE IF NOT EXISTS book_facts (
    fp            TEXT PRIMARY KEY,
    pages         INTEGER,
    pages_src     TEXT,
    r             INTEGER,
    g             INTEGER,
    b             INTEGER,
    aspect        REAL,
    status        TEXT,
    status_known  INTEGER,
    sidecar_mtime INTEGER,
    highlights    INTEGER,
    highlights_mtime INTEGER
);
CREATE TABLE IF NOT EXISTS finished_books (
    key         TEXT PRIMARY KEY,
    fp          TEXT,
    finished_on TEXT
);
CREATE TABLE IF NOT EXISTS book_kv (
    kind TEXT NOT NULL,
    fp   TEXT NOT NULL,
    v    TEXT NOT NULL,
    PRIMARY KEY (kind, fp)
);
CREATE TABLE IF NOT EXISTS shelf_looks (
    chip TEXT NOT NULL,
    key  TEXT NOT NULL,
    pose TEXT,
    size INTEGER,
    PRIMARY KEY (chip, key)
);
]]
-- book_kv: the settings keys holding one value per book (opds_downloads,
-- cover_choices and the rest), read and written by lib/bookshelf_book_kv.
-- shelf_looks: what Arrange sets book by book on a shelf (how it stands, its
-- Size), read and written by lib/bookshelf_shelf_looks.
-- Columns added after the first release of the table, for a database made
-- before them: ALTER TABLE fails harmlessly where a column is there already.
local ADDED_COLUMNS = {
    -- How many highlights the book's sidecar holds, and that sidecar's mtime
    -- when they were counted (the quote of the day, lib/bookshelf_quotes).
    "highlights INTEGER",
    "highlights_mtime INTEGER",
    -- What Repo.readProgress read from the book's sidecar (one packed
    -- string), and that sidecar's mtime: answered from here while the
    -- sidecar is unchanged, instead of parsing it on the first visit of
    -- every session.
    "rprog TEXT",
    "rprog_mtime INTEGER",
    -- The publication date read out of the book file (lib/bookshelf_pubdate)
    -- or carried over from an OPDS catalog at download, for %published, and
    -- the file's mtime when it was read. "" means looked, found none.
    "pubdate TEXT",
    "pubdate_mtime INTEGER",
    -- Read right to left (manga): 1 or 0, read out of the book file with its
    -- date (lib/bookshelf_file_facts: ComicInfo's Manga, the EPUB spine's
    -- page-progression-direction). NULL: not read yet.
    "rtl INTEGER",
    -- A comic archive's ComicInfo.xml fields (issue 482), packed by
    -- lib/bookshelf_file_facts encodeComic, read with the date and the
    -- direction. "" means read, none found; NULL not read yet.
    "comic TEXT",
}

local _db
local _open_failed
-- The session's working set: prefetch fills it, reads hit it, writes land
-- here first and go to disk on flush. It is also the whole store when the
-- database cannot be opened at all.
local _memo  = {}
-- Every stored publication date, read in one query the first time one is
-- asked for (publishedMap), and kept current by put and drop.
local _pd_map = nil
-- Every stored ComicInfo field string, read the same way (comicMap).
local _ci_map = nil
local _dirty = {}
-- The books seen finished (lib/bookshelf_finished_ledger): key -> { key, fp,
-- on }, read whole the first time it is asked for (a row per finished book,
-- so small), with fp -> key beside it. Pending writes: key -> true | "delete".
local _fin, _fin_fp = nil, nil
local _fin_dirty = {}
-- After a failed read: when to try again (a success clears it). Not on every
-- ask: a sidecar parse asks two to four times.
local _fin_retry_at = nil
local FIN_RETRY_S = 60

-- open() -> db | nil, reason
function M.open()
    if _db then return _db end
    if _open_failed then return nil, _open_failed end
    local ok_ds, DataStorage = pcall(require, "datastorage")
    if not ok_ds then _open_failed = "no-datastorage"; return nil, _open_failed end
    local ok_sq, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not (ok_sq and SQ3) then _open_failed = "no-sqlite"; return nil, _open_failed end
    local path = require("lib/bookshelf_paths").settingsFile(M.DB_NAME)
    local ok_open, db = pcall(SQ3.open, path)
    if not (ok_open and db) then _open_failed = "open-failed"; return nil, _open_failed end
    local ok_p = pcall(function()
        db:exec("PRAGMA journal_mode=WAL;")
        db:exec("PRAGMA synchronous=NORMAL;")
        db:exec("PRAGMA busy_timeout=5000;")
        db:exec("PRAGMA journal_size_limit=2097152;")
        db:exec(SCHEMA)
    end)
    if ok_p then
        for _i, col in ipairs(ADDED_COLUMNS) do
            pcall(function() db:exec("ALTER TABLE book_facts ADD COLUMN " .. col .. ";") end)
        end
    end
    if not ok_p then
        pcall(function() db:close() end)
        _open_failed = "schema-failed"
        return nil, _open_failed
    end
    _db = db
    return _db
end

-- Statements prepared once per connection (sql -> statement), reset as
-- they are handed out. A statement left on a row holds the connection's read
-- transaction: no checkpoint can finish while it lives and the -wal grows
-- without end (a page-count scan of 30,000 books left 126 MB and took 22 s
-- against 1 s; audit 2026-12-20). So one() resets after its row, and run()
-- steps a write to its end.
local _stmts = {}

-- stmt(db, sql) -> the cached statement, reset.
function M.stmt(db, sql)
    local st = _stmts[sql]
    if not st then
        st = db:prepare(sql)
        _stmts[sql] = st
    end
    return st:reset()
end

-- one(db, sql, ...) -> the first row (a plain table) or nil; the statement
-- is reset after it, so nothing stays open.
function M.one(db, sql, ...)
    local st = M.stmt(db, sql)
    if select("#", ...) > 0 then st:bind(...) end
    local ok, row = pcall(st.step, st)
    local out
    if ok and row then
        out = {}
        for k, v in pairs(row) do out[k] = v end
    end
    st:reset()
    if not ok then error(row, 0) end
    return out
end

-- run(db, sql, ...): a write, stepped to its end.
function M.run(db, sql, ...)
    local st = M.stmt(db, sql)
    if select("#", ...) > 0 then st:bind(...) end
    local ok, err = pcall(st.step, st)
    st:reset()
    if not ok then error(err, 0) end
end

-- checkpoint(): the -wal folded back into the file and cut to nothing, so
-- the next start does not read it all back (on suspend and exit).
function M.checkpoint()
    if not _db then return end
    M.flush()
    pcall(function() _db:exec("PRAGMA wal_checkpoint(TRUNCATE);") end)
end

function M.close()
    if _db then
        pcall(M.flush)
        for _sql, st in pairs(_stmts) do pcall(function() st:close() end) end
        _stmts = {}
        pcall(function() _db:exec("PRAGMA wal_checkpoint(TRUNCATE);") end)
        pcall(function() _db:close() end)
    end
    _stmts = {}
    _db = nil
    _open_failed = nil
end

-- Drop the session memo. Tests use it to force a read off disk; nothing in
-- the app needs it, since the memo and the database never disagree.
function M.forgetMemo()
    _memo, _dirty = {}, {}
    _pd_map = nil
    _fin, _fin_fp, _fin_dirty = nil, nil, {}
    _fin_retry_at = nil
    _ci_map = nil
end

-- A store that will not open must degrade to "we know nothing", never to an
-- error reaching the shelf: this plugin has already been bitten by a poisoned
-- SQLite handle taking an unrelated feature down for a whole session.
local function with(fn, default)
    local db = M.open()
    if not db then return default end
    local ok, res = pcall(fn, db)
    if not ok then
        logger.warn("[bookshelf] book facts db:", tostring(res))
        return default
    end
    return res
end

local function _rowToFacts(row)
    if not row then return nil end
    local e = {}
    e.p    = tonumber(row[2])
    e.psrc = row[3] ~= nil and tostring(row[3]) or nil
    e.r    = tonumber(row[4])
    e.g    = tonumber(row[5])
    e.b    = tonumber(row[6])
    e.a    = tonumber(row[7])
    e.s    = row[8] ~= nil and tostring(row[8]) or nil
    local sk = tonumber(row[9])
    e.sk   = sk == 1 or nil
    e.m    = tonumber(row[10])
    e.hl   = tonumber(row[11])
    e.hm   = tonumber(row[12])
    e.rp   = row[13] ~= nil and tostring(row[13]) or nil
    e.rpm  = tonumber(row[14])
    e.pd   = row[15] ~= nil and tostring(row[15]) or nil
    e.pdm  = tonumber(row[16])
    -- 1 or 0, kept as a number: put() takes false to mean "clear".
    e.rtl  = tonumber(row[17])
    e.ci   = row[18] ~= nil and tostring(row[18]) or nil
    return e
end

local SELECT_COLS =
    "fp, pages, pages_src, r, g, b, aspect, status, status_known, sidecar_mtime, "
    .. "highlights, highlights_mtime, rprog, rprog_mtime, pubdate, pubdate_mtime, rtl, comic"

-- get(fp) -> facts | nil
-- Keys match the entries the settings store used, so the call sites that read
-- them did not have to change: p/psrc, r/g/b/a, s/sk/m.
function M.get(fp)
    if type(fp) ~= "string" or fp == "" then return nil end
    local hit = _memo[fp]
    if hit ~= nil then
        if hit == false then return nil end   -- known absent
        return hit
    end
    local e = with(function(db)
        return _rowToFacts(M.one(db, "SELECT " .. SELECT_COLS .. " FROM book_facts WHERE fp=?", fp))
    end, nil)
    _memo[fp] = e or false
    return e
end

-- publishedMap() -> { [fp] = { pd = "YYYY-MM-DD" | "", pdm = mtime, rtl = 1|0 } }
-- for every book whose file has been read for a date ("" = read, none found)
-- or its reading direction (rtl: 1 right to left, 0 not, nil not read), or nil
-- when the store cannot be read. One statement, once a session: the
-- Publication year sort asks for every book on the shelf, and a query per
-- book was 5.9 s for 1,615 books on a PW5 in each new session.
function M.publishedMap()
    if _pd_map then return _pd_map end
    local map = with(function(db)
        local out = {}
        local st = db:prepare("SELECT fp, pubdate, pubdate_mtime, rtl FROM book_facts"
            .. " WHERE pubdate IS NOT NULL OR rtl IS NOT NULL")
        st:reset()
        local row = st:step()
        while row do
            out[tostring(row[1])] = { pd = row[2] ~= nil and tostring(row[2]) or nil,
                                      pdm = tonumber(row[3]),
                                      rtl = tonumber(row[4]) }
            row = st:step()
        end
        return out
    end, nil)
    if not map then return nil end
    -- Writes this session made that are not flushed yet.
    for fp, e in pairs(_memo) do
        if e and (e.pd ~= nil or e.rtl ~= nil) then map[fp] = { pd = e.pd, pdm = e.pdm, rtl = e.rtl } end
    end
    _pd_map = map
    return map
end

-- comicMap() -> { [fp] = packed ComicInfo fields | "" } for every comic whose
-- file has been read (lib/bookshelf_file_facts encodeComic; "" = none found),
-- or nil when the store cannot be read. One statement a session: the shelf's
-- records ask for it for every comic they build.
function M.comicMap()
    if _ci_map then return _ci_map end
    local map = with(function(db)
        local out = {}
        local st = db:prepare("SELECT fp, comic FROM book_facts WHERE comic IS NOT NULL")
        st:reset()
        local row = st:step()
        while row do
            out[tostring(row[1])] = tostring(row[2])
            row = st:step()
        end
        return out
    end, nil)
    if not map then return nil end
    for fp, e in pairs(_memo) do
        if e and e.ci ~= nil then map[fp] = e.ci end
    end
    _ci_map = map
    return map
end

-- prefetch(fps) -> number of rows found
-- One statement for a whole page of books. Anything not in the answer is
-- remembered as absent, so a miss costs no second query either.
function M.prefetch(fps)
    if type(fps) ~= "table" or #fps == 0 then return 0 end
    local want = {}
    for i = 1, #fps do
        local fp = fps[i]
        if type(fp) == "string" and fp ~= "" and _memo[fp] == nil then
            want[#want + 1] = fp
        end
    end
    if #want == 0 then return 0 end
    local found = with(function(db)
        local n = 0
        -- Chunked: SQLite's parameter limit is finite and a shelf can ask for
        -- a lot at once when a scan or a select-all is driving.
        local CHUNK = 200
        for from = 1, #want, CHUNK do
            local to = math.min(from + CHUNK - 1, #want)
            local marks = {}
            for _i = from, to do marks[#marks + 1] = "?" end
            local st = db:prepare("SELECT " .. SELECT_COLS
                .. " FROM book_facts WHERE fp IN (" .. table.concat(marks, ",") .. ")")
            st:reset()
            local args = {}
            for i = from, to do args[#args + 1] = want[i] end
            -- NOT `unpack and unpack(args)`: `a and f()` truncates a
            -- multi-return to one value, so only the first filepath would be
            -- bound and the page would come back with one row.
            local unpack_fn = unpack or table.unpack
            st:bind(unpack_fn(args))
            local row = st:step()
            while row do
                local fp = tostring(row[1])
                _memo[fp] = _rowToFacts(row)
                n = n + 1
                row = st:step()
            end
        end
        return n
    end, 0)
    -- Whatever the query did not answer for, we now know is not there.
    for i = 1, #want do
        if _memo[want[i]] == nil then _memo[want[i]] = false end
    end
    return found
end

-- put(fp, facts) -- merge fields onto the book's row. Only the keys present
-- are touched, so writing a look never disturbs a page count and vice versa.
function M.put(fp, facts)
    if type(fp) ~= "string" or fp == "" or type(facts) ~= "table" then return end
    -- The row as stored, before merging: flush writes every column, so a
    -- put onto a row this session never read would blank its other facts
    -- (a page count lost to a publication date). One read, cold rows only.
    if _memo[fp] == nil then M.get(fp) end
    local e = _memo[fp]
    if e == nil or e == false then e = {} end
    -- false means CLEAR this field, absent means leave it alone. The
    -- distinction matters: writing a look must not disturb a page count, and
    -- a sidecar that changed under us clears the cached status without
    -- touching the count, which is not the sidecar's to invalidate.
    for _, k in ipairs({ "p", "psrc", "r", "g", "b", "a", "s", "sk", "m", "hl", "hm", "rp", "rpm", "pd", "pdm", "rtl", "ci" }) do
        local v = facts[k]
        if v ~= nil then
            if v == false then e[k] = nil else e[k] = v end
        end
    end
    _memo[fp] = e
    _dirty[fp] = true
    if _pd_map and (facts.pd ~= nil or facts.rtl ~= nil) then
        _pd_map[fp] = (e.pd ~= nil or e.rtl ~= nil) and { pd = e.pd, pdm = e.pdm, rtl = e.rtl } or nil
    end
    if _ci_map and facts.ci ~= nil then _ci_map[fp] = e.ci end
end

-- highlightBooks() -> { [fp] = count } for every book known to have
-- highlights: the store's rows, with this session's unflushed counts over
-- them. One query; the quote of the day picks among these.
function M.highlightBooks()
    local out = with(function(db)
        local t = {}
        local st = db:prepare("SELECT fp, highlights FROM book_facts WHERE highlights > 0")
        st:reset()
        local row = st:step()
        while row do
            t[tostring(row[1])] = tonumber(row[2])
            row = st:step()
        end
        return t
    end, {}) or {}
    for fp in pairs(_dirty) do
        local e = _memo[fp]
        if type(e) == "table" and e.hl ~= nil then
            out[fp] = (e.hl > 0) and e.hl or nil
        elseif e == false then
            out[fp] = nil
        end
    end
    return out
end

-- ─── Books seen finished (lib/bookshelf_finished_ledger) ───────────────────
-- Kept apart from book_facts on purpose: M.drop and the clear* resets are
-- about the book's file and look, and a finished book must outlive its file.

-- Read whole once a session. A failed read (a locked or broken database)
-- leaves what this session knows in memory and tries again a minute later,
-- rather than answering "nothing finished" for the rest of the session.
M._now = os.time   -- tests swap it
local function loadFinished()
    if _fin and not (_fin_retry_at and M._now() >= _fin_retry_at) then return end
    local rows = with(function(db)
        local t = {}
        local st = db:prepare("SELECT key, fp, finished_on FROM finished_books")
        st:reset()
        local row = st:step()
        while row do
            local r = { key = tostring(row[1]),
                        fp = row[2] ~= nil and tostring(row[2]) or nil,
                        on = row[3] ~= nil and tostring(row[3]) or nil }
            t[r.key] = r
            row = st:step()
        end
        return t
    end, nil)
    if not rows then
        if not _fin then _fin, _fin_fp = {}, {} end
        _fin_retry_at = M._now() + FIN_RETRY_S
        return
    end
    -- This session's changes not written yet win over what came off disk.
    if _fin then
        for key, what in pairs(_fin_dirty) do
            if what == "delete" then rows[key] = nil else rows[key] = _fin[key] end
        end
    end
    _fin, _fin_fp, _fin_retry_at = rows, {}, nil
    for key, r in pairs(rows) do
        if r.fp then _fin_fp[r.fp] = key end
    end
end

-- finishedRows() -> { { key, fp, on }, ... } every book recorded finished.
function M.finishedRows()
    loadFinished()
    local out = {}
    for _k, r in pairs(_fin) do out[#out + 1] = { key = r.key, fp = r.fp, on = r.on } end
    return out
end

-- finishedRow(key) -> { key, fp, on } | nil
function M.finishedRow(key)
    loadFinished()
    local r = key and _fin[key]
    if not r then return nil end
    return { key = r.key, fp = r.fp, on = r.on }
end

-- finishedKeyFor(fp) -> the key the book at this path is recorded under, or nil.
function M.finishedKeyFor(fp)
    loadFinished()
    return fp and _fin_fp[fp] or nil
end

-- putFinished(key, fp, on) -> true when it changed anything. Goes to disk on
-- the next flush.
function M.putFinished(key, fp, on)
    if type(key) ~= "string" or key == "" then return false end
    loadFinished()
    local r = _fin[key]
    if r and r.fp == fp and r.on == on then return false end
    if r and r.fp and _fin_fp[r.fp] == key then _fin_fp[r.fp] = nil end
    _fin[key] = { key = key, fp = fp, on = on }
    if fp then _fin_fp[fp] = key end
    _fin_dirty[key] = true
    return true
end

function M.dropFinished(key)
    loadFinished()
    local r = key and _fin[key]
    if not r then return end
    if r.fp and _fin_fp[r.fp] == key then _fin_fp[r.fp] = nil end
    _fin[key] = nil
    _fin_dirty[key] = "delete"
end

function M.drop(fp)
    if type(fp) ~= "string" or fp == "" then return end
    _memo[fp] = false
    _dirty[fp] = "delete"
    if _pd_map then _pd_map[fp] = nil end
    if _ci_map then _ci_map[fp] = nil end
end

-- flush() -> number of rows written
-- One transaction for the batch: the scan persists hundreds in a pass and a
-- commit per book would be hundreds of fsyncs on a device's flash.
function M.flush()
    if next(_dirty) == nil and next(_fin_dirty) == nil then return 0 end
    local written = with(function(db)
        local n = 0
        db:exec("BEGIN;")
        local ok = pcall(function()
            local ins = db:prepare(
                "INSERT INTO book_facts (" .. SELECT_COLS .. ") "
                .. "VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) "
                .. "ON CONFLICT(fp) DO UPDATE SET "
                .. "pages=excluded.pages, pages_src=excluded.pages_src, "
                .. "r=excluded.r, g=excluded.g, b=excluded.b, "
                .. "aspect=excluded.aspect, status=excluded.status, "
                .. "status_known=excluded.status_known, "
                .. "sidecar_mtime=excluded.sidecar_mtime, "
                .. "highlights=excluded.highlights, highlights_mtime=excluded.highlights_mtime, "
                .. "rprog=excluded.rprog, rprog_mtime=excluded.rprog_mtime, "
                .. "pubdate=excluded.pubdate, pubdate_mtime=excluded.pubdate_mtime, "
                .. "rtl=excluded.rtl, comic=excluded.comic")
            local del = db:prepare("DELETE FROM book_facts WHERE fp=?")
            local fin_put = db:prepare(
                "INSERT INTO finished_books (key, fp, finished_on) VALUES (?,?,?) "
                .. "ON CONFLICT(key) DO UPDATE SET fp=excluded.fp, finished_on=excluded.finished_on")
            local fin_del = db:prepare("DELETE FROM finished_books WHERE key=?")
            for key, what in pairs(_fin_dirty) do
                local r = _fin and _fin[key]
                if what == "delete" or not r then
                    fin_del:reset():bind(key):step()
                else
                    fin_put:reset():bind(key, r.fp, r.on):step()
                end
            end
            for fp, what in pairs(_dirty) do
                if what == "delete" then
                    del:reset():bind(fp):step()
                else
                    local e = _memo[fp]
                    if type(e) == "table" then
                        ins:reset():bind(fp, e.p, e.psrc, e.r, e.g, e.b, e.a,
                                         e.s, e.sk and 1 or nil, e.m, e.hl, e.hm,
                                         e.rp, e.rpm, e.pd, e.pdm, e.rtl, e.ci):step()
                        n = n + 1
                    end
                end
            end
        end)
        if ok then db:exec("COMMIT;") else db:exec("ROLLBACK;") end
        if not ok then error("flush failed") end
        return n
    end, 0)
    -- Cleared either way: a store that cannot be written is not a reason to
    -- keep retrying the same rows on every subsequent flush. The memo still
    -- answers for the session.
    _dirty = {}
    _fin_dirty = {}
    return written
end

-- flushSoon(): a flush a few seconds after the last change, for writers
-- that have no flush point of their own (Repo.readProgress).
local _flush_armed = false
function M.flushSoon()
    if _flush_armed then return end
    _flush_armed = true
    local ok, UIManager = pcall(require, "ui/uimanager")
    if ok and UIManager and UIManager.scheduleIn then
        UIManager:scheduleIn(3, function() _flush_armed = false; M.flush() end)
    else
        _flush_armed = false
        M.flush()
    end
end

-- clearPageCounts() -> number of books cleared
-- The reset. Only the count and where it came from; the sampled colour and
-- the cached status are a different kind of knowledge and survive (the shelf
-- would otherwise go cold and re-decode every cover for nothing).
function M.clearPageCounts()
    M.flush()
    local n = with(function(db)
        local row = M.one(db, "SELECT COUNT(*) FROM book_facts WHERE pages IS NOT NULL")
        local count = row and tonumber(row[1]) or 0
        db:exec("UPDATE book_facts SET pages=NULL, pages_src=NULL WHERE pages IS NOT NULL;")
        return count
    end, 0)
    -- The memo holds the old answers; drop just the counts from it too.
    for _fp, e in pairs(_memo) do
        if type(e) == "table" then e.p, e.psrc = nil, nil end
    end
    return n
end

-- clearLooks() -> number of books cleared
-- Forget every sampled spine colour, so each spine samples its cover again on
-- its next paint. Counts and status stay, like clearPageCounts keeps the
-- looks. Issue 537: a reader's spines were saved grey while their covers were
-- in colour, and a look is otherwise only dropped one book at a time.
function M.clearLooks()
    M.flush()
    local n = with(function(db)
        local row = M.one(db, "SELECT COUNT(*) FROM book_facts WHERE r IS NOT NULL")
        local count = row and tonumber(row[1]) or 0
        db:exec("UPDATE book_facts SET r=NULL, g=NULL, b=NULL, aspect=NULL WHERE r IS NOT NULL;")
        return count
    end, 0)
    for _fp, e in pairs(_memo) do
        if type(e) == "table" then e.r, e.g, e.b, e.a = nil, nil, nil, nil end
    end
    return n
end

function M.countRows()
    return with(function(db)
        local row = M.one(db, "SELECT COUNT(*) FROM book_facts")
        return row and tonumber(row[1]) or 0
    end, 0)
end

-- countPageCounts() -> how many books carry a scanned count, for the caller
-- that wants to say "clear 431 page counts?" before doing it.
function M.countPageCounts()
    M.flush()
    return with(function(db)
        local row = M.one(db, "SELECT COUNT(*) FROM book_facts WHERE pages IS NOT NULL")
        return row and tonumber(row[1]) or 0
    end, 0)
end

-- migrateFrom(legacy) -> number of books taken across
-- `legacy` is the old spine_looks table: filepath -> {r,g,b,a,p,s,sk,m}. The
-- caller writes and flushes THIS store before clearing the old key, so an
-- interrupted migration costs nothing and simply runs again.
function M.migrateFrom(legacy)
    if type(legacy) ~= "table" then return 0 end
    local n = 0
    for fp, e in pairs(legacy) do
        if type(fp) == "string" and type(e) == "table" then
            M.put(fp, { p = tonumber(e.p), psrc = e.psrc,
                        r = tonumber(e.r), g = tonumber(e.g), b = tonumber(e.b),
                        a = tonumber(e.a), s = e.s,
                        sk = e.sk == true or nil, m = tonumber(e.m) })
            n = n + 1
        end
    end
    return n
end

return M
