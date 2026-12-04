--[[
Micro-module: Discover, for MangaDex.

A random title to try, picked only when the reader taps: one of the
thousand most-followed titles with chapters in the reader's language
(Src.requestRandom). The pick is kept in the module's own store, so it is
still there after a restart and offline; its cover is asked for in the same
tap and shows when it lands.

Drawing reads the kept pick and the cover cache, nothing else. The one
network path is the roll, on a tap, through Src.whenOnline (KOReader asks to
turn Wi-Fi on; that is the reader's call). The kept pick is checked against
the content setting on every model build: a pick above the setting reads as
no pick.

See lib/bookshelf_mangadex_modules for the off card and the watcher that
redraws the card when what it shows changes.
]]
local _ = require("lib/bookshelf_i18n").gettext
local C_ = require("lib/bookshelf_i18n").pgettext

local RECENT_KEEP = 20       -- picks not offered again, kept across restarts
local DESC_KEEP = 600        -- characters of the description kept

local function Shared() return require("lib/bookshelf_mangadex_modules") end
local function Src() return require("lib/bookshelf_mangadex_source") end
local function Store() return require("lib/bookshelf_mangadex_store") end
local function UI() return require("lib/bookshelf_mangadex_ui") end
local function moduleStore()
    return require("lib/bookshelf_module_kit").moduleStore("mangadex_discover")
end

-- The kept pick: { rec, at, recent = { ids } }.
local function kept()
    local p = moduleStore():get("pick")
    return type(p) == "table" and p or {}
end

-- slim(rec) -> what of a title the card and its details need, the
-- description cut short: the store holds it for good.
local function slim(rec)
    local out = {}
    for _i, k in ipairs({ "id", "title", "authors", "tags", "tag_ids", "cover_file", "rating",
            "status", "year", "demographic", "long_strip", "score", "last_volume", "last_chapter" }) do
        out[k] = rec[k]
    end
    local d = rec.description
    if type(d) == "string" and d ~= "" then
        if #d > DESC_KEEP then
            -- Cut at a space, not inside a word (or a UTF-8 character).
            local cut = d:sub(1, DESC_KEEP):match("^(.*)%s") or d:sub(1, DESC_KEEP)
            d = cut .. "..."
        end
        out.description = d
    end
    return out
end

-- Rolling ---------------------------------------------------------------------

-- The tap's "working" flag (Shared.busyFlag: one stale look, 60 s).
local _busy = require("lib/bookshelf_mangadex_modules").busyFlag()
local function busy() return _busy.on() end

-- keep(rec) -- store a new pick and remember its id.
local function keep(rec)
    local p = kept()
    local recent = {}
    for _i, id in ipairs(type(p.recent) == "table" and p.recent or {}) do
        if id ~= rec.id then recent[#recent + 1] = id end
    end
    recent[#recent + 1] = rec.id
    while #recent > RECENT_KEEP do table.remove(recent, 1) end
    moduleStore():set("pick", { rec = slim(rec), at = os.time(), recent = recent })
end

-- roll(cb) -- fetch a new pick: the card's one network path. A second tap
-- while one is out does nothing.
local function roll(cb)
    if busy() then return false end
    local S, Sh = Src(), Shared()
    _busy.start()
    S.whenOnline(function()
        S.requestRandom(function(rec, err)
            _busy.clear()
            if type(rec) == "table" and rec.id then
                keep(rec)
            elseif err ~= "busy" then
                S.notify(S.errorText(err))
            end
            -- A pick fires no change of the source: have the card look again.
            Sh.poke()
            if cb then cb(rec, err) end
        end, kept().recent)
    end)
    Sh.poke()
    return true
end

-- Model -------------------------------------------------------------------------

-- model() gives { state = "off" | "none" | "busy" | "ok", rec, cover, busy,
-- record, sig }. "busy" is a roll out with no pick to show; a pick being
-- replaced stays "ok" with busy set. Memoised on the pick, the content
-- setting, its cover and the roll.
local _model = { key = nil, m = nil }
local function model()
    local Sh = Shared()
    if not Sh.enabled() then return { state = "off", sig = "off" } end
    local rec = kept().rec
    if type(rec) ~= "table" or not rec.id then rec = nil end
    local S = Src()
    local cover = rec and Store().coverIfHeld(rec.id, rec.cover_file) or nil
    local b = busy()
    local key = table.concat({ rec and rec.id or "-", tostring(S.opts().rating),
        tostring(cover), tostring(b) }, "|")
    if _model.key == key then return _model.m end
    if rec and not S.ratingOk(rec) then rec, cover = nil, nil end
    local m = { rec = rec, cover = cover, busy = b }
    m.state = rec and "ok" or (b and "busy" or "none")
    if rec then m.record = Sh.titleRecord(rec) end
    m.sig = table.concat({ m.state, rec and rec.id or "-", tostring(cover), tostring(b) }, "|")
    _model = { key = key, m = m }
    return m
end

local function sigNow() return model().sig end

-- A made-up card for the Add picker when there is no pick yet.
local function sample()
    local rec = { id = "sample", title = C_("sample manga", "Title"), authors = { C_("sample manga", "Author") },
        tags = { "Action", "Comedy", "Fantasy" }, status = "ongoing", year = 2020 }
    return { state = "ok", sample = true, rec = rec,
        record = { id = "sample", title = rec.title, display_title = rec.title, has_cover = false,
                   cover_text = { title = rec.title, tint = true } } }
end

-- Drawing -------------------------------------------------------------------------

local function bubbleText(m)
    if m.busy then return _("Finding a title...") end
    if m.rec then return _("Roll again") end
    return _("Roll the dice")
end

-- factsLine(rec) -> "Ongoing · 2019", or nil.
local function factsLine(rec)
    local facts = {}
    local st = UI().PUB_STATUS[rec.status or ""]
    if st then facts[#facts + 1] = st() end
    if rec.year then facts[#facts + 1] = tostring(rec.year) end
    if #facts == 0 then return nil end
    return table.concat(facts, " · ")
end

local function draw(ctx, m)
    local Kit = require("lib/bookshelf_module_kit")
    local Style = require("lib/bookshelf_mangadex_style")
    local rec = m.rec
    local function free(wd) if wd and wd.free then wd:free() end end

    -- The tags in rows across tw, at most max_rows of them; nil for none.
    local function tagRows(tw, max_rows, scale)
        local tags = type(rec.tags) == "table" and rec.tags or {}
        if #tags == 0 or max_rows < 1 then return nil end
        local sc = Kit.sc(scale)
        local items, x, y, row, rh = {}, 0, 0, 1, 0
        local tgap = sc(4)
        for _i, t in ipairs(tags) do
            local c = Style.chip{ text = t, scale = scale, max_width = tw }
            local cs = c:getSize()
            if x > 0 and x + cs.w > tw then
                row = row + 1
                if row > max_rows then free(c) break end
                x, y = 0, y + rh + tgap
            end
            if x == 0 and cs.w > tw then free(c) break end
            items[#items + 1] = { c, x, y }
            x = x + cs.w + tgap
            rh = math.max(rh, cs.h)
        end
        if #items == 0 then return nil end
        return Style.canvas(tw, y + rh, items)
    end

    -- The description (no pick: what the roll does), muted, in room.
    local dtext = rec and rec.description
        or (not rec and _("A random pick from the most-followed titles on MangaDex, with chapters in your language."))
        or nil
    if type(dtext) ~= "string" or dtext == "" then dtext = nil end
    local function description(tw, room, scale)
        if not dtext or (room and room < Kit.sc(scale)(36)) then return nil end
        if not room then
            return Style.text{ role = "body", muted = true, text = dtext, width = tw, lines = 3, scale = scale }
        end
        return Kit.fitText{ text = dtext, size = Style.TYPE.body[2], scale_pct = scale, width = tw,
            fgcolor = Kit.COLOR_MUTED, max_h = room }
    end

    local widget, regions = Style.layout(ctx, {
        caption = _("Discover"),
        cover = rec and { record = m.record, id = "title" }
            or { widget = function(cw, ch) return Style.placeholder{ width = cw, height = ch, text = "?",
                scale = ctx.scale } end },
        body_id = rec and "title" or nil,
        action = { id = "another", texts = { bubbleText(m) } },
        parts = function(tw, scale)
            local sp = Style.space(scale)
            local list = {}
            if rec then
                list[#list + 1] = { w = Style.text{ role = "title", text = rec.title or "", width = tw,
                    lines = 2, scale = scale } }
                if type(rec.authors) == "table" and #rec.authors > 0 then
                    list[#list + 1] = { gap = sp.xs, drop = 3, w = Style.text{ role = "meta",
                        text = table.concat(rec.authors, ", "), width = tw, scale = scale } }
                end
                local facts = factsLine(rec)
                if facts then
                    list[#list + 1] = { gap = sp.xs, drop = 4, w = Style.text{ role = "meta", text = facts,
                        width = tw, scale = scale } }
                end
                local tags = tagRows(tw, 2, scale)
                if tags then list[#list + 1] = { drop = 2, w = tags } end
            else
                list[#list + 1] = { w = Style.text{ role = "title", text = _("Tap for a random manga"),
                    width = tw, lines = 2, scale = scale } }
                list[#list + 1] = { gap = sp.xs, drop = 1, w = Style.text{ role = "meta",
                    text = _("Needs Wi-Fi."), width = tw, scale = scale } }
            end
            return list
        end,
        fill = function(tw, room, scale, below)
            if below then return nil end
            return description(tw, room, scale)
        end,
        below = function(width, room, scale) return description(width, room, scale) end,
    })
    -- No pick: the whole card rolls.
    if not rec then
        local sz = widget:getSize()
        regions = { { id = "another", x = 0, y = 0, w = sz.w, h = sz.h } }
    end
    if ctx.set_tap_regions then ctx.set_tap_regions(regions) end
    return widget
end

-- Opening -------------------------------------------------------------------------

-- The title's details, offline: what the store holds of it. "Load chapters"
-- and the rest are the reader's own choices from there.
local function openDetails(rec)
    local St, S = Store(), Src()
    if not St.manga[rec.id] then St.holdManga(rec) end
    return UI().folderDialog(S.mangaRecord(rec), nil)
end

return {
    key     = "mangadex_discover",   -- stable id stored in user menus; never change it
    -- On a spine shelf, among the books, it starts with no card border.
    shelf_border = false,
    title   = _("Discover manga"),
    summary = _("MangaDex. Needs internet."),
    pack    = "MangaDex",
    min_w   = 2,
    tap_feedback = true,
    self_sized = true,   -- its own type size from the cell (Style.cardScale)
    network = { "api.mangadex.org", "uploads.mangadex.org" },
    available = function() return Shared().enabled() end,

    -- Rolling keeps the start menu open: it reloads into "Finding a title...".
    keep_open = function(ctx) return not (ctx ~= nil and ctx.tapped_region == "title") end,

    render = function(ctx)
        local Sh = Shared()
        local m = model()
        if m.state == "off" then return Sh.offCard(ctx) end
        if ctx.preview then
            if m.state ~= "ok" then m = sample() end
            return draw(ctx, m)
        end
        Sh.watch(ctx.refresh, sigNow, ctx.entry)
        return draw(ctx, m)
    end,

    on_tap = function(ctx)
        local m = model()
        if m.state == "off" then return end
        if ctx.tapped_region == "title" and m.rec then return openDetails(m.rec) end
        return roll()
    end,

    _test = {
        model = model, roll = roll, kept = kept, slim = slim, bubbleText = bubbleText,
        reset = function() _model = { key = nil }; _busy.clear() end,
    },
}
