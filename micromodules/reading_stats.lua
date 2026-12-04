--[[
Start-menu module: today's / this week's reading time from KOReader's
statistics plugin database. See README.md in this directory for the
module spec contract.
]]
local _ = require("lib/bookshelf_i18n").gettext
local N_ = require("lib/bookshelf_plural").ngettext
local T = require("ffi/util").template

-- Shared formatter (Kit.fmtDuration). One deliberate display change from the
-- old local copy: a whole hour renders "2h", not "2h 00m".
local function fmtDuration(secs)
    return require("lib/bookshelf_module_kit").fmtDuration(secs)
end

-- Focus-step rebuilds re-render module rows on every keystroke; a short
-- TTL keeps sqlite out of that path while staying fresh across reopens.
local STATS_TTL_S = 30
local _stats_cache -- { at = <epoch>, data = <queryStats result or false> }

-- Returns { today_secs, today_pages, week_secs } or nil. Counted as
-- KOReader's own statistics screens count them (lib/bookshelf_reading_time),
-- with the week from Monday. Never blocks long: read-only open + 200ms busy
-- timeout; any failure -> nil.
local function queryStats()
    local RT = require("lib/bookshelf_reading_time")
    return RT.withStats(function(conn)
        local now = os.time()
        local today_secs, today_pages = RT.period(conn, RT.dayStart(now))
        local week_secs = RT.period(conn, RT.weekStart(now))
        return {
            today_secs  = today_secs,
            today_pages = today_pages,
            week_secs   = week_secs,
        }
    end)
end

-- pagesText(n) -> "1 page" or "12 pages": one page is singular, as the
-- other page counts say it (lib/bookshelf_hardcover_picker).
local function pagesText(n)
    return T(N_("%1 page", "%1 pages", tonumber(n) or 0), n)
end

local function readStats()
    if _stats_cache and os.time() - _stats_cache.at < STATS_TTL_S then
        return _stats_cache.data or nil
    end
    local result = queryStats()
    _stats_cache = { at = os.time(), data = result or false }
    return result
end

return {
    key   = "stats", -- stable id stored in user menus; never change it
    -- Text: unreadable one grid column wide (truncates or breaks words).
    min_w = 2,
    title = _("Reading stats"),
    summary = _("From KOReader statistics. Works offline."),
    -- Heading + prominent "today" duration + pages + this-week, built via the
    -- shared valueCard (matches reading_goal; the parent sizes the font).
    -- Reference for the optional aspect hint: in a WIDE cell, lay today's stats
    -- and this-week side by side instead of stacked. `shape` is the 6th render
    -- arg; fall back to deriving it so the start menu / picker still work.
    render = function(ctx)
        local width, scale_pct, _preview, avail_h, _refresh, shape = ctx.width, ctx.scale, ctx.preview, ctx.height, ctx.refresh, ctx.shape
        local Kit = require("lib/bookshelf_module_kit")
        local mw  = math.max(50, width)
        local s = readStats()
        if not s then
            local TextWidget = require("lib/bookshelf_colour_text")
            return TextWidget:new{
                text = _("Stats unavailable"),
                face = Kit.face(15, scale_pct),
                fgcolor = Kit.COLOR_MUTED, max_width = mw,
            }
        end
        shape = shape or Kit.shape(width, avail_h)
        if shape == "wide" then
            local HorizontalGroup = require("ui/widget/horizontalgroup")
            local HorizontalSpan  = require("ui/widget/horizontalspan")
            local gap  = Kit.sc(scale_pct)(12)
            local half = math.floor((mw - gap) / 2)
            return HorizontalGroup:new{
                align = "top",
                Kit.valueCard{ width = half, scale_pct = scale_pct,
                    heading = _("Reading stats"), value = fmtDuration(s.today_secs),
                    suffix = " " .. _("today"), sub = pagesText(s.today_pages) },
                HorizontalSpan:new{ width = gap },
                Kit.valueCard{ width = half, scale_pct = scale_pct,
                    heading = _("This week"), value = fmtDuration(s.week_secs) },
            }
        end
        return Kit.valueCard{
            width = mw, scale_pct = scale_pct,
            heading = _("Reading stats"),
            value   = fmtDuration(s.today_secs),
            suffix  = " " .. _("today"),
            sub     = pagesText(s.today_pages),
            context = T(_("This week: %1"), fmtDuration(s.week_secs)),
        }
    end,
    on_tap = function()
        local ok, Dispatcher = pcall(require, "dispatcher")
        if ok then Dispatcher:execute({ reading_progress = true }) end
    end,
    _test = { queryStats = queryStats, pagesText = pagesText },
}
