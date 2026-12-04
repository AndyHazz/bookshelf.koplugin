--[[
bookshelf_mangadex_db.lua -- the MangaDex stores' SQLite files.

WHY. The store kept its bookkeeping as whole Lua files, each read and
rewritten in full: probes.lua (737 KB on the maintainer's PW5, read on the
first MangaDex shelf and rewritten every few seconds while browsing), the
download index (rewritten whole on every chapter that comes down) and each
title's chapter list (rewritten whole, 200 KB for a long series, on every
read mark). A row each, written when it changes, costs the same whatever
the size of the rest.

TWO FILES, NOT ONE, because they are two kinds of thing:

  cache   cache/bookshelf/mangadex/mangadex_cache.sqlite3
          what MangaDex said (probes, read marks), fetched again when
          missing. It sits inside the cache folder, so "clear cache" and a
          reader deleting that folder by hand both take it with everything
          else, and nothing is lost that the network cannot bring back.
  user    settings/bookshelf/mangadex.sqlite3
          what only this device knows: the downloads, the chapters finished
          here, what waits to go up to the reader's account. Never in the
          cache folder, so clearing the cache cannot orphan a download.

One file with both would have to be emptied table by table on "clear
cache", and a reader deleting the cache folder would then keep a stale
half of it (or, kept in settings, lose nothing when they meant to).

THE PATTERN is lib/bookshelf_book_facts_db's: ljsqlite3 required under
pcall (no SQLite, no store: the callers fall back), WAL with a journal size
limit, and a failed open remembered for the session, so a full volume costs
one failed open, not one per call. Every call goes through with(), so an
error from SQLite logs and answers a default instead of reaching a paint.
(KOReader's own cover database once poisoned its handle on a failed open
and failed every lookup for the rest of the session; nothing here keeps a
half-opened handle.)

BATCHING. soon(name, fn) collects writers and runs them a few seconds after
the last one asked, each in one transaction, so a run of probe answers is
one commit, not one per job. flush() runs them now (on exit).
]]

-- Looked up when needed: the store loads in places without KOReader's logger.
local function warn(...)
    local ok, logger = pcall(require, "logger")
    if ok and logger and logger.warn then logger.warn(...) end
end

local M = {}

M.CACHE_NAME = "mangadex_cache.sqlite3"
M.USER_NAME = "mangadex.sqlite3"
M.FLUSH_DELAY_S = 3

