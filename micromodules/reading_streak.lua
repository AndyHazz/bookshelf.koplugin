--[[
Start-menu module: reading streak.
Shows the current consecutive-day and best reading streak from KOReader's
statistics plugin database (statistics.sqlite3).
]]
local _ = require("lib/bookshelf_i18n").gettext
local N_ = require("lib/bookshelf_plural").ngettext
local T = require("ffi/util").template

local STREAK_TTL_S = 30
local TAP_KEY = "micromodule_reading_streak_tap"

-- The tap dispatches a KOReader action BY NAME, so the name has to be one
-- KOReader actually registers. "reading_insights_popup" never was: the
-- statistics plugin registers reading_progress, stats_time_range,
-- stats_calendar_view, stats_calendar_day_view, stats_sync,
-- book_statistics and toggle_statistics, and nothing else. Dispatcher looks
-- the key up in settingsList, finds nil, and isActionEnabled(nil) reports it
-- disabled -- so the tap did nothing at all, silently, since the module
-- arrived. reading_progress is the popup the label meant, and is what the
-- reading_stats module already uses for the same job.
--
-- The coercion below doubles as the migration: a stored
-- "reading_insights_popup" is not a value we recognise, so it lands on
-- reading_progress, which is what it was trying to be.
local function readTap()
    local Store = require("lib/bookshelf_settings_store")
    local v = Store.read(TAP_KEY, "stats_calendar_view")
    if v ~= "stats_calendar_view" then v = "reading_progress" end
    return v
end
local _streak_cache

-- Week labels are "%Y-%W" strings (Monday-first). Pure - at file scope so the
-- year-rollover logic is unit-testable via the _isConsecutiveWeek hook below.
local function parseWeekYear(w)
    if not w then return nil end
    local y, wk = w:match("(%d+)-(%d+)")
    y, wk = tonumber(y), tonumber(wk)
    if not y or wk == nil then return nil end
    return y, wk
end

local function isConsecutiveWeek(older, newer)
    local oy, ow = parseWeekYear(older)
    local ny, nw = parseWeekYear(newer)
    if not ny or not oy then return false end
    if ny == oy and nw == ow + 1 then return true end
    if ny == oy + 1 and ow >= 52 then
        -- %W labels the partial week before the year's first
        -- Monday 00 -- but when 1 January IS a Monday there is no
        -- week 00 and the year opens at 01. Sakamoto-style day-of-
        -- week for 1 Jan (0 = Sunday), no os.date/timezone involved.
        local yy = ny - 1
        local jan1_dow = (1 + 5 * (yy % 4) + 4 * (yy % 100) + 6 * (yy % 400)) % 7
        if nw == ((jan1_dow == 1) and 1 or 0) then return true end
    end
    return false
end

local function showSettings(ctx)
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager    = require("ui/uimanager")
    local Store        = require("lib/bookshelf_settings_store")
    local Kit          = require("lib/bookshelf_module_kit")
    local dialog
    local function radio(label, value)
        return Kit.radioRow{
            label = label, active = readTap() == value,
            on_pick = function()
                Store.save(TAP_KEY, value)
                Kit.settingsReopen(ctx, dialog, showSettings)
            end,
        }
    end
    local function header(label)
        return { text = label, enabled = false }
    end
    dialog = ButtonDialog:new(require("lib/bookshelf_module_kit").withClose{
        title        = _("Reading streak"),
        title_align  = "center",
        width_factor = 0.65,
        buttons      = {
            { header(_("Tap action")) },
            { radio(_("Reading insight"), "reading_progress") },
            { radio(_("Reading calendar"), "stats_calendar_view") },
        },
    })
    UIManager:show(dialog)
end

