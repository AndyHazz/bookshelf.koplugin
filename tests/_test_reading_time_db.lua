-- tests/_test_reading_time_db.lua
-- Reading time and pages for a period, counted as KOReader's own statistics
-- screens count them (a Reddit report: Bookshelf's numbers did not match
-- KOReader's). Both start-menu cards read the raw page_stat_data table, while
-- KOReader reads the page_stat VIEW, which rescales a book's recorded pages to
-- its current page count.
--
-- Driven against REAL SQLite, with the view taken from the installed
-- KOReader's own statistics plugin, so the claim pinned is "the same numbers
-- KOReader shows", not my reading of its SQL. Needs KOReader's luajit:
--   /usr/lib/koreader/luajit tests/_test_reading_time_db.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local KO = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
local function readAll(p)
    local f = io.open(p, "r")
    if not f then return nil end
    local s = f:read("*a"); f:close(); return s
end
local STATS_SRC = readAll(KO .. "/plugins/statistics.koplugin/main.lua")
if not (STATS_SRC and readAll(KO .. "/common/lua-ljsqlite3/init.lua")) then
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
local ok_sq, SQ3 = pcall(require, "lua-ljsqlite3/init")
if not ok_sq then print("SKIP: ljsqlite3 will not load here"); os.exit(0) end

local warned = {}
package.loaded["logger"] = { dbg = function() end, info = function() end,
    warn = function(...) warned[#warned + 1] = table.concat({ ... }, " ") end,
    err = function() end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
local TMPDIR = os.getenv("TMPDIR") or "/tmp"
local DIR = TMPDIR .. "/bookshelf_reading_time_test"
os.execute("rm -rf '" .. DIR .. "' && mkdir -p '" .. DIR .. "'")
package.loaded["datastorage"] = { getSettingsDir = function() return DIR end }

local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

-- KOReader's own view, and its own "today" query, out of its source.
local VIEW_SQL = STATS_SRC:match("local STATISTICS_DB_PAGE_STAT_VIEW_SCHEMA = %[%[(.-)%]%]")
local INDEX_SQL = STATS_SRC:match("local STATISTICS_DB_PAGE_STAT_DATA_INDEX = %[%[(.-)%]%]")
local TODAY_SQL = STATS_SRC:match("function ReaderStatistics:getTodayBookStats%(%).-local sql_stmt = %[%[(.-)%]%]")
assert(VIEW_SQL and TODAY_SQL and INDEX_SQL, "could not find KOReader's page_stat view or today query")

local DB = DIR .. "/statistics.sqlite3"
local function makeDb(rows, books)
    os.remove(DB)
    local c = SQ3.open(DB)
    c:exec([[CREATE TABLE book (id integer PRIMARY KEY autoincrement, title text,
        md5 text, pages integer, total_read_time integer, total_read_pages integer);
      CREATE TABLE page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0,
        start_time integer NOT NULL DEFAULT 0, duration integer NOT NULL DEFAULT 0,
        total_pages integer NOT NULL DEFAULT 0, UNIQUE (id_book, page, start_time));]])
    c:exec(INDEX_SQL)
    c:exec(VIEW_SQL)
    for id, pages in pairs(books) do
        c:exec(string.format("INSERT INTO book (id, title, pages) VALUES (%d, 'b%d', %d);", id, id, pages))
    end
    for _i, r in ipairs(rows) do
        c:exec(string.format("INSERT INTO page_stat_data VALUES (%d, %d, %d, %d, %d);",
            r[1], r[2], r[3], r[4], r[5]))
    end
    c:close()
end

local RT = require("lib/bookshelf_reading_time")
local NOW = os.time()
local DAY = RT.dayStart(NOW)
local WEEK = RT.weekStart(NOW)

local function koreaderToday(since)
    local c = SQ3.open(DB)
    local pages, secs = c:rowexec(string.format(TODAY_SQL, since))
    c:close()
    return tonumber(secs) or 0, tonumber(pages) or 0
end

t.test("the week starts on Monday, the day at midnight", function()
    local d = os.date("*t", WEEK)
    eq(d.wday, 2, "week start is not a Monday")
    eq(d.hour, 0); eq(d.min, 0)
    assert(WEEK <= DAY and DAY - WEEK < 7 * 86400)
    eq(os.date("*t", DAY).hour, 0)
end)

t.test("pages come from the rescaled view, as KOReader counts them", function()
    -- Recorded when the book had 200 pages; it has 100 now (bigger font).
    -- Four recorded pages are two of today's pages.
    makeDb({
        { 1, 1, DAY + 10, 30, 200 }, { 1, 2, DAY + 40, 30, 200 },
        { 1, 3, DAY + 70, 30, 200 }, { 1, 4, DAY + 100, 30, 200 },
    }, { [1] = 100 })
    local got = RT.withStats(function(conn)
        local secs, pages = RT.period(conn, DAY)
        return { secs = secs, pages = pages }
    end)
    assert(got, "no result")
    eq(got.pages, 2, "raw page_stat_data rows counted, not the rescaled view")
    eq(got.secs, 120)
    local ks, kp = koreaderToday(DAY)
    eq(got.pages, kp); eq(got.secs, ks)
end)

t.test("time matches KOReader's today screen, with no second cap", function()
    -- One page read twice today for 100s each (each visit already capped
    -- when KOReader wrote it). KOReader's today shows 200s, not 120s.
    makeDb({
        { 1, 5, DAY + 10, 100, 100 }, { 1, 5, DAY + 500, 100, 100 },
        { 2, 9, DAY + 900, 45, 300 }, { 2, 9, DAY - 3600, 50, 300 },
    }, { [1] = 100, [2] = 300 })
    local r = RT.withStats(function(conn) return { RT.period(conn, DAY) } end)
    local secs, pages = r[1], r[2]
    local ks, kp = koreaderToday(DAY)
    eq(secs, ks, "time differs from KOReader's today")
    eq(pages, kp, "pages differ from KOReader's today")
    eq(secs, 245); eq(pages, 2)
end)

t.test("the period query uses KOReader's start_time index", function()
    -- GROUP BY id_book, page lets the planner walk the (id_book, page,
    -- start_time) unique index over the whole table instead: 69ms against
    -- 9ms on a 300k-row history on desktop.
    makeDb({ { 1, 1, DAY + 10, 30, 100 } }, { [1] = 100 })
    -- ljsqlite3 mangles EXPLAIN's text column here, so ask the sqlite3 shell.
    local probe = io.popen("command -v sqlite3")
    local have = probe and probe:read("*l"); if probe then probe:close() end
    if not have or have == "" then return t.skip("no sqlite3 shell") end
    local sql = "EXPLAIN QUERY PLAN " .. RT.PERIOD_SQL:gsub("%?", tostring(DAY)) .. ";"
    local p = io.popen("sqlite3 '" .. DB .. "' \"" .. sql .. "\"")
    local text = p:read("*a"); p:close()
    assert(text:find("page_stat_data_start_time", 1, true), "plan: " .. text)
end)

t.test("a long mixed history gives KOReader's numbers exactly", function()
    local rows, n = {}, 0
    for b = 1, 3 do
        for i = 1, 400 do
            n = n + 1
            -- pages revisited, some before the period, recorded at two page counts
            rows[#rows + 1] = { b, (i * 7) % 90 + 1, DAY - 50000 + i * 211 + b, (i * 13) % 120 + 1,
                                (i % 3 == 0) and 90 or 180 }
        end
    end
    makeDb(rows, { [1] = 120, [2] = 60, [3] = 90 })
    for _i, since in ipairs({ DAY - 40000, DAY - 1000, DAY, WEEK }) do
        local r = RT.withStats(function(conn) return { RT.period(conn, since) } end)
        local ks, kp = koreaderToday(since)
        eq(r[1], ks, "time since " .. since); eq(r[2], kp, "pages since " .. since)
    end
end)

t.test("no database: no stats, and no warning", function()
    os.remove(DB)
    warned = {}
    eq(RT.withStats(function() return 1 end), nil)
    eq(#warned, 0)
end)

-- The two start-menu cards, end to end.
local function seedWeek()
    makeDb({
        { 1, 1, DAY + 10, 30, 200 }, { 1, 2, DAY + 40, 30, 200 },   -- today: 1 page, 60s
        { 1, 3, WEEK + 1, 90, 200 },                                -- this week
        { 1, 4, WEEK - 3600, 99, 200 },                             -- last week
    }, { [1] = 100 })
end

t.test("Reading stats card: today and this week as KOReader counts them", function()
    seedWeek()
    local Stats = dofile("micromodules/reading_stats.lua")
    assert(Stats._test and Stats._test.queryStats, "reading_stats exposes no test hook")
    local s = Stats._test.queryStats()
    assert(s, "no stats")
    eq(s.today_pages, select(2, koreaderToday(DAY)))
    eq(s.today_secs, select(1, koreaderToday(DAY)))
    eq(s.week_secs, select(1, koreaderToday(WEEK)))
    eq(s.today_pages, (WEEK == DAY) and 2 or 1)
end)

t.test("Reading goals card: today and this week from the same count", function()
    seedWeek()
    package.loaded["lib/bookshelf_settings_store"] = { read = function(_k, d) return d end, save = function() end }
    local Goal = dofile("micromodules/reading_goal.lua")
    local d = Goal._test.queryTimeData()
    assert(d, "no time data")
    eq(d.today_secs, select(1, koreaderToday(DAY)))
    eq(d.week_secs, select(1, koreaderToday(WEEK)))
end)

t.test("no card or token reads the raw table for time or pages", function()
    for _i, f in ipairs({ "micromodules/reading_stats.lua", "micromodules/reading_goal.lua" }) do
        assert(not readAll(f):find("page_stat_data", 1, true), f .. " still reads page_stat_data")
    end
    local repo = readAll("lib/bookshelf_book_repository.lua")
    local today = repo:match("\nfunction Repo%.todayStats%(%)\n(.-)\nend\n")
    assert(today and today:find("bookshelf_reading_time", 1, true),
        "Repo.todayStats (%pages_today, %time_today) does not share the count")
end)

t.done()