local SCHEMA = {
    cache = [[
CREATE TABLE IF NOT EXISTS probe (
    manga_id TEXT PRIMARY KEY,
    at       INTEGER,
    seen     INTEGER,
    data     TEXT
);
CREATE INDEX IF NOT EXISTS probe_seen ON probe(seen);
CREATE TABLE IF NOT EXISTS chapter_read (
    manga_id   TEXT NOT NULL,
    chapter_id TEXT NOT NULL,
    PRIMARY KEY (manga_id, chapter_id)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS meta (
    k TEXT PRIMARY KEY,
    v TEXT
);
CREATE TABLE IF NOT EXISTS cbz_seen (
    path  TEXT PRIMARY KEY,
    stamp TEXT
);
]],
    user = [[
CREATE TABLE IF NOT EXISTS download (
    id       TEXT PRIMARY KEY,
    manga_id TEXT,
    data     TEXT
);
CREATE TABLE IF NOT EXISTS volume (
    key      TEXT PRIMARY KEY,
    manga_id TEXT,
    data     TEXT
);
CREATE TABLE IF NOT EXISTS dl_manga (
    id   TEXT PRIMARY KEY,
    data TEXT
);
CREATE TABLE IF NOT EXISTS done_local (
    id TEXT PRIMARY KEY
);
CREATE TABLE IF NOT EXISTS sync_read (
    id       TEXT PRIMARY KEY,
    manga_id TEXT,
    r        INTEGER
);
CREATE TABLE IF NOT EXISTS sync_start (
    manga_id TEXT PRIMARY KEY,
    status   TEXT
);
CREATE TABLE IF NOT EXISTS sync_started (
    manga_id TEXT PRIMARY KEY,
    status   TEXT
);
CREATE TABLE IF NOT EXISTS meta (
    k TEXT PRIMARY KEY,
    v TEXT
);
]],
}
local NAMES = { cache = M.CACHE_NAME, user = M.USER_NAME }

-- which -> { db, path, failed, stmts }
local _slots = { cache = {}, user = {} }

-- Tests: true makes every open fail, as a reader without SQLite would see.
M._disabled = false

-- open(which, dir) -> db | nil, reason
-- `dir` must exist (the store makes its folders). Asked with another dir
-- than the open handle's (a test moving its temp dir), the old one closes.
function M.open(which, dir)
    local slot = _slots[which]
    if not slot then return nil, "unknown" end
    local path = tostring(dir) .. "/" .. NAMES[which]
    if slot.db and slot.path == path then return slot.db end
    if slot.failed and slot.path == path then return nil, slot.failed end
    if slot.db then M.close(which) end
    slot.path = path
    if M._disabled then slot.failed = "disabled"; return nil, slot.failed end
    local ok_sq, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not (ok_sq and SQ3) then slot.failed = "no-sqlite"; return nil, slot.failed end
    local ok_open, db = pcall(SQ3.open, path)
    if not (ok_open and db) then
        slot.failed = "open-failed"
        warn("[bookshelf] mangadex db: cannot open", path, tostring(db))
        return nil, slot.failed
    end
    local ok_p, perr = pcall(function()
        db:exec("PRAGMA journal_mode=WAL;")
        db:exec("PRAGMA synchronous=NORMAL;")
        db:exec("PRAGMA busy_timeout=5000;")
        db:exec("PRAGMA journal_size_limit=2097152;")
        -- Checkpointed every ~800 KB of log rather than SQLite's 4 MB: the
        -- log is read through on every open and every read until then.
        db:exec("PRAGMA wal_autocheckpoint=200;")
        db:exec(SCHEMA[which])
    end)
    if not ok_p then
        pcall(function() db:close() end)
        slot.failed = "schema-failed"
        warn("[bookshelf] mangadex db: schema failed", path, tostring(perr))
        return nil, slot.failed
    end
    slot.db, slot.stmts, slot.failed = db, {}, nil
    return db
end

-- available() -> true when SQLite loads here at all: asked before making a
-- folder for a file that could never be opened.
local _have_sqlite = nil
function M.available()
    if M._disabled then return false end
    if _have_sqlite == nil then
        _have_sqlite = pcall(require, "lua-ljsqlite3/init") and true or false
    end
    return _have_sqlite
end

-- failed(which) -> the reason the last open failed, or nil.
function M.failed(which)
    local slot = _slots[which]
    return slot and slot.failed or nil
end

-- close(which) -- and forget a failed open, so the next ask tries again.
-- The log is folded into the file first and emptied: KOReader quits without
-- closing anything, and a handle never closed left every row in the -wal
-- file (140 KB beside a 4 KB database on the maintainer's PW5).
function M.close(which)
    local slot = _slots[which]
    if not slot then return end
    if slot.db then
        pcall(function() slot.db:exec("PRAGMA wal_checkpoint(TRUNCATE);") end)
        pcall(function() slot.db:close() end)
    end
    slot.db, slot.stmts, slot.failed, slot.path = nil, nil, nil, nil
end

function M.closeAll()
    M.close("cache")
    M.close("user")
end

-- stmt(which, sql) -> a prepared statement, reset, kept for the session.
function M.stmt(which, sql)
    local slot = _slots[which]
    local st = slot.stmts[sql]
    if not st then
        st = slot.db:prepare(sql)
        slot.stmts[sql] = st
    end
    return st:reset()
end

-- with(which, dir, fn, default) -> fn(db)'s answer, or default when the
-- file will not open or fn raised.
function M.with(which, dir, fn, default)
    local db = M.open(which, dir)
    if not db then return default end
    local ok, res = pcall(fn, db)
    if not ok then
        warn("[bookshelf] mangadex db:", which, tostring(res))
        return default
    end
    return res
end

-- tx(which, dir, fn) -> true when fn ran and committed. One transaction:
-- a batch of rows is one commit on a device's flash, not one per row.
function M.tx(which, dir, fn)
    local db = M.open(which, dir)
    if not db then return false end
    local ok_b, berr = pcall(function() db:exec("BEGIN;") end)
    if not ok_b then
        warn("[bookshelf] mangadex db:", which, "cannot begin:", tostring(berr))
        return false
    end
    local ok, err = pcall(fn, db)
    if ok then
        ok, err = pcall(function() db:exec("COMMIT;") end)
    end
    if not ok then
        pcall(function() db:exec("ROLLBACK;") end)
        warn("[bookshelf] mangadex db:", which, tostring(err))
        return false
    end
    return true
end

-- run(which, sql, ...) -- one statement, its rows not wanted. Inside a tx
-- or with() only (the handle must be open).
function M.run(which, sql, ...)
    local st = M.stmt(which, sql)
    if select("#", ...) > 0 then st:bind(...) end
    st:step()
end

-- rows(which, sql, ...) -> a list of the rows (each a list of columns; a
-- NULL column is nil, an INTEGER one a 64-bit cdata: tonumber it). Stepped
-- to the end, so the statement holds no read lock afterwards.
function M.rows(which, sql, ...)
    local st = M.stmt(which, sql)
    if select("#", ...) > 0 then st:bind(...) end
    local out = {}
    local row = st:step()
    while row do
        out[#out + 1] = row
        row = st:step()
    end
    return out
end

-- count(which, sql, ...) -> the first column of the first row, as a number.
function M.count(which, sql, ...)
    local r = M.rows(which, sql, ...)[1]
    return r and tonumber(r[1]) or 0
end

-- ── Batched writes ───────────────────────────────────────────────────────

local _pending, _order = {}, {}
local _armed = false

-- flush() -> how many writers ran. Each in the order first asked.
function M.flush()
    _armed = false
    local order = _order
    local pending = _pending
    _pending, _order = {}, {}
    local n = 0
    for _i, name in ipairs(order) do
        local fn = pending[name]
        if fn then
            local ok, err = pcall(fn)
            if not ok then warn("[bookshelf] mangadex db flush:", name, tostring(err)) end
            n = n + 1
        end
    end
    return n
end

-- soon(name, fn) -- run fn a few seconds after the last ask, once, however
-- many times it was asked meanwhile. Without a UI loop (tests, scripts),
-- or with M._now set, it runs at once.
function M.soon(name, fn)
    if not _pending[name] then _order[#_order + 1] = name end
    _pending[name] = fn
    local UI = package.loaded["ui/uimanager"]
    if M._now or not (UI and UI.scheduleIn) then
        M.flush()
        return
    end
    if UI.unschedule then UI:unschedule(M.flush) end
    UI:scheduleIn(M.FLUSH_DELAY_S, M.flush)
    _armed = true
end

-- pending() -> true when a batch waits.
function M.pending() return _armed or next(_pending) ~= nil end

return M
