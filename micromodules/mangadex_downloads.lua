--[[
Micro-module: Downloads, for MangaDex.

What is on the device from MangaDex (titles, and the chapters and volumes
of them, which the shelves count as books), the space it takes, whether
downloads are still running, and whether reading updates wait to go up to
MangaDex. Counts follow the content setting, as the Downloaded shelf does,
so the two agree.

Everything is local: the download index and the job queue. The one network
path is the sync bubble, on a tap, through Src.whenOnline (KOReader asks to
turn Wi-Fi on; that is the reader's call).

Sizes of books downloaded before sizes were kept are filled in here, a few
at a time, only while the card is drawn: a render that finds some schedules
one step of up to SIZE_BATCH local stats, and each step schedules the next
while the card is still watched, so the filling stops when the card is gone.
The size stays out of the card's signature until the last step, so the card
is redrawn once, at the end, not once a step. Until then the size reads "+"
and says it is counting.
]]
local _ = require("lib/bookshelf_i18n").gettext
local T = require("ffi/util").template

local SIZE_BATCH = 10      -- files stat'ed per step
local SIZE_STEP_S = 0.5    -- between steps
local RECENT_KEEP = 8      -- titles a tall card can list, newest download first

local function Shared() return require("lib/bookshelf_mangadex_modules") end
local function Src() return require("lib/bookshelf_mangadex_source") end
local function Store() return require("lib/bookshelf_mangadex_store") end
local function Jobs() return require("lib/bookshelf_mangadex_jobs") end
local function Account() return require("lib/bookshelf_mangadex_account") end

local DOWNLOADED = { list = "downloaded" }

-- Model ---------------------------------------------------------------------

-- size(bytes) gives "320 MB" or "1.4 GB".
local function size(bytes)
    local mb = (tonumber(bytes) or 0) / 2 ^ 20
    if mb >= 1000 then
        local gb = mb / 1024
        local s = string.format("%.1f", gb):gsub("%.0$", "")
        return T(_("%1 GB"), s)
    end
    return T(_("%1 MB"), math.floor(mb + 0.5))
end

local function count(t)
    local n = 0
    for _k in pairs(t or {}) do n = n + 1 end
    return n
end

-- model() gives { state = "off" | "empty" | "ok", books, titles, bytes,
-- unknown, queue, pending_sync, sig }. The titles and books are memoised on
-- the download index's generation and the content setting; the queue and the sync
-- count are read each time (a table length each).
local _counts = { key = nil }
local function model()
    local Sh = Shared()
    if not Sh.enabled() then
        return { state = "off", books = 0, titles = 0, bytes = 0, unknown = 0, queue = 0,
                 pending_sync = 0, recent = {}, sig = "off" }
    end
    local S, St = Src(), Store()
    -- The download index's own generation: covers landing, lists loading
    -- change nothing counted here.
    local key = table.concat({ St.dl_gen or 0, St.sz_gen or 0, St.mg_gen or 0, tostring(S.opts().rating) }, "|")
    if _counts.key ~= key then
        local books, titles, recent = 0, 0, {}
        for _i, g in ipairs(St.downloadedManga()) do
            if Sh.ratingOk(g.manga) then
                titles = titles + 1
                books = books + #(g.chapters or {}) + #(g.volumes or {})
                local at = 0
                for _j, e in ipairs(g.chapters or {}) do at = math.max(at, tonumber(e.at) or 0) end
                for _j, e in ipairs(g.volumes or {}) do at = math.max(at, tonumber(e.at) or 0) end
                recent[#recent + 1] = { manga = g.manga, chapters = #(g.chapters or {}),
                    volumes = #(g.volumes or {}), at = at }
            end
        end
        table.sort(recent, function(a, b)
            if a.at ~= b.at then return a.at > b.at end
            return (a.manga.title or "") < (b.manga.title or "")
        end)
        while #recent > RECENT_KEEP do table.remove(recent) end
        local bytes, unknown = St.downloadBytes()
        _counts = { key = key, books = books, titles = titles, bytes = bytes, unknown = unknown,
                    recent = recent }
    end
    local m = { books = _counts.books, titles = _counts.titles, bytes = _counts.bytes,
                unknown = _counts.unknown, recent = _counts.recent }
    m.queue = Jobs().pending("download") or 0
    m.pending_sync = 0
    if Account().signedIn() and S.syncOn() then
        local reads, starts = St.pendingSync()
        m.pending_sync = count(reads) + count(starts)
    end
    m.state = (m.books > 0 or m.queue > 0) and "ok" or "empty"
    local ids = {}
    for _i, r in ipairs(m.recent) do ids[#ids + 1] = tostring(r.manga.id) end
    -- Still counting: the size is left out, so each step redraws nothing.
    local size_sig = m.unknown > 0 and "counting" or tostring(m.bytes)
    m.sig = table.concat({ m.state, m.books, m.titles, size_sig, m.queue, m.pending_sync,
        table.concat(ids, ",") }, "|")
    return m
end

-- Sizes of older downloads ---------------------------------------------------

local _fill_pending = false
-- The card drawn last (its refresh), weakly: the steps go on while it is
-- watched.
local _fill_card = setmetatable({}, { __mode = "v" })

local scheduleFill

-- fillStep() -- read the sizes of up to SIZE_BATCH more books; more left
-- and the card still watched: the next step; none left: the card looks
-- again, once.
local function fillStep()
    _fill_pending = false
    local left = Store().fillSizes(SIZE_BATCH)
    if left > 0 then
        if Shared().watched(_fill_card.refresh) then scheduleFill({ unknown = left }) end
        return
    end
    _counts = { key = nil }
    Shared().poke()
end

-- scheduleFill(m) -- one step later, when sizes are missing and none is
-- waiting already.
scheduleFill = function(m)
    if _fill_pending or (m.unknown or 0) <= 0 then return end
    local ok, UIManager = pcall(require, "ui/uimanager")
    if not (ok and UIManager and UIManager.scheduleIn) then return end
    _fill_pending = true
    UIManager:scheduleIn(SIZE_STEP_S, fillStep)
end

-- A made-up card for the Add picker when nothing is downloaded.
local function sample()
    return { state = "ok", sample = true, books = 24, titles = 3, bytes = 320 * 2 ^ 20, unknown = 0,
             queue = 0, pending_sync = 0, recent = {} }
end

-- Drawing -------------------------------------------------------------------

local function booksWord(n) return n == 1 and _("book") or _("books") end

local function subText(m)
    local titles = m.titles == 1 and _("1 title") or T(_("%1 titles"), m.titles)
    local sz = size(m.bytes)
    if (m.unknown or 0) > 0 then sz = T(_("%1+, counting"), sz) end
    return T(_("%1, %2"), titles, sz)
end

-- syncText(n[, short]), queueText(n[, short]): the bubbles' words; short
-- for a bubble with no room for the long ones.
local function syncText(n, short)
    if short then return n == 1 and _("Send 1 update") or T(_("Send %1 updates"), n) end
    return n == 1 and _("Tap to send 1 reading update") or T(_("Tap to send %1 reading updates"), n)
end

local function queueText(n, short)
    if short then return T(_("%1 queued"), n) end
    return T(_("Downloading: %1 left"), n)
end

-- rowNote(r[, now]) gives a recent title's line: "3 chapters, 2 h ago".
local function rowNote(r, now)
    local parts = {}
    if r.chapters > 0 then
        parts[#parts + 1] = r.chapters == 1 and _("1 chapter") or T(_("%1 chapters"), r.chapters)
    end
    if r.volumes > 0 then
        parts[#parts + 1] = r.volumes == 1 and _("1 volume") or T(_("%1 volumes"), r.volumes)
    end
    local what = table.concat(parts, ", ")
    local ago = r.at > 0 and Shared().ago(r.at, now) or nil
    if ago and what ~= "" then return T(_("%1, %2"), what, ago) end
    return ago or what
end

local function draw(ctx, m)
    local Style = require("lib/bookshelf_mangadex_style")
    local now = os.time()
    local action
    if (m.pending_sync or 0) > 0 then
        action = { id = "sync", texts = { syncText(m.pending_sync), syncText(m.pending_sync, true) } }
    end
    local widget, regions = Style.layout(ctx, {
        caption = _("Manga downloads"),
        action = action,
        parts = function(tw, scale)
            local sp = Style.space(scale)
            local list = Style.figureParts({ value = m.books, unit = booksWord(m.books),
                note = subText(m), scale = scale }, tw)
            if (m.queue or 0) > 0 then
                list[#list + 1] = { gap = sp.xs, drop = 1, w = Style.text{ role = "meta",
                    text = queueText(m.queue), width = tw, scale = scale } }
            end
            return list
        end,
        -- The titles downloaded last, as many as fit, newest first.
        fill = function(tw, room, scale)
            local items = {}
            for _i, r in ipairs(m.recent or {}) do
                items[#items + 1] = { label = r.manga.title, meta = rowNote(r, now),
                    cover = Shared().titleRecord(r.manga), id = "m:" .. tostring(r.manga.id) }
            end
            if #items == 0 then return nil end
            local wd, regs = Style.list{ items = items, width = tw, room = room, scale = scale,
                thumbs = true, max = ctx.height and nil or 3 }
            return wd, regs
        end,
    })
    if ctx.set_tap_regions then ctx.set_tap_regions(regions) end
    return widget
end

-- Tapping -------------------------------------------------------------------

local function sync()
    local S = Src()
    S.whenOnline(function() S.syncNow(true) end)
    return true
end

-- A title's details, offline: what the download index holds of it.
local function openDetails(id)
    local St, S = Store(), Src()
    local manga = St.dl_manga[id] or St.manga[id]
    if not (manga and Shared().ratingOk(manga)) then return end
    return require("lib/bookshelf_mangadex_ui").folderDialog(S.mangaRecord(manga), nil)
end

local function openShelf(ctx)
    return Shared().openOrOffer(ctx, DOWNLOADED, _("Downloaded manga"))
end

return {
    key     = "mangadex_downloads",   -- stable id stored in user menus; never change it
    -- On a spine shelf, among the books, it starts with no card border.
    shelf_border = false,
    title   = _("Manga downloads"),
    summary = _("From your MangaDex downloads. Works offline."),
    pack    = "MangaDex",
    min_w   = 2,
    tap_feedback = true,
    self_sized = true,   -- its own type size from the cell (Style.cardScale)
    available = function() return Shared().enabled() end,

    -- Only the sync keeps the start menu open.
    keep_open = function(ctx) return ctx ~= nil and ctx.tapped_region == "sync" end,

    render = function(ctx)
        local Sh = Shared()
        local m = model()
        if m.state == "off" then return Sh.offCard(ctx) end
        if ctx.preview then
            if m.state ~= "ok" then m = sample() end
            return draw(ctx, m)
        end
        Sh.watch(ctx.refresh, function() return model().sig end, ctx.entry)
        _fill_card.refresh = ctx.refresh
        scheduleFill(m)
        if m.state == "empty" then
            if ctx.set_tap_regions then ctx.set_tap_regions({}) end
            return (Sh.message(ctx, { tab = _("Manga downloads"), title = _("No manga downloaded"),
                hint = _("Tap a chapter on a MangaDex shelf to download it.") }))
        end
        -- The same widget while nothing it shows has changed: the grid renders
        -- a card several times a pass. The key: what is counted, the store's
        -- generation (a cover landing), and the "22 h ago" notes as worded now.
        local now, notes = os.time(), {}
        for _i, r in ipairs(m.recent or {}) do notes[#notes + 1] = rowNote(r, now) end
        local sig = table.concat({ m.sig, tostring(m.bytes), tostring(Store().gen or 0),
            table.concat(notes, ";") }, "#")
        return Sh.memoWidget(ctx, sig, function(c) return draw(c, m) end)
    end,

    on_tap = function(ctx)
        if not Shared().enabled() then return end
        local region = ctx.tapped_region
        if region == "sync" then return sync() end
        if type(region) == "string" and region:sub(1, 2) == "m:" then return openDetails(region:sub(3)) end
        openShelf(ctx)
    end,

    _test = {
        model = model, size = size, fillStep = fillStep,
        reset = function() _counts = { key = nil }; _fill_pending = false end,
    },
}
