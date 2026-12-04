--[[
Micro-module: Continue reading, for MangaDex.

The chapter or volume of a MangaDex title read most recently, how far in, and
the one after it, a tap away. Everything is read from this device: KOReader's
reading history, the book's sidecar, the download index and the chapter list
the shelves hold. Nothing here asks the network for anything; the one path
that can (a next chapter that is not on the device) opens the existing
"not on this device yet" dialog, and a download starts only if the reader
picks it there.

The model is rebuilt only when the history, the content setting or the
MangaDex store changes, and the sidecar is read once per history signature,
so a repaint costs table reads. See lib/bookshelf_mangadex_modules for the
off and empty cards and the watcher that redraws the card when what it shows
changes.
]]
local _ = require("lib/bookshelf_i18n").gettext
local C_ = require("lib/bookshelf_i18n").pgettext
local T = require("ffi/util").template

local HISTORY_SCAN = 50   -- newest history entries looked through

local function Shared() return require("lib/bookshelf_mangadex_modules") end
local function Kit() return require("lib/bookshelf_module_kit") end
local function Src() return require("lib/bookshelf_mangadex_source") end
local function Store() return require("lib/bookshelf_mangadex_store") end

-- history() gives KOReader's reading history, newest first. Not reloaded from
-- disk here: KOReader keeps it current as books open and close, and a stat
-- has no place on a paint.
local function history()
    local ok, ReadHistory = pcall(require, "readhistory")
    if not ok or not ReadHistory then return {} end
    return ReadHistory.hist or {}
end

