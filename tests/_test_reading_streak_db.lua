-- tests/_test_reading_streak_db.lua
-- The reading streak's incremental day count against a real statistics
-- table: run under KOReader's luajit (/usr/lib/koreader/luajit), like the
-- other *_db suites. A second query dates only the new rows, and a deletion
-- the increment cannot see is caught by the weekly recount and by the newest
-- rowid going down.
-- Skips cleanly under a plain interpreter so run.sh stays green:
--   /usr/lib/koreader/luajit tests/_test_reading_streak_db.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local KO = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
local probe = io.open(KO .. "/common/lua-ljsqlite3/init.lua", "r")
if not probe then print("SKIP: no KOReader tree at " .. KO .. "; needs real sqlite"); os.exit(0) end
probe:close()
package.path  = KO .. "/frontend/?.lua;" .. KO .. "/common/?.lua;"
             .. KO .. "/common/?/init.lua;" .. KO .. "/?.lua;" .. package.path
package.cpath = KO .. "/common/?.so;" .. KO .. "/libs/?.so;" .. KO .. "/?.so;" .. package.cpath
if not pcall(require, "ffi/loadlib") then print("SKIP: ffi/loadlib unavailable"); os.exit(0) end
local okSQ, SQ3 = pcall(require, "lua-ljsqlite3/init")
if not okSQ then print("SKIP: ljsqlite3 will not load here"); os.exit(0) end

package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["lib/bookshelf_plural"] = { ngettext = function(s) return s end }
package.loaded["ffi/util"] = { template = function(s) return s end }
local spec = dofile("micromodules/reading_streak.lua")
local collect = spec._collectDays
local t = dofile("tests/_helpers.lua").runner()

local path = os.tmpname()
os.remove(path)
local conn = SQ3.open(path)
conn:exec("CREATE TABLE page_stat_data (id_book INTEGER, page INTEGER, start_time INTEGER, duration INTEGER);")
local function add(ts)
    conn:prepare("INSERT INTO page_stat_data VALUES (1, 1, ?, 30)"):reset():bind(ts):step()
end
local function localDay(ts)   -- what strftime('%s', date(ts,'localtime')) gives
    local d = os.date("*t", ts)
    local st = conn:prepare("SELECT CAST(strftime('%s', ?) AS INTEGER)")
    local r = st:reset():bind(string.format("%04d-%02d-%02d", d.year, d.month, d.day)):step()
    local v = tonumber(r[1]); st:close()
    return v
end
local T0 = os.time({ year = 2026, month = 3, day = 1, hour = 20 })
for i = 0, 9 do add(T0 + i * 86400) end

local function full() return collect(conn, nil, os.time()) end
local function same(a, b, label)
    assert(#a.list == #b.list, label .. ": " .. #a.list .. " days against " .. #b.list)
    for i = 1, #a.list do assert(a.list[i] == b.list[i], label .. " day " .. i) end
end

t.test("a full count dates every row once per day", function()
    local s = full()
    assert(#s.list == 10 and s.max == 10)
    assert(s.list[1] == localDay(T0))
end)

t.test("an increment adds the new rows' days, past ones included", function()
    local s = full()
    add(T0 + 20 * 86400)              -- a new day
    add(T0 - 30 * 86400)              -- synced from another device: in the past
    add(T0 + 3 * 86400 + 60)          -- a day already counted
    local inc = collect(conn, s, os.time())
    assert(inc.full_at == s.full_at, "an increment is not a full count")
    assert(inc.max == 13)
    same(inc, full(), "increment")
end)

t.test("a deletion is caught when the newest rowid goes down", function()
    local s = full()
    conn:exec("DELETE FROM page_stat_data WHERE rowid = (SELECT MAX(rowid) FROM page_stat_data);")
    local again = collect(conn, s, os.time())
    same(again, full(), "after a delete")
    assert(again.full_at >= s.full_at)
end)

t.test("a rowid handed out again is caught", function()
    local s = full()
    conn:exec("DELETE FROM page_stat_data WHERE rowid = (SELECT MAX(rowid) FROM page_stat_data);")
    add(T0 + 40 * 86400)              -- takes the deleted row's rowid
    local again = collect(conn, s, os.time())
    assert(again.max == s.max, "the test needs the rowid reused")
    same(again, full(), "after a reused rowid")
end)

t.test("and a deletion further down by the weekly recount", function()
    local s = full()
    conn:exec("DELETE FROM page_stat_data WHERE rowid = 1;")   -- the first day, far from the top
    add(T0 + 50 * 86400)
    local stale = collect(conn, s, os.time())
    assert(#stale.list == #full().list + 1, "the increment cannot see that deletion")
    local week_on = collect(conn, s, os.time() + 8 * 86400)
    same(week_on, full(), "the weekly recount")
end)

t.test("an empty table counts no days", function()
    local c2 = SQ3.open(path .. "-empty")
    c2:exec("CREATE TABLE page_stat_data (id_book INTEGER, page INTEGER, start_time INTEGER, duration INTEGER);")
    local s = collect(c2, nil, os.time())
    assert(#s.list == 0 and s.max == 0)
    c2:close(); os.remove(path .. "-empty")
end)

conn:close()
os.remove(path)
t.done()
