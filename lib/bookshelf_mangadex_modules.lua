--[[
bookshelf_mangadex_modules.lua -- what the MangaDex micro modules share: the
"off" and empty cards, "3 h ago", the content check, opening (or offering)
a MangaDex shelf, and one watcher that redraws a card only when what it
shows changed.

Light to load: enabled() reads the setting and loads nothing of MangaDex,
so the Add picker's available() costs a reader who never uses it nothing.
Everything else loads the source on first use.

Nothing here touches the network. A card's network action is its own tap
handler's, through Src.whenOnline.
]]

local function _(s) return require("lib/bookshelf_i18n").gettext(s) end
local function T(s, ...)
    local ok, util = pcall(require, "ffi/util")
    if ok and util.template then return util.template(s, ...) end
    local args = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
end
local function Src() return require("lib/bookshelf_mangadex_source") end

local M = {}

M.ID = "mangadex"

-- enabled() -> MangaDex is switched on (Bookshelf > Online tools > MangaDex).
function M.enabled()
    local ok, v = pcall(function()
        return require("lib/bookshelf_settings_store").read("mangadex_enabled")
    end)
    return ok and v == true
end

-- ── Cards ─────────────────────────────────────────────────────────────────

-- message(ctx, o) -> widget, box: the card every quiet state uses (off,
-- signed out, empty, not checked, all caught up), in the card system
-- (Style.layout): o.tab in the header band, o.title as the headline, o.hint
-- under it, o.action (optional) in the speech bubble at the bottom right.
-- box: the bubble's place in the card ({ x, y, w, h }), nil without one. The
-- hint goes first when there is no room, then the header.
function M.message(ctx, o)
    local Style = require("lib/bookshelf_mangadex_style")
    local widget, regions = Style.layout(ctx, {
        caption = o.tab,
        action = (o.action and o.action ~= "") and { id = "action", texts = { o.action } } or nil,
        parts = function(tw, scale)
            local sp = Style.space(scale)
            local list = { { w = Style.text{ role = "title", text = o.title or "", width = tw,
                lines = 2, scale = scale } } }
            if o.hint and o.hint ~= "" then
                list[#list + 1] = { gap = sp.xs, drop = 1, w = Style.text{ role = "body", text = o.hint,
                    width = tw, lines = 3, muted = true, scale = scale } }
            end
            return list
        end,
    })
    local box
    for _i, r in ipairs(regions) do
        if r.id == "action" then box = { x = r.x, y = r.y, w = r.w, h = r.h } end
    end
    return widget, box
end

-- offCard(ctx) -> a placed card while MangaDex is off.
function M.offCard(ctx)
    return (M.message(ctx, { tab = "MangaDex", title = _("MangaDex is off"),
        hint = _("Turn it on under Bookshelf > Online tools > MangaDex.") }))
end

-- ago(at, now) -> how long ago, in words, or nil without a time.
function M.ago(at, now)
    at = tonumber(at)
    if not at then return nil end
    local d = math.max(0, (tonumber(now) or os.time()) - at)
    if d < 60 then return _("just now") end
    if d < 3600 then return T(_("%1 min ago"), math.floor(d / 60)) end
    if d < 86400 then return T(_("%1 h ago"), math.floor(d / 3600)) end
    if d < 2 * 86400 then return _("yesterday") end
    return T(_("%1 days ago"), math.floor(d / 86400))
end