-- histSig(hist) gives changes when the newest entry does (another book, or the
-- same one read again: its time moves).
local function histSig(hist)
    local first = hist and hist[1]
    return table.concat({ hist and #hist or 0, first and first.file or "", first and first.time or 0 }, "|")
end

-- pick(hist) gives the newest MangaDex book in the history within the content
-- setting: { kind = "chapter" | "volume", path, manga, entry, chapter_id |
-- volume }, or nil.
local function pick(hist)
    local St, S, Sh = Store(), Src(), Shared()
    for i = 1, math.min(#(hist or {}), HISTORY_SCAN) do
        local entry = hist[i]
        local file = type(entry) == "table" and entry.file
        if type(file) == "string" then
            local id, d = St.downloadByPath(file)
            local kind, vol
            if id and d then
                kind = "chapter"
            else
                local key, v = St.volumeByPath(file)
                if key and v then kind, d, vol = "volume", v, v.volume end
            end
            if kind then
                local manga = S.mangaOf(d.manga_id)
                if manga and Sh.ratingOk(manga) then
                    local p = { kind = kind, path = file, manga = manga, entry = entry, dl = d }
                    if kind == "chapter" then p.chapter_id = id else p.volume = vol end
                    return p
                end
            end
        end
    end
    return nil
end

-- progress(path[, hist]) gives pct (0..1) or nil, finished. KOReader's sidecar,
-- read once per history signature and book.
local _progress = { key = nil, pct = nil, finished = false }
local function progress(path, hist)
    local key = histSig(hist or history()) .. "|" .. tostring(path)
    if _progress.key == key then return _progress.pct, _progress.finished end
    local pct, finished
    pcall(function()
        local DocSettings = require("docsettings")
        local ds = DocSettings:open(path)
        local p = ds:readSetting("percent_finished")
        local summary = ds:readSetting("summary")
        if type(p) == "number" then pct = math.max(0, math.min(1, p)) end
        finished = (type(summary) == "table" and summary.status == "complete")
            or (pct ~= nil and pct >= 0.99) or false
    end)
    _progress = { key = key, pct = pct, finished = finished or false }
    return pct, finished or false
end

-- labelOf(pick) gives "Chapter 12: The Rooftop" or "Volume 3".
local function labelOf(p)
    if p.kind == "volume" then return T(_("Volume %1"), tostring(p.volume)) end
    return Src().chapterLabel({ chapter = p.dl.chapter, title = p.dl.title })
end

-- nextOf(pick) gives { label, on_device, path, book } (the one after it),
-- { caught_up = true, completed = bool } (nothing later), or nil (the title's
-- chapter list is not held here, or lacks this one: nothing to say).
local function nextOf(p)
    if not p then return nil end
    local S, St = Src(), Store()
    local held = St.chaptersOf(p.manga.id)
    if not held then return nil end
    local completed = p.manga.status == "completed"
    if p.kind == "volume" then
        local A = require("lib/bookshelf_mangadex_api")
        local vols = A.byVolume(held.chapters)
        for i, v in ipairs(vols) do
            if v.volume == p.volume then
                local nv = vols[i + 1]
                if not nv then return { caught_up = true, completed = completed } end
                local dl = St.volumeDownload(p.manga.id, nv.volume)
                return { label = T(_("Volume %1"), tostring(nv.volume)),
                         kind = "volume", num = nv.volume,
                         on_device = dl ~= nil, path = dl and dl.path or nil,
                         book = S.volumeRecord(p.manga, nv, nil, nil) }
            end
        end
        return nil
    end
    local seen = false
    for _i, ch in ipairs(held.chapters or {}) do
        if ch.id == p.chapter_id then seen = true break end
    end
    if not seen then return nil end
    local nxt = S.nextChapters(p.manga.id, p.chapter_id, 1)[1]
    if not nxt then return { caught_up = true, completed = completed } end
    local dl = St.download(nxt.id)
    return { label = S.chapterLabel(nxt), kind = "chapter", num = nxt.chapter, title = nxt.title,
             on_device = dl ~= nil, path = dl and dl.path or nil,
             book = S.chapterRecord(nxt, p.manga, nil, nil) }
end

-- coverRecord(pick) gives the book record the cover is drawn from: the file's
-- own, else the title's.
local function coverRecord(p)
    local ok, Repo = pcall(require, "lib/bookshelf_book_repository")
    if ok and Repo and Repo.buildBookMeta then
        local okr, rec = pcall(Repo.buildBookMeta, p.path, { want_cover = false })
        if okr and rec then return rec end
    end
    return Shared().titleRecord(p.manga)
end

-- contentSig(model) gives a string of what the card shows: equal when a repaint
-- would draw the same thing.
local function contentSig(m)
    if not m.pick then return "none" end
    local n = m.next
    return table.concat({
        m.pick.path, m.title, m.label,
        m.pct and string.format("%.3f", m.pct) or "-", tostring(m.finished),
        n and (n.caught_up and ("caught:" .. tostring(n.completed))
            or (n.label .. "|" .. tostring(n.on_device))) or "-",
    }, "\n")
end

-- model(hist) gives the whole card: { pick, title, label, pct, finished, next,
-- record, sig }. Memoised on the history, the content setting, the download
-- index and the chapter lists held, so a paint does not rebuild it.
local _model = { key = nil, m = nil }
local function model(hist)
    hist = hist or history()
    local S, St = Src(), Store()
    -- The download index and the chapter lists, not every store change: a
    -- cover landing does not rebuild the card.
    local key = table.concat({ histSig(hist), St.dl_gen or 0, St.ch_gen or 0, St.mg_gen or 0,
        tostring(S.opts().rating) }, "|")
    if _model.key == key then return _model.m end
    local m = { pick = pick(hist) }
    if m.pick then
        local p = m.pick
        m.title, m.label = p.manga.title or "", labelOf(p)
        m.kind = p.kind
        if p.kind == "volume" then m.num = p.volume
        else m.num, m.ch_title = p.dl.chapter, p.dl.title end
        m.pct, m.finished = progress(p.path, hist)
        if p.chapter_id and St.finishedHere(p.chapter_id) then m.finished = true end
        m.next = nextOf(p)
        -- The cover record is a metadata read: kept for as long as the same
        -- book is at the top.
        local rkey = p.path
        if _model.record_key == rkey then m.record = _model.record
        else
            m.record = coverRecord(p)
            _model.record_key, _model.record = rkey, m.record
        end
    end
    m.sig = contentSig(m)
    _model = { key = key, m = m, record_key = _model.record_key, record = _model.record }
    return m
end

-- A made-up card for the Add picker when there is nothing read yet.
local function sample()
    return {
        sample = true,
        title = C_("sample manga", "Title"), label = T(_("Chapter %1"), 12),
        kind = "chapter", num = "12",
        pct = 0.45, finished = false,
        next = { label = T(_("Chapter %1"), 13), kind = "chapter", num = "13", on_device = true },
        record = { id = "sample", title = C_("sample manga", "Title"),
                   display_title = C_("sample manga", "Title"),
                   has_cover = false,
                   cover_text = { title = T(_("Chapter %1"), 12), tint = true } },
    }
end

-- nextLine(next) gives the "Next" line's text, or nil.
local function nextLine(n)
    if not n then return nil end
    if n.caught_up then
        return n.completed and _("Caught up, series completed") or _("Caught up")
    end
    if n.on_device then return T(_("Next: %1"), n.label) end
    return T(_("Next: %1, tap to download"), n.label)
end

-- Opening ------------------------------------------------------------------

local function resume(ctx, m)
    if ctx.open_book and m.pick then ctx.open_book(m.pick.path) end
end

local function openNext(ctx, m)
    local n = m.next
    if not (n and n.book) then return end
    -- On the device it gives the path (a chapter inside a volume first moves
    -- the volume to its page); not yet, it asks, and any network starts only
    -- if the reader picks Download.
    local p = Src().open(n.book, { open = ctx.open_book })
    if type(p) == "string" and ctx.open_book then ctx.open_book(p) end
end

-- Drawing ------------------------------------------------------------------

-- nextText(next) gives the next line with the chapter set short ("Next: CH. 13
-- After the Rain"), or nil.
local function nextText(n)
    if not n then return nil end
    if n.caught_up or not n.num then return nextLine(n) end
    local Style = require("lib/bookshelf_mangadex_style")
    local short = Style.chapterTag(n.kind, n.num)
    if n.title and n.title ~= "" then short = short .. " " .. n.title end
    return nextLine({ label = short, on_device = n.on_device })
end

local function draw(ctx, m)
    local Style = require("lib/bookshelf_mangadex_style")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local n = m.next
    -- The bubble: the next chapter, the one action, its words cut to fit.
    local action
    if n and n.book and n.num then
        local tag = Style.chapterTag(n.kind, n.num)
        local long = nextText(n)
        action = { id = "next", texts = { long, nextLine({ label = tag, on_device = n.on_device }),
            n.on_device and T(_("Next: %1"), tag) or tag } }
    elseif n and n.book then
        action = { id = "next", texts = { nextLine(n) } }
    end
    local widget, regions = Style.layout(ctx, {
        caption = _("Continue reading"),
        cover = { record = m.record, id = "book", share = 0.6 },
        body_id = "book",
        action = action,
        parts = function(tw, scale)
            local sp = Style.space(scale)
            local list = { { w = Style.text{ role = "title", text = m.title, width = tw, lines = 3,
                scale = scale } } }
            if m.num then
                -- The chapter's title beside its number; a narrow column
                -- sets it on the lines under.
                local narrow = m.ch_title and m.ch_title ~= "" and tw < Kit().sc(scale)(280)
                list[#list + 1] = { gap = sp.xs, w = Style.chapterHead{ kind = m.kind, num = m.num,
                    title = (not narrow) and m.ch_title or nil, scale = scale, max_width = tw,
                    size = Style.TYPE.number[2], title_size = Style.TYPE.body[2] } }
                if narrow then
                    list[#list + 1] = { gap = 0, drop = 2, w = Style.text{ role = "body", text = m.ch_title,
                        width = tw, lines = 2, scale = scale } }
                end
            else
                list[#list + 1] = { gap = sp.xs, w = Style.text{ role = "body", text = m.label,
                    width = tw, scale = scale } }
            end
            local authors = m.pick and m.pick.manga and m.pick.manga.authors
            if type(authors) == "table" and #authors > 0 then
                list[#list + 1] = { drop = 3, w = Style.text{ role = "meta",
                    text = table.concat(authors, ", "), width = tw, scale = scale } }
            end
            -- Caught up: said where the bubble would be, as a fact.
            if n and n.caught_up then
                list[#list + 1] = { w = Style.text{ role = "meta", text = nextLine(n), width = tw,
                    scale = scale }, drop = 1 }
            end
            return list
        end,
        foot = function(tw, scale)
            local sp = Style.space(scale)
            local pct = m.finished and _("Finished")
                or (m.pct and string.format("%d%%", math.floor(m.pct * 100 + 0.5)) or nil)
            if not pct then return {} end
            local label = Style.text{ role = "meta", text = pct, scale = scale }
            local bar_w = math.max(Kit().sc(scale)(30), tw - label:getSize().w - sp.s)
            local bar = Style.toneBar{ width = bar_w, height = math.max(4, Kit().sc(scale)(8)),
                fraction = m.finished and 1 or (m.pct or 0), scale = scale }
            return { { drop = 1, w = HorizontalGroup:new{ align = "center", bar,
                HorizontalSpan:new{ width = sp.s }, label } } }
        end,
    })
    if ctx.set_tap_regions then ctx.set_tap_regions(regions) end
    return widget