-- The reading days are kept between queries, so a query dates only the page
-- rows added since the last one. Dating every row (strftime 'localtime') was
-- the whole cost: about 100 ms on a laptop per 100,000 rows, so 1-3 s of
-- frozen screen on an e-reader each time the start menu opened more than
-- STREAK_TTL_S after the last (audit 2026-12-20). New rows are found by
-- rowid, not start_time: a statistics sync inserts rows from the past. Rows
-- can be deleted too (a book's statistics reset), which an increment cannot
-- see, so the whole table is dated again when the newest rowid goes down or
-- its row has changed (SQLite gives a deleted top rowid to the next insert),
-- and at least every FULL_RECOUNT_S for a deletion further down.
local FULL_RECOUNT_S = 7 * 86400
local DAYS_SQL = [[
    SELECT DISTINCT CAST(strftime('%s',
           date(start_time, 'unixepoch', 'localtime')) AS INTEGER)
    FROM page_stat_data]]
local _days   -- { list = sorted day epochs, max = rowid, top = that row's start_time, full_at }

-- Days as runs of consecutive days, "first:length,..." in day numbers: a
-- string, so the persisted cache stays one short value whatever the history.
local function encodeDays(list)
    local out, i = {}, 1
    while i <= #list do
        local first = math.floor(list[i] / 86400)
        local len = 1
        while list[i + len] and math.floor(list[i + len] / 86400) == first + len do len = len + 1 end
        out[#out + 1] = first .. ":" .. len
        i = i + len
    end
    return table.concat(out, ",")
end
local function decodeDays(str)
    if type(str) ~= "string" then return nil end
    local list = {}
    for a, b in str:gmatch("(%d+):(%d+)") do
        local first, len = tonumber(a), tonumber(b)
        for k = 0, len - 1 do list[#list + 1] = (first + k) * 86400 end
    end
    if #list == 0 and str ~= "" then return nil end
    return list
end

local function collectDays(conn, prev, now)
    local function rows(sql, bind, fn)
        local st = conn:prepare(sql)
        if bind then st:bind(bind) end
        local row = st:step()
        while row do fn(row); row = st:step() end
        st:close()
    end
    local max, top = 0, nil
    rows("SELECT rowid, start_time FROM page_stat_data ORDER BY rowid DESC LIMIT 1", nil,
        function(r) max, top = tonumber(r[1]) or 0, tonumber(r[2]) end)
    -- The row the last count ended on, as it is now: gone or changed means
    -- rows were deleted and its rowid handed out again.
    local was_top
    if prev and tonumber(prev.max) then
        rows("SELECT start_time FROM page_stat_data WHERE rowid = ?", prev.max,
            function(r) was_top = tonumber(r[1]) end)
    end
    local set, full_at = {}, now
    local add = function(r) set[tonumber(r[1]) or 0] = true end
    if prev and type(prev.list) == "table" and tonumber(prev.max) and max >= prev.max
            and (prev.max == 0 or (was_top ~= nil and was_top == tonumber(prev.top)))
            and now - (tonumber(prev.full_at) or 0) < FULL_RECOUNT_S then
        for _i, d in ipairs(prev.list) do set[d] = true end
        if max > prev.max then rows(DAYS_SQL .. " WHERE rowid > ?", prev.max, add) end
        full_at = prev.full_at
    else
        rows(DAYS_SQL, nil, add)
    end
    local list = {}
    for d in pairs(set) do list[#list + 1] = d end
    table.sort(list)
    return { list = list, max = max, top = top, full_at = full_at }
end

-- Returns { current, current_weeks, best, best_weeks } or nil
local function queryStreak()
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

            _days = collectDays(conn, _days, os.time())
            local days = _days.list

            local ONE_DAY = 86400

            local today_stmt = conn:prepare([[
                SELECT CAST(strftime('%s',
                       date('now', 'localtime'))
                    AS INTEGER)
            ]])
            local today_row = today_stmt:step()
            local today_epoch = tonumber(today_row[1]) or 0
            today_stmt:close()
            local yesterday_epoch = today_epoch - ONE_DAY

            local current = 0
            if #days > 0 then
                local last_day = days[#days]
                if last_day == today_epoch or last_day == yesterday_epoch then
                    local expected = last_day
                    for i = #days, 1, -1 do
                        if days[i] == expected then
                            current  = current + 1
                            expected = expected - ONE_DAY
                        else
                            break
                        end
                    end
                end
            end

            local best = 0
            if #days > 0 then
                local run = 1
                best = 1
                for i = 2, #days do
                    if days[i] == days[i-1] + ONE_DAY then
                        run = run + 1
                        if run > best then best = run end
                    else
                        run = 1
                    end
                end
            end

            -- Distinct ISO weeks (%Y-%W, Monday-first) derived from the day
            -- epochs IN LUA -- avoiding a second full scan of page_stat_data.
            -- day_epoch is the UTC ts of the localtime date, so
            -- os.date("!%Y-%W", day_epoch) yields the same label SQLite's
            -- strftime('%Y-%W', ...,'localtime') would. `days` is sorted, so all
            -- days of a week are contiguous; collapsing consecutive equal labels
            -- gives the distinct weeks in ascending order.
            local weeks = {}
            for i = 1, #days do
                local w = os.date("!%Y-%W", days[i])
                if weeks[#weeks] ~= w then weeks[#weeks + 1] = w end
            end

            -- Derived the same way (os.date) for internal consistency with the
            -- day-derived `weeks`, instead of two more SQLite rowexec calls.
            local current_week_str = os.date("!%Y-%W", today_epoch)
            local last_week_str    = os.date("!%Y-%W", today_epoch - ONE_DAY * 7)

            local best_weeks = 0
            if #weeks > 0 then
                local run = 1
                best_weeks = 1
                for i = 2, #weeks do
                    if isConsecutiveWeek(weeks[i-1], weeks[i]) then
                        run = run + 1
                        if run > best_weeks then best_weeks = run end
                    else
                        run = 1
                    end
                end
            end

            local current_weeks = 0
            if #weeks > 0 then
                local newest = weeks[#weeks]
                if newest == current_week_str or newest == last_week_str then
                    current_weeks = 1
                    for i = #weeks - 1, 1, -1 do
                        if isConsecutiveWeek(weeks[i], weeks[i+1]) then
                            current_weeks = current_weeks + 1
                        else
                            break
                        end
                    end
                end
            end

            out = {
                current       = current,
                current_weeks = current_weeks,
                best          = best,
                best_weeks    = best_weeks,
            }
        end)
        conn:close()
        if not ok_q then error(err) end
        return out
    end)

    if not ok then
        require("logger").warn("[bookshelf] reading streak query failed:", res)
        return nil
    end
    return res
end

-- Persisted last-good result (via the per-module store, a separate settings
-- file), so the first open of a SESSION shows the last-known streak instantly
-- while a fresh value is fetched in the background, instead of a placeholder.
local function persistStore()
    return require("lib/bookshelf_module_kit").moduleStore("reading_streak")
end
local function loadPersisted()
    local ok, c = pcall(function() return persistStore():get("cache") end)
    if ok and type(c) == "table" and type(c.data) == "table" then
        -- The reading days come back too, so even a session's first query
        -- only dates what was read since.
        if not _days and tonumber(c.max) then
            local list = decodeDays(c.days)
            if list then
                _days = { list = list, max = tonumber(c.max), top = tonumber(c.top),
                          full_at = tonumber(c.full_at) or 0 }
            end
        end
        return c
    end
    return nil
end

local _querying = false

-- Run the (single-scan) query OFF the paint thread, refresh the caches, and ping
-- the host to re-render this card. Guarded so concurrent renders (hero grid +
-- start menu) can't fire it twice. This is what keeps a big statistics DB from
-- ever blocking the menu open (issue #194).
local function refreshInBackground(refresh)
    if _querying then return end
    _querying = true
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(0, function()
        local result = queryStreak()
        _streak_cache = { at = os.time(), data = result or false }
        if type(result) == "table" then
            pcall(function()
                local c = { at = os.time(), data = result }
                if _days then
                    c.days, c.max, c.top, c.full_at =
                        encodeDays(_days.list), _days.max, _days.top, _days.full_at
                end
                persistStore():set("cache", c)
            end)
        end
        _querying = false
        if refresh then pcall(refresh) end
    end)
end

-- Non-blocking. Returns the best value available right now:
--   table -> a streak result (fresh or stale-but-shown);
--   false -> queried, statistics unavailable;
--   nil   -> nothing cached yet (loading) -- a fetch has been scheduled.
-- Always (re)schedules a background fetch when the in-memory cache is stale.
local function getStreak(refresh)
    if _streak_cache and os.time() - _streak_cache.at < STREAK_TTL_S then
        return _streak_cache.data
    end
    -- Cold in-memory cache: seed from the persisted store so we can show a value
    -- immediately (marked stale via at=0, so the fetch below still runs).
    if not _streak_cache then
        local p = loadPersisted()
        if p then _streak_cache = { at = 0, data = p.data } end
    end
    refreshInBackground(refresh)
    return _streak_cache and _streak_cache.data or nil
end

local function dayText(n)
    if n == 1 then return T(_("%1 day"), n)
    else return T(_("%1 days"), n) end
end

local function weekText(n)
    if n == 1 then return T(_("%1 week"), n)
    else return T(_("%1 weeks"), n) end
end

-- Build the streak card for a result table `s`: wide = two cards side by side,
-- otherwise one card with a "Best: …" context line.
local function buildCard(Kit, mw, scale_pct, shape, s)
    if shape == "wide" then
        local HorizontalGroup = require("ui/widget/horizontalgroup")
        local HorizontalSpan  = require("ui/widget/horizontalspan")
        -- Two columns sharing the cell width. The current-streak heading is
        -- "Streak" (not "Reading streak", which is too long for half the cell
        -- and truncated to an ellipsis) -- short enough to keep "streak" in the
        -- label so the pairing with "Best streak" reads as current-vs-best.
        -- Slightly wider inter-column gap for breathing room.
        local gap  = Kit.sc(scale_pct)(20)
        local half = math.floor((mw - gap) / 2)
        return HorizontalGroup:new{
            align = "top",
            Kit.valueCard{
                width     = half,
                scale_pct = scale_pct,
                heading   = _("Streak"),
                value     = tostring(s.current),
                suffix    = " " .. N_("day", "days", s.current),
                sub       = weekText(s.current_weeks),
            },
            HorizontalSpan:new{ width = gap },
            Kit.valueCard{
                width     = half,
                scale_pct = scale_pct,
                heading   = _("Best streak"),
                value     = tostring(s.best),
                suffix    = " " .. N_("day", "days", s.best),
                sub       = weekText(s.best_weeks),
            },
        }
    end
    return Kit.valueCard{
        width     = mw,
        scale_pct = scale_pct,
        heading   = _("Reading streak"),
        value     = tostring(s.current),
        suffix    = " " .. N_("day", "days", s.current),
        sub       = weekText(s.current_weeks),
        context   = T(_("Best: %1 · %2"), dayText(s.best), weekText(s.best_weeks)),
    }
end

return {
    key   = "reading_streak",
    -- Text: unreadable one grid column wide (truncates or breaks words).
    min_w = 2,
    title = _("Reading streak"),
    summary = _("From KOReader statistics. Works offline."),
    -- Test hook: the week-consecutiveness rule (incl. the Monday-1-Jan year
    -- rollover) is pure; the registry ignores underscore keys.
    _isConsecutiveWeek = isConsecutiveWeek,
    _encodeDays = encodeDays,
    _decodeDays = decodeDays,
    _collectDays = collectDays,
    render = function(ctx)
        local width, scale_pct, preview, avail_h, shape =
            ctx.width, ctx.scale, ctx.preview, ctx.height, ctx.shape
        local Kit = require("lib/bookshelf_module_kit")
        local mw  = math.max(60, width)
        shape = shape or Kit.shape(width, avail_h)

        -- Picker preview: representative sample, never touch the DB.
        if preview then
            return buildCard(Kit, mw, scale_pct, shape,
                { current = 7, current_weeks = 1, best = 30, best_weeks = 4 })
        end

        -- Non-blocking: returns the cached value now and fetches off the paint
        -- thread, so a large statistics DB can't freeze the menu open (#194).
        local s = getStreak(ctx.refresh)
        if type(s) == "table" then
            return buildCard(Kit, mw, scale_pct, shape, s)
        end
        if s == false then
            -- queried: no statistics DB, or the query failed
            local TextWidget = require("lib/bookshelf_colour_text")
            return TextWidget:new{
                text    = _("Stats unavailable"),
                face    = Kit.face(15, scale_pct),
                fgcolor = Kit.COLOR_MUTED,
                max_width = mw,
            }
        end
        -- nil: nothing cached yet (first-ever fetch in flight) -> brief placeholder
        return Kit.valueCard{
            width     = mw,
            scale_pct = scale_pct,
            heading   = _("Reading streak"),
            value     = "…",
        }
    end,
    show_settings = showSettings,
    on_tap = function()
        local ok, Dispatcher = pcall(require, "dispatcher")
        if ok then Dispatcher:execute({ [readTap()] = true }) end
    end,
}