-- ratingOk(manga) -> within the content setting (and a parent's lock).
function M.ratingOk(manga) return Src().ratingOk(manga) end

-- titleRecord(manga) -> a plain book record of a title, for a cover: its
-- cover when it is on the device, else the made one. Never asks for one.
function M.titleRecord(manga)
    local S = Src()
    local Store = require("lib/bookshelf_mangadex_store")
    local rec = {
        id = "m:" .. tostring(manga.id),
        filepath = S.PREFIX .. "manga/" .. tostring(manga.id),
        title = manga.title, display_title = manga.title,
        authors = manga.authors, author = type(manga.authors) == "table" and manga.authors[1] or nil,
        md_manga = manga.id,
    }
    if S._dress then S._dress(rec, manga) end
    local cover = Store.coverIfHeld(manga.id, manga.cover_file)
    if cover then rec.cover_image_path, rec.has_cover = cover, true end
    return rec
end

-- clampRegions(regions, w, h) -> regions, each cut to the card's w x h box
-- (a bubble's region reaches a few px past the bubble), any left empty
-- dropped. h nil: no bottom.
function M.clampRegions(regions, w, h)
    local out = {}
    for _i, r in ipairs(regions or {}) do
        local x0, y0 = math.max(0, r.x), math.max(0, r.y)
        local x1, y1 = math.min(w, r.x + r.w), r.y + r.h
        if h then y1 = math.min(h, y1) end
        if x1 > x0 and y1 > y0 then
            local c = {}
            for k, v in pairs(r) do c[k] = v end
            c.x, c.y, c.w, c.h = x0, y0, x1 - x0, y1 - y0
            out[#out + 1] = c
        end
    end
    return out
end

-- ── Shelves ───────────────────────────────────────────────────────────────

-- findShelf(pred) -> the first MangaDex shelf whose source pred(source)
-- takes (any MangaDex shelf without pred), or nil. A card's own shelf
-- (not on the main screen) is not one to open.
function M.findShelf(pred)
    local TabModel = require("lib/bookshelf_tab_model")
    for _i, tab in ipairs(TabModel.load() or {}) do
        local s = tab.source
        if type(s) == "table" and s.kind == M.ID and (not pred or pred(s))
                and not (TabModel.isCardOnly and TabModel.isCardOnly(tab)) then
            return tab
        end
    end
    return nil
end

-- sameList(a, b) -> a shelf's source shows the list b names.
local function sameList(a, b)
    return a.list == b.list
        and (b.status == nil or a.status == b.status)
        and (b.list_id == nil or a.list_id == b.list_id)
        and (b.query == nil or a.query == b.query)
end
M._sameList = sameList

local function closeFullscreen(bw)
    if bw and bw._micro_fullscreen and bw._micro_fullscreen.onTapClose then
        bw._micro_fullscreen:onTapClose()
    end
end

-- openOrOffer(ctx, source, name) -- show the shelf of that list, or offer
-- to add one ("Add a shelf of New for you?").
function M.openOrOffer(ctx, source, name)
    local tab = M.findShelf(function(s) return sameList(s, source) end)
    local bw = ctx and ctx.bw
    if tab then
        closeFullscreen(bw)
        if bw and bw._selectChip then bw:_selectChip(tab.parent or tab.id) end
        return tab
    end
    local ConfirmBox = require("ui/widget/confirmbox")
    require("ui/uimanager"):show(ConfirmBox:new{
        text = T(_("Add a shelf of %1?"), name),
        ok_text = _("Add shelf"),
        ok_callback = function()
            closeFullscreen(bw)
            local src = {}
            for k, v in pairs(source) do src[k] = v end
            src.kind = M.ID
            require("lib/bookshelf_mangadex_ui").addShelf(name, src)
        end,
    })
end

-- ── Watching ──────────────────────────────────────────────────────────────
-- A card hands over its refresh and a function returning a signature of
-- what it shows. When the MangaDex source says something changed (or the
-- source pokes, a download queued), each card whose signature moved is
-- refreshed, and only those: covers landing for a shelf being browsed
-- change nothing a card shows, so no card repaints for them.
--
-- Weak keys: a card that is gone (its refresh no longer held by anyone)
-- drops out by itself. sig must not hold the refresh, or it never goes.
local _cards = setmetatable({}, { __mode = "k" })    -- refresh -> { sig, last }
local _owners = setmetatable({}, { __mode = "kv" })  -- owner -> its latest refresh
local _installed = false

local function sigOf(sig)
    local ok, v = pcall(sig)
    if ok then return v end
    return nil
end

-- _check() -- the listener's body: refresh each card whose signature moved.
function M._check()
    local due = {}
    for refresh, c in pairs(_cards) do
        local now = sigOf(c.sig)
        if now ~= c.last then
            c.last = now
            due[#due + 1] = refresh
        end
    end
    for _i, refresh in ipairs(due) do
        local ok, err = pcall(refresh)
        if not ok then
            pcall(function() require("logger").warn("Bookshelf: MangaDex module refresh failed:", err) end)
        end
    end
end

local function install()
    if _installed then return end
    _installed = true
    require("lib/bookshelf_sources").onChanged("mangadex_modules", function(id)
        if id == nil or id == M.ID then M._check() end
    end)
end

-- watch(refresh, sig, owner) -- called from render: remember the card and
-- what it shows now. owner (optional, ctx.entry): the card's own table, so
-- a rebuilt card's new refresh replaces the old one instead of both firing.
function M.watch(refresh, sig, owner)
    if type(refresh) ~= "function" or type(sig) ~= "function" then return end
    if owner ~= nil then
        local old = _owners[owner]
        if old and old ~= refresh then _cards[old] = nil end
        _owners[owner] = refresh
    end
    local c = _cards[refresh]
    if c then
        c.sig, c.last = sig, sigOf(sig)
    else
        _cards[refresh] = { sig = sig, last = sigOf(sig) }
    end
    install()
end

-- watched(refresh) -> that card is still on the watch list (it goes when
-- the card is rebuilt under the same owner, or is let go).
function M.watched(refresh) return refresh ~= nil and _cards[refresh] ~= nil end

-- poke() -- check the watched cards (a download was queued). Several in a
-- row (a batch queued) are checked once, on the next tick.
local _poke_pending = false
function M.poke()
    if _poke_pending then return end
    local ok, UIManager = pcall(require, "ui/uimanager")
    if not (ok and UIManager and UIManager.nextTick) then return M._check() end
    _poke_pending = true
    UIManager:nextTick(function()
        _poke_pending = false
        M._check()
    end)
end

-- ── A tap's "working" flag ─────────────────────────────────────────────────
-- A card's network tap (check, roll) shows "Checking..." until its answer.
-- KOReader gives no word when the reader declines Wi-Fi, so the callback may
-- never run: after STALE_BUSY_S the flag reads as off by itself, and one look
-- scheduled just after then redraws the card. Each flag keeps one look: a
-- new start unschedules the last, so rapid taps do not pile them up.
M.STALE_BUSY_S = 60

-- busyFlag() -> { on(), start(), clear(), at }.
function M.busyFlag()
    local f = { at = nil }
    local function look() M.poke() end
    local function unschedule()
        pcall(function() require("ui/uimanager"):unschedule(look) end)
    end
    function f.on() return f.at ~= nil and os.time() - f.at < M.STALE_BUSY_S end
    function f.start()
        f.at = os.time()
        unschedule()
        pcall(function() require("ui/uimanager"):scheduleIn(M.STALE_BUSY_S + 1, look) end)
    end
    function f.clear()
        f.at = nil
        unschedule()
    end
    return f
end

-- ── One card's last widget ────────────────────────────────────────────────
-- A host renders a card several times in one layout pass (the grid's size
-- search, then its padding pass), and again on each refresh. memoWidget hands
-- the same widget back while nothing it shows has changed.
--
-- The host frees the renders it does not keep, and the old cell after a swap,
-- so a widget handed out twice would be freed under the cell still showing
-- it. Each hand-out is counted and its free() only counts down: the widget is
-- really freed when the last holder lets go, and then it is not handed out
-- again.

-- colourSig(c) -> a string of a colour's value, for a key.
local function colourSig(c)
    if type(c) == "nil" then return "-" end
    local ok, v = pcall(function()
        local x = c:getColorRGB32()
        return x.r .. "," .. x.g .. "," .. x.b
    end)
    if ok then return v end
    ok, v = pcall(function() return tostring(c:getColor8().a) end)
    return ok and v or tostring(c)
end
M._colourSig = colourSig

-- ctx.entry -> { [key] = { widget, refs, regions } }, a few keys a card
-- (the size search and the padding pass alternate two widths).
local _wmemo = setmetatable({}, { __mode = "k" })
local MEMO_KEYS = 4

-- memoWidget(ctx, sig, build) -> build(ctx)'s widget, or the one it built
-- last time for this card (ctx.entry) at the same size, scale, clamp and
-- colours with the same sig (everything else the card shows: the caller's
-- content signature). Its tap regions are declared again on a hit. A card
-- with no entry (the picker's preview) always builds.
function M.memoWidget(ctx, sig, build)
    local owner = ctx and ctx.entry
    if type(owner) ~= "table" then return build(ctx) end
    local Kit = require("lib/bookshelf_module_kit")
    local key = table.concat({ tostring(sig), tostring(ctx.width), tostring(ctx.height),
        tostring(ctx.max_height), tostring(ctx.scale), tostring(ctx.clamp), tostring(ctx.shape),
        tostring(ctx.surface), colourSig(Kit.COLOR_PRIMARY), colourSig(Kit.COLOR_MUTED),
        colourSig(Kit.CARD_BG) }, "|")
    local held = _wmemo[owner]
    if not held then held = {} _wmemo[owner] = held end
    local e = held[key]
    if e then
        e.refs = e.refs + 1
        if ctx.set_tap_regions and e.regions then ctx.set_tap_regions(e.regions) end
        return e.widget
    end
    local regions
    local real_set = ctx.set_tap_regions
    if real_set then
        ctx.set_tap_regions = function(r) regions = r return real_set(r) end
    end
    local ok, w = pcall(build, ctx)
    ctx.set_tap_regions = real_set
    if not ok then error(w, 0) end
    if type(w) ~= "table" then return w end
    local ne = { widget = w, refs = 1, regions = regions }
    local real_free = w.free
    w.free = function(self, ...)
        ne.refs = ne.refs - 1
        if ne.refs > 0 then return end
        if held[key] == ne then held[key] = nil end
        if real_free then return real_free(self, ...) end
    end
    -- Room for a few: one dropped from here stays with whoever holds it,
    -- freed by them.
    local n = 0
    for _k in pairs(held) do n = n + 1 end
    if n >= MEMO_KEYS then
        for k in pairs(held) do held[k] = nil break end
    end
    held[key] = ne
    return w
end

-- Tests.
function M._reset()
    _cards = setmetatable({}, { __mode = "k" })
    _owners = setmetatable({}, { __mode = "kv" })
    _installed, _poke_pending = false, false
    _wmemo = setmetatable({}, { __mode = "k" })
end

return M
