-- lib/bookshelf_finished_ledger.lua
-- The books Bookshelf has seen finished, so a finished book keeps counting
-- after its file is deleted.
--
-- WHY. "Books read" (Reading goals' books this month / year, %books_read) was
-- worked out from what is on disk now: each book's sidecar status. Delete a
-- finished book and its sidecar goes with it, so the book fell out of the
-- count, while its reading time stayed in KOReader's statistics database and
-- in every time total. KOReader's statistics record no finished flag (the
-- book table has pages and pages read, which do not say "finished"), so the
-- fact has to be kept here, at the moment a book is seen finished.
--
-- KEY. The book's partial MD5, the checksum KOReader's statistics key books
-- by, so the same book under two paths, or moved, is one book; the path when
-- there is no checksum. One row per book: a book finished twice counts once,
-- under its latest finish date.
--
-- COUNTING. Live finished books (from the sidecars, as before) come first.
-- A recorded book is added only when its key is not already counted AND its
-- file is gone: while the file is there, its sidecar is the authority, so a
-- book marked unread or being read again is not counted from an old record.
--
-- Stored in the per-book facts database (lib/bookshelf_book_facts_db).
local M = {}

local function facts()
    local ok, F = pcall(require, "lib/bookshelf_book_facts_db")
    if ok and F and F.finishedRows then return F end
    return nil
end

-- key(md5, fp) -> the record key for a book.
function M.key(md5, fp)
    if type(md5) == "string" and md5 ~= "" then return md5 end
    return "fp:" .. tostring(fp)
end

-- dateOf(v) -> "YYYY-MM-DD" | nil, from a sidecar's summary.modified in any of
-- the shapes KOReader has written (a date string, a timestamp, an os.date
-- table).
function M.dateOf(v)
    if type(v) == "string" then
        local d = v:match("^(%d%d%d%d%-%d%d%-%d%d)")
        if d then return d end
        local y, m = v:match("^(%d%d%d%d)%-(%d%d)")
        if y then return y .. "-" .. m .. "-01" end
        return nil
    end
    if type(v) == "number" then return os.date("%Y-%m-%d", v) end
    if type(v) == "table" and tonumber(v.year) then
        return string.format("%04d-%02d-%02d", tonumber(v.year),
            tonumber(v.month) or 1, tonumber(v.day) or 1)
    end
    return nil
end

-- seen(fp, status, md5, on): what a book's sidecar, actually read, says now.
-- Callers pass the sidecar's own summary.status, and only when there was a
-- summary to read: a deleted file, a missing sidecar or an unmounted card has
-- none, and must leave the record alone (that is the whole point of it).
--
-- Finished ("complete" in the sidecar, "finished" once normalised) records the
-- book. Any other status forgets the records under this path. So a finished
-- book read again (set back to reading) and then deleted before it is
-- finished a second time no longer counts, even for the year it was first
-- finished in: the record holds one finish per book, and a reader who
-- restarts a book has told KOReader it is not finished.
--
-- No summary.modified means no finish date: the book counts in lifetime
-- totals, but in no year's or month's goal once its file is gone.
-- Writes only on a change.
function M.seen(fp, status, md5, on)
    local F = facts()
    if not (F and fp) then return end
    local path_key = "fp:" .. tostring(fp)
    local changed = false
    if status == "complete" or status == "finished" then
        local key = M.key(md5, fp)
        local date = M.dateOf(on)
        local keep_fp = fp
        local r = F.finishedRow(key)
        if r then
            -- Another copy of the same book, still on disk, already holds the
            -- record: leave it there, or two copies rewrite it in turn.
            if r.fp and r.fp ~= fp and M._exists(r.fp) then keep_fp = r.fp end
            if r.on and (date == nil or r.on > date) then date = r.on end
        end
        changed = F.putFinished(key, keep_fp, date)
        -- The checksum is known now: the record made under the path goes.
        if key ~= path_key and F.finishedRow(path_key) then
            F.dropFinished(path_key); changed = true
        end
    elseif type(status) == "string" then
        -- Every record under this path: by checksum and by path (an older
        -- build could leave both).
        local keys = { path_key }
        local by_path = F.finishedKeyFor(fp)
        if by_path then keys[#keys + 1] = by_path end
        if type(md5) == "string" and md5 ~= "" then keys[#keys + 1] = md5 end
        for _i, k in ipairs(keys) do
            local r = F.finishedRow(k)
            if r and r.fp == fp then F.dropFinished(k); changed = true end
        end
    end
    if changed and F.flushSoon then F.flushSoon() end
end

-- knownMd5(fp) -> the checksum this path was recorded under, or nil. Saves
-- opening the sidecar again for a book already recorded.
function M.knownMd5(fp)
    local F = facts()
    local k = F and F.finishedKeyFor(fp)
    if k and k:sub(1, 3) ~= "fp:" then return k end
    return nil
end

function M.rows()
    local F = facts()
    return F and F.finishedRows() or {}
end

function M.exists(fp)
    local lfs = require("libs/libkoreader-lfs")
    return lfs.attributes(fp, "mode") == "file"
end
-- The check seen() uses; tests swap it.
M._exists = function(fp) return M.exists(fp) end

-- merge(live, rows, exists) -> { { key, fp, on }, ... }, one per book.
-- live: { { fp, md5, on }, ... } the books seen finished now.
-- rows: recorded books ({ key, fp, on }); exists(fp) -> is the file there.
function M.merge(live, rows, exists)
    local out, at = {}, {}
    for _i, e in ipairs(live or {}) do
        local k = M.key(e.md5, e.fp)
        local on = M.dateOf(e.on)
        local i = at[k]
        if not i then
            out[#out + 1] = { key = k, fp = e.fp, on = on }
            at[k] = #out
        elseif on and (out[i].on == nil or on > out[i].on) then
            out[i].on = on
        end
    end
    for _i, r in ipairs(rows or {}) do
        if not at[r.key] and not exists(r.fp) then
            out[#out + 1] = { key = r.key, fp = r.fp, on = r.on }
            at[r.key] = #out
        end
    end
    return out
end

-- counted(live, keep, exists) -> merge over the recorded books, those `keep`
-- turns down left out before any file is looked at (a stat each, and a tired
-- Kindle can take 60ms over one).
function M.counted(live, keep, exists)
    local rows = M.rows()
    if keep then
        local kept = {}
        for _i, r in ipairs(rows) do if keep(r) then kept[#kept + 1] = r end end
        rows = kept
    end
    return M.merge(live, rows, exists or M.exists)
end

return M