end

return {
    key     = "mangadex_continue",   -- stable id stored in user menus; never change it
    -- On a spine shelf, among the books, it starts with no card border.
    shelf_border = false,
    title   = _("Continue reading"),
    summary = _("The manga you read last, and the next chapter. Works offline."),
    pack    = "MangaDex",
    min_w   = 2,
    tap_feedback = true,
    -- The card sets its own type size from the cell (Style.cardScale), so
    -- the MangaDex cards match each other side by side.
    self_sized = true,
    available = function() return Shared().enabled() end,

    render = function(ctx)
        local Sh = Shared()
        if not Sh.enabled() then return Sh.offCard(ctx) end
        local m = model()
        -- Redraw when what it shows changes (the first MangaDex book read, too).
        if not ctx.preview then
            Sh.watch(ctx.refresh, function() return model().sig end, ctx.entry)
        end
        if not m.pick then
            if ctx.preview then m = sample()
            else
                return (Sh.message(ctx, { tab = _("Continue reading"), title = _("No manga read yet"),
                    hint = _("Open a chapter from a MangaDex shelf and it shows here.") }))
            end
        end
        return draw(ctx, m)
    end,

    on_tap = function(ctx)
        local m = model()
        if not m.pick then return end
        local region = ctx.tapped_region
        if region == "next" then return openNext(ctx, m) end
        if region == "book" then return resume(ctx, m) end
        -- The whole card (or the centre key): pick up where it left off, or
        -- go on to the next when this one is finished.
        if m.finished and m.next and m.next.book then return openNext(ctx, m) end
        resume(ctx, m)
    end,

    _test = {
        pick = pick, progress = progress, nextOf = nextOf, model = model,
        nextLine = nextLine,
        reset = function() _progress = { key = nil }; _model = { key = nil } end,
    },
}
