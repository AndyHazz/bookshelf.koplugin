--[[
Micro-module: Reading list, for MangaDex.

The reader's MangaDex reading statuses at a glance (Reading 12, Plan to read
30, Completed 104...), each row a way into the shelf of that status. The
counts come from the statuses the source keeps for this card (Src.statuses:
this session's answer, else the one kept on disk), never from statusOf,
which is the shelves' read state and stays as it was.

Drawing reads that and nothing else. The one network path is the check, on
a tap, through Src.whenOnline (KOReader asks to turn Wi-Fi on; that is the
reader's call). Counts are numbers of the reader's own list and show no
titles, so they are not filtered by the content setting.

See lib/bookshelf_mangadex_modules for the off card and the watcher that
redraws the card when what it shows changes.
]]
local _ = require("lib/bookshelf_i18n").gettext
local N_ = require("lib/bookshelf_plural").ngettext
local T = require("ffi/util").template


local function Shared() return require("lib/bookshelf_mangadex_modules") end
local function Src() return require("lib/bookshelf_mangadex_source") end
local function Account() return require("lib/bookshelf_mangadex_account") end
local function UI() return require("lib/bookshelf_mangadex_ui") end

-- Model ---------------------------------------------------------------------

-- model() gives { state = "off" | "signed_out" | "unchecked" | "empty" | "ok",
-- rows = { { status, label, count } ... } in MangaDex's order, non-zero only,
-- total, at, sig }. Memoised on the map held and when it was fetched.
local _model = { key = nil, m = nil }
local function model()
    local Sh = Shared()
    if not Sh.enabled() then return { state = "off", rows = {}, total = 0, sig = "off" } end
    local signed = Account().signedIn() and true or false
    local map, at
    if signed then map, at = Src().statuses() end
    local key = table.concat({ tostring(signed), tostring(map), tostring(at) }, "|")
    if _model.key == key then return _model.m end
    local m = { rows = {}, total = 0, at = at }
    if not signed then
        m.state = "signed_out"
    elseif type(map) ~= "table" then
        m.state = "unchecked"
    else
        local counts = {}
        for _id, st in pairs(map) do counts[st] = (counts[st] or 0) + 1 end
        local labels = UI().STATUS_LABELS
        for _i, st in ipairs(require("lib/bookshelf_mangadex_api").STATUSES) do
            local n = counts[st] or 0
            if n > 0 then
                m.rows[#m.rows + 1] = { status = st, label = labels[st] and labels[st]() or st, count = n }
                m.total = m.total + n
            end
        end
        m.state = #m.rows > 0 and "ok" or "empty"
    end
    local parts = { m.state, tostring(m.at or "-") }
    for _i, r in ipairs(m.rows) do parts[#parts + 1] = r.status .. "=" .. r.count end
    m.sig = table.concat(parts, "|")
    _model = { key = key, m = m }
    return m
end

-- Checking ------------------------------------------------------------------

-- The tap's "working" flag (Shared.busyFlag: one stale look, 60 s).
local _busy = require("lib/bookshelf_mangadex_modules").busyFlag()
local function busy() return _busy.on() end

-- check(cb) -- fetch the statuses again: the card's one network path. A
-- second tap while one is out does nothing.
local function check(cb)
    if busy() then return false end
    local S, Sh = Src(), Shared()
    _busy.start()
    S.whenOnline(function()
        S.requestStatuses(true, function(map, err)
            _busy.clear()
            if type(map) ~= "table" then S.notify(S.errorText(err)) end
            -- The failure path fires no change: have the card look again.
            Sh.poke()
            if cb then cb(map, err) end
        end)
    end)
    Sh.poke()
    return true
end

local function sigNow() return model().sig .. (busy() and "|busy" or "") end

-- A made-up card for the Add picker when there is nothing to show yet.
local function sample()
    local labels = UI().STATUS_LABELS
    local m = { state = "ok", sample = true, at = os.time() - 7200, rows = {}, total = 0 }
    for _i, r in ipairs({ { "reading", 12 }, { "plan_to_read", 30 }, { "completed", 41 }, { "on_hold", 3 } }) do
        m.rows[#m.rows + 1] = { status = r[1], label = labels[r[1]](), count = r[2] }
        m.total = m.total + r[2]
    end
    return m
end

-- Drawing -------------------------------------------------------------------

-- footerText(m[, len]) gives the bubble's words: len "short" leaves out the
-- "tap to check", "tiny" says only how long ago.
local function footerText(m, len)
    if busy() then return _("Checking...") end
    local ago = Shared().ago(m.at)
    if ago then
        if len == "tiny" then return ago end
        if len == "short" then return T(_("Checked %1"), ago) end
        return T(_("Checked %1, tap to check"), ago)
    end
    return _("Tap to check")
end

local function titlesWord(n) return N_("title", "titles", n) end

local function draw(ctx, m)
    local Style = require("lib/bookshelf_mangadex_style")
    local max = 1
    for _i, r in ipairs(m.rows) do if r.count > max then max = r.count end end
    local function itemsOf(rows)
        local items = {}
        for _i, r in ipairs(rows) do
            items[#items + 1] = { label = r.label, value = r.count, bar = r.count / max,
                id = "s:" .. r.status }
        end
        return items
    end
    -- MangaDex's order; a cell too small for every status: the busiest
    -- first, the last place saying how many more there are.
    local ranked = {}
    for i, r in ipairs(m.rows) do ranked[i] = r end
    table.sort(ranked, function(a, b) return a.count > b.count end)
    local widget, regions = Style.layout(ctx, {
        caption = _("Reading list"),
        fill_needed = true,
        action = { id = "check", texts = { footerText(m), footerText(m, "short"), footerText(m, "tiny") } },
        parts = function(tw, scale)
            return { { drop = 1, w = Style.figure{ value = m.total, unit = titlesWord(m.total), scale = scale } } }
        end,
        fill = function(tw, room, scale)
            local max_rows = not ctx.height and 4 or nil
            local wd, regs, shown = Style.list{ items = itemsOf(m.rows), width = tw, room = room,
                scale = scale, max = max_rows }
            if wd and shown < #m.rows then
                wd:free()
                wd, regs = Style.list{ items = itemsOf(ranked), width = tw, room = room, scale = scale,
                    max = max_rows, more = function(n) return T(_("+%1 more"), n) end }
            end
            return wd, regs
        end,
    })
    if ctx.set_tap_regions then ctx.set_tap_regions(regions) end
    return widget
end

-- Opening -------------------------------------------------------------------

local function openStatus(ctx, status)
    local src = { list = "status", status = status }
    return Shared().openOrOffer(ctx, src, UI().listName(src))
end

-- The whole card is the check (unchecked, empty): its region.
local function checkCard(ctx, widget)
    if ctx.set_tap_regions then
        ctx.set_tap_regions({ { id = "check", x = 0, y = 0,
            w = math.max(50, ctx.width or 50), h = widget:getSize().h } })
    end
    return widget
end

return {
    key     = "mangadex_reading_list",   -- stable id stored in user menus; never change it
    -- On a spine shelf, among the books, it starts with no card border.
    shelf_border = false,
    title   = _("MangaDex reading list"),
    summary = _("From your last MangaDex check. Tap to check."),
    pack    = "MangaDex",
    min_w   = 2,
    tap_feedback = true,
    self_sized = true,   -- its own type size from the cell (Style.cardScale)
    available = function() return Shared().enabled() end,

    -- Only the check keeps the start menu open: it reloads into "Checking...".
    keep_open = function(ctx) return ctx ~= nil and ctx.tapped_region == "check" end,

    render = function(ctx)
        local Sh = Shared()
        local m = model()
        if m.state == "off" then return Sh.offCard(ctx) end
        if ctx.preview then
            if m.state ~= "ok" then m = sample() end
            return draw(ctx, m)
        end
        Sh.watch(ctx.refresh, sigNow, ctx.entry)
        if m.state == "signed_out" then
            if ctx.set_tap_regions then ctx.set_tap_regions({}) end
            return (Sh.message(ctx, { tab = _("Reading list"), title = _("Sign in to see your reading list"),
                hint = _("Sign in under Bookshelf > MangaDex.") }))
        end
        if m.state == "unchecked" then
            return checkCard(ctx, (Sh.message(ctx, { tab = _("Reading list"), title = _("Not checked yet"),
                hint = _("Your MangaDex reading statuses. Needs Wi-Fi."),
                action = busy() and _("Checking...") or _("Tap to check") })))
        end
        if m.state == "empty" then
            return checkCard(ctx, (Sh.message(ctx, { tab = _("Reading list"), title = _("Your reading list is empty"),
                hint = _("Set a title's reading status from its details."),
                action = busy() and _("Checking...") or _("Tap to check") })))
        end
        return draw(ctx, m)
    end,

    on_tap = function(ctx)
        local m = model()
        if m.state == "off" or m.state == "signed_out" then return end
        local region = ctx.tapped_region
        if region == "check" then return check() end
        if type(region) == "string" and region:sub(1, 2) == "s:" then
            return openStatus(ctx, region:sub(3))
        end
        if m.rows[1] then return openStatus(ctx, m.rows[1].status) end
        return check()
    end,

    _test = {
        model = model, check = check,
        reset = function() _model = { key = nil }; _busy.clear() end,
    },
}
