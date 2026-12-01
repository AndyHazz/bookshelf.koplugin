-- lib/bookshelf_reading_time.lua
-- Reading time and pages over a period, counted the way KOReader's own
-- statistics screens count them (ReaderStatistics:getTodayBookStats and its
-- daily / weekly lists), so the Reading stats and Reading goals cards and the
-- %time_today / %pages_today tokens show the numbers KOReader shows:
--
--   * From the page_stat VIEW, not the page_stat_data table. The view rescales
--     a book's recorded pages to its current page count, so a book whose
--     pagination changed (font size, margins) counts the pages it has now.
--   * Time is the plain sum of the durations. KOReader caps each page visit at
--     its max page duration setting when it writes the row, and its period
--     screens add those rows up without a second cap.
--   * Pages are distinct (book, page) pairs in the period.
--
-- One deliberate difference stays: "this week" here starts on Monday, where
-- KOReader's reading progress screen shows the last 7 days.
local M = {}

-- GROUP BY id_book+0, page+0, not id_book, page: the same groups, but bare
-- columns let SQLite walk the (id_book, page, start_time) unique index over
-- the whole table to get them in order, and skip the start_time index. On a
-- 300k-row history (desktop) that was 69ms a query against 9ms.
M.PERIOD_SQL = "SELECT count(*), sum(d) FROM ("
    .. "SELECT sum(duration) AS d FROM page_stat "
    .. "WHERE start_time >= ? GROUP BY id_book+0, page+0)"

-- dayStart(now) -> local midnight of now's day.
function M.dayStart(now)
    local t = os.date("*t", now)
    return os.time{ year = t.year, month = t.month, day = t.day,
                    hour = 0, min = 0, sec = 0 }
end

-- weekStart(now) -> local midnight of the Monday of now's week.
function M.weekStart(now)
    local t = os.date("*t", now)
    return M.dayStart(now) - ((t.wday + 5) % 7) * 86400
end

-- period(conn, since) -> seconds, pages read since `since`.
function M.period(conn, since)
    local stmt = conn:prepare(M.PERIOD_SQL)
    local row = stmt:reset():bind(since):step()
    stmt:close()
    if not row then return 0, 0 end
    return tonumber(row[2]) or 0, tonumber(row[1]) or 0
end

-- withStats(fn) -> fn(conn)'s first result, or nil.
-- Opens KOReader's statistics database read-only with a short busy timeout
-- (the statistics plugin may be mid-write; a render must never wait on it).
-- nil with no fuss when there is no database; nil and a warning on a failure.
function M.withStats(fn)
    local DataStorage = require("datastorage")
    local path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local lfs = require("libs/libkoreader-lfs")
    if lfs.attributes(path, "mode") ~= "file" then return nil end
    local ok, res = pcall(function()
        local SQ3 = require("lua-ljsqlite3/init")
        local conn = SQ3.open(path, "ro")
        local out
        local ok_q, err = pcall(function()
            conn:exec("PRAGMA busy_timeout=200;")
            out = fn(conn)
        end)
        conn:close()
        if not ok_q then error(err) end
        return out
    end)
    if not ok then
        require("logger").warn("[bookshelf] reading statistics unavailable:", res)
        return nil
    end
    return res
end

return M
