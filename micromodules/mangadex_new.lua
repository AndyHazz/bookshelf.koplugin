--[[
Micro-module: New chapters, for MangaDex.

Whether the titles the reader follows have chapters not read yet, as of the
last check, and which. The numbers come from the cached "New for you" list
(the shelf of that name writes it, and so does this card's check). Drawing
the card reads that cache and nothing else: the one thing here that asks the
network for anything is the check, and it runs only when the reader taps it,
through Src.whenOnline (KOReader asks to turn Wi-Fi on; that is the reader's
call).

Counts are as of the check, not live: reading a chapter does not lower them
until the next check, and the footer says how old they are. The cache key
holds the language, content setting and long-strip setting, so changing one
reads as "not checked yet" rather than a list made for other settings.

See lib/bookshelf_mangadex_modules for the off card and the watcher that
redraws the card when what it shows changes.
]]
local _ = require("lib/bookshelf_i18n").gettext
local N_ = require("lib/bookshelf_plural").ngettext
local T = require("ffi/util").template

local COUNTS = { "fit", 0, 3, 5 }
local DEFAULT_COUNT = "fit"
local MENU_ROWS = 3          -- rows with no cell to measure (the start menu)

local function Shared() return require("lib/bookshelf_mangadex_modules") end
local function Src() return require("lib/bookshelf_mangadex_source") end
local function Store() return require("lib/bookshelf_mangadex_store") end
local function Account() return require("lib/bookshelf_mangadex_account") end

local UPDATES = { list = "updates" }

-- Model ---------------------------------------------------------------------

-- model() gives { state = "off" | "signed_out" | "unchecked" | "ok", total,
-- titles = { { id, title, n } ... }, at, sig }. Memoised on what it reads, so
-- a paint costs a few table reads.
local _model = { key = nil, m = nil }
local function model()
    local Sh, S, St = Shared(), Src(), Store()
    if not Sh.enabled() then return { state = "off", titles = {}, total = 0, sig = "off" } end
    local signed = Account().signedIn() and true or false
    local o = S.opts()
    local level = signed and St.level(S.levelKey(UPDATES)) or nil
    local key = table.concat({ St.gen or 0, tostring(o.rating), tostring(o.lang),
        tostring(o.no_long_strip), tostring(signed), level and tostring(level.at) or "-" }, "|")
    if _model.key == key then return _model.m end
    local m = { titles = {}, total = 0 }
    if not signed then
        m.state = "signed_out"
    elseif not level then
        m.state = "unchecked"
    else
        m.state, m.at = "ok", level.at
        for _i, rec in ipairs(level.items or {}) do
            local n = tonumber(rec.new_chapters) or 0
            if n > 0 and Sh.ratingOk(rec) then
                m.titles[#m.titles + 1] = { id = rec.id, title = rec.title or "", n = n, rec = rec }
                m.total = m.total + n
            end
        end
    end
    local parts = { m.state, tostring(m.total), tostring(m.at or "-") }
    for _i, t in ipairs(m.titles) do parts[#parts + 1] = t.id .. "=" .. t.n .. "=" .. t.title end
    m.sig = table.concat(parts, "\n")
    _model = { key = key, m = m }
    return m
end

-- rows(model, n[, fit]) gives the titles to list: n is "fit" or a number; fit
-- is how many the cell has room for (none known: the start menu's few).
local function rows(m, n, fit)
    local count = n
    if n == "fit" or n == nil then count = fit or MENU_ROWS
    elseif fit then count = math.min(n, fit) end
    local out = {}
    for i = 1, math.min(count, #m.titles) do out[i] = m.titles[i] end
    return out
end

-- Checking ------------------------------------------------------------------

-- The tap's "working" flag (Shared.busyFlag: one stale look, 60 s).
local _busy = require("lib/bookshelf_mangadex_modules").busyFlag()
local function busy() return _busy.on() end

-- check(cb) -- ask for the list again: the card's one network path. A second
-- tap while one is out does nothing.
local function check(cb)
    if busy() then return false end
    local S, Sh = Src(), Shared()
    _busy.start()
    S.whenOnline(function()
        S.requestList(UPDATES, 0, S.PAGE, function(res, err)
            _busy.clear()
            if not (type(res) == "table" and type(res.items) == "table") then
                S.notify(S.errorText(err))
            end
            -- The failure path fires no change: have the card look again.
            Sh.poke()
            if cb then cb(res, err) end
        end)
    end)
    Sh.poke()
    return true
end

local function sigNow() return model().sig .. (busy() and "|busy" or "") end

-- Settings ------------------------------------------------------------------

local function countOf(ctx)
    local v = ctx and ctx.config and ctx.config:get("count", DEFAULT_COUNT)
    if v == "fit" then return "fit" end
    return tonumber(v) or "fit"
end

local function showSettings(ctx)
    if not (ctx and ctx.config) then return end
    local UIManager    = require("ui/uimanager")
    local ButtonDialog = require("ui/widget/buttondialog")
    local Kit = require("lib/bookshelf_module_kit")
    local cur = countOf(ctx)
    local dialog
    local row = {}
    for _i, n in ipairs(COUNTS) do
        row[#row + 1] = Kit.radioRow{
            label = (n == "fit") and _("Fit") or tostring(n), active = n == cur,
            on_pick = function()
                UIManager:close(dialog)
                ctx.config:set("count", n)
            end,
        }
    end
    dialog = ButtonDialog:new(Kit.withClose{
        title = _("Titles to show"), title_align = "center", width_factor = 0.6,
        buttons = { row },
    })
    UIManager:show(dialog)
end

-- A made-up card for the Add picker when there is nothing cached yet.
local function sample()
    local m = { state = "ok", sample = true, total = 6, at = os.time() - 7200, titles = {} }
    for i, n in ipairs({ 3, 2, 1 }) do
        local title = T(_("Title %1"), i)
        m.titles[i] = { id = "sample" .. i, title = title, n = n, rec = { id = "sample" .. i, title = title } }
    end
    return m
end

-- Drawing -------------------------------------------------------------------

local function titlesText(n)
    return T(N_("In %1 title", "In %1 titles", n), n)
end

-- footerText(m[, short]) gives the bubble's words: short leaves out the
-- "tap to check" a narrow card has no room for.
local function footerText(m, short)
    if busy() then return _("Checking...") end
    local ago = Shared().ago(m.at)
    if ago then
        if short then return T(_("Checked %1"), ago) end
        return T(_("Checked %1, tap to check"), ago)
    end
    return _("Tap to check")
end

local function draw(ctx, m, n_setting)
    local Style = require("lib/bookshelf_mangadex_style")
    local widget, regions = Style.layout(ctx, {
        caption = _("New for you"),
        action = { id = "check", texts = { footerText(m), footerText(m, true) } },
        parts = function(tw, scale)
            local sp = Style.space(scale)
            if m.total == 0 then
                return {
                    { w = Style.text{ role = "title", text = _("All caught up"), width = tw, scale = scale } },
                    { gap = sp.xs, drop = 1, w = Style.text{ role = "body", muted = true, lines = 2,
                        text = _("No new chapters in the titles you follow."), width = tw, scale = scale } },
                }
            end
            local pre, num, post = Style._numberParts(_("%1 new"), m.total)
            return Style.figureParts({ before = pre, value = num, unit = post,
                note = titlesText(#m.titles), scale = scale }, tw)
        end,
        -- The titles, as many as fit (or as the setting says).
        fill = function(tw, room, scale)
            if m.total == 0 then return nil end
            local max = (n_setting ~= "fit") and tonumber(n_setting) or nil
            if not ctx.height then max = math.min(max or MENU_ROWS, MENU_ROWS) end
            if max == 0 then return nil end
            local items = {}
            for _i, t in ipairs(m.titles) do
                local authors = type(t.rec.authors) == "table" and table.concat(t.rec.authors, ", ") or nil
                items[#items + 1] = { label = t.title, meta = authors, value = "+" .. tostring(t.n),
                    unit = _("CH."), cover = Shared().titleRecord(t.rec), id = "m:" .. t.id }
            end
            local wd, regs = Style.list{ items = items, width = tw, room = room, scale = scale,
                thumbs = true, max = max }
            return wd, regs
        end,
    })
    if ctx.set_tap_regions then ctx.set_tap_regions(regions) end
    return widget
end

-- Opening -------------------------------------------------------------------

local function openDetails(ctx, id)
    local S, St = Src(), Store()
    local manga = St.manga[id]
    if not manga then return end
    require("lib/bookshelf_mangadex_ui").folderDialog(S.mangaRecord(manga), nil)
end

local function openShelfOrAsk(ctx)
    local Sh = Shared()
    if Sh.findShelf(function(s) return s.list == "updates" end) then
        return Sh.openOrOffer(ctx, UPDATES, _("New for you"))
    end
    local UIManager    = require("ui/uimanager")
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    dialog = ButtonDialog:new{
        title = _("New chapters"), title_align = "center",
        buttons = {
            { { text = _("Check for new chapters"), callback = function()
                UIManager:close(dialog)
                check()
            end } },
            { { text = _("Add a New for you shelf"), callback = function()
                UIManager:close(dialog)
                local src = { kind = Sh.ID, list = "updates" }
                require("lib/bookshelf_mangadex_ui").addShelf(_("New for you"), src)
            end } },
        },
    }
    UIManager:show(dialog)
end

return {
    key     = "mangadex_new",   -- stable id stored in user menus; never change it
    -- On a spine shelf, among the books, it starts with no card border.
    shelf_border = false,
    title   = _("New manga chapters"),
    summary = _("From your last MangaDex check. Tap to check."),
    pack    = "MangaDex",
    min_w   = 2,
    tap_feedback = true,
    self_sized = true,   -- its own type size from the cell (Style.cardScale)
    available = function() return Shared().enabled() end,

    -- Only the check keeps the start menu open: it reloads into "Checking...".
    keep_open = function(ctx) return ctx ~= nil and ctx.tapped_region == "check" end,
    show_settings = showSettings,

    render = function(ctx)
        local Sh = Shared()
        local m = model()
        if m.state == "off" then return Sh.offCard(ctx) end
        if ctx.preview then
            if m.state ~= "ok" then m = sample() end
            return draw(ctx, m, countOf(ctx))
        end
        Sh.watch(ctx.refresh, sigNow, ctx.entry)
        if m.state == "signed_out" then
            return (Sh.message(ctx, { tab = _("New for you"), title = _("Sign in to see new chapters"),
                hint = _("For the titles you follow. Sign in under Bookshelf > MangaDex.") }))
        end
        if m.state == "unchecked" then
            local widget = Sh.message(ctx, { tab = _("New for you"), title = _("Not checked yet"),
                hint = _("For the titles you follow. Needs Wi-Fi."),
                action = busy() and _("Checking...") or _("Tap to check") })
            if ctx.set_tap_regions then
                ctx.set_tap_regions({ { id = "check", x = 0, y = 0,
                    w = math.max(50, ctx.width or 50), h = widget:getSize().h } })
            end
            return widget
        end
        return draw(ctx, m, countOf(ctx))
    end,

    on_tap = function(ctx)
        local region = ctx.tapped_region
        if region == "check" then return check() end
        if type(region) == "string" and region:sub(1, 2) == "m:" then
            return openDetails(ctx, region:sub(3))
        end
        local m = model()
        if m.state == "off" or m.state == "signed_out" then return end
        openShelfOrAsk(ctx)
    end,

    _test = {
        model = model, rows = rows, check = check,
        reset = function() _model = { key = nil }; _busy.clear() end,
    },
}
