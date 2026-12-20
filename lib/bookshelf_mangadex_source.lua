--[[
bookshelf_mangadex_source.lua -- MangaDex shelves: titles from MangaDex, read
as chapters downloaded to the device.

A shelf source in fetch mode (lib/bookshelf_sources), registered by
lib/bookshelf_builtin_sources like any other plugin's source would be, and
only offered once the reader switches MangaDex on (Bookshelf > Online tools > MangaDex).

  shelf level     titles (folders standing as series)
  a title         its volumes (folders, as box sets on Spines) and the
                  chapters not yet in a volume; a title with one volume or
                  none is just its chapters
  a volume        its chapters
  a chapter       a book: mangadex://chapter/<id> until downloaded, then the
                  CBZ on the device, with KOReader's own progress

fetch() never waits on the network. It answers from what is held (memory,
then the disk cache, so a shelf still shows offline) and, when Wi-Fi is
already on, queues the missing piece in lib/bookshelf_mangadex_jobs; the
answer arrives through Sources.changed and the shelf redraws. Nothing here
turns Wi-Fi on: only something the reader asked for (a refresh, a download)
does, through NetworkMgr:runWhenOnline.

fetch() is asked on every redraw, so what it builds is kept until the data
behind it moves (Store.gen) and only sliced per call.
]]

local A = require("lib/bookshelf_mangadex_api")
local Store = require("lib/bookshelf_mangadex_store")
local Jobs = require("lib/bookshelf_mangadex_jobs")
local Account = require("lib/bookshelf_mangadex_account")

local function _(s) return require("lib/bookshelf_i18n").gettext(s) end
local function T(s, ...)
    local ok, util = pcall(require, "ffi/util")
    if ok and util.template then return util.template(s, ...) end
    local args = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
end

local M = {}

-- enqueue(lane, task) -- Jobs.enqueue, with the shared request budget's
-- file in place first: without it every child would pace itself alone,
-- and lanes running side by side could add up past MangaDex's limit.
local _pace_ready = false
local function enqueue(lane, task)
    if not _pace_ready then
        _pace_ready = true
        pcall(function()
            Store._mkdirs(Store.cacheDir())
            Jobs.pace_file = Store.cacheDir() .. "/pace.lock"
        end)
    end
    return Jobs.enqueue(lane, task)
end
M._enqueue = enqueue

M.ID = "mangadex"
M.PREFIX = "mangadex://"

M.PAGE = 30               -- titles per request on a catalogue list
M.MAX_PAGE = 100          -- the API's own cap on one request
M.SPINES_WANT = 90        -- titles a Spines shelf holds of a catalogue list
M.COVERS_PER_JOB = 4      -- a title's volume covers fetched per job
M.MEMBERS_CAP = 40        -- chapters a title's box set stands on at most
M.PROBE_FULL = 100        -- feed entries a Spines probe reads (uploads, not chapters)
M.TTL = { list = 3600, own = 900, chapters = 6 * 3600 }
M.RETRY_S = 60            -- a failed request is not tried again sooner
M.CHANGED_DELAY_S = 0.6   -- answers landing together redraw the shelf once
M.CHANGED_HOLD_S = 6      -- background answers redraw at least this often

-- ── Settings ──────────────────────────────────────────────────────────────

local function store() return require("lib/bookshelf_settings_store") end

function M.setting(key, default)
    local ok, v = pcall(function() return store().read("mangadex_" .. key) end)
    if not ok or v == nil then return default end
    return v
end
function M.saveSetting(key, value)
    pcall(function() store().save("mangadex_" .. key, value) end)
    Store.bump()
end

function M.enabled() return M.setting("enabled", false) == true end

-- Safe only unless the reader chooses more: the shelves are as likely to be
-- in a child's hands as anyone's.
M.DEFAULT_RATING = "safe"

-- A parent's content lock: a "content = safe" line in mangadex.txt in
-- Bookshelf's settings folder (lib/bookshelf_mangadex_txt):
--   content = safe
-- safe, suggestive, erotica or mature, as MangaDex's own preferences name
-- them (the API calls mature "pornographic"; that and "all" work too). It
-- decides what every MangaDex shelf may show, whatever the Content setting
-- says, and takes the Content row out of the menu. Anything it does not
-- recognise locks to safe: a typo must not open everything up. Read again
-- every few seconds, so a change needs no restart.
local LOCKS = { safe = "safe", suggestive = "suggestive", erotica = "erotica",
                pornographic = "all", mature = "all", all = "all" }
local _last_lock = false
function M.ratingLock()
    local v = require("lib/bookshelf_mangadex_txt").get().content
    local lock = nil
    if type(v) == "string" and v ~= "" then
        lock = LOCKS[(v:lower():gsub("%s", ""))] or "safe"
    end
    if lock ~= _last_lock then
        -- Changed under a running KOReader: built shelves are dropped.
        if _last_lock ~= false then Store.bump() end
        _last_lock = lock
    end
    return lock
end

function M.opts()
    return {
        lang = M.setting("lang", "en"),
        rating = M.ratingLock() or M.setting("rating", M.DEFAULT_RATING),
        no_long_strip = not M.setting("long_strip", false),
    }
end

-- downloadDir() -> where chapters are saved: the reader's choice, else a
-- "MangaDex" folder in KOReader's home folder.
function M.downloadDir()
    local dir = M.setting("dir")
    if type(dir) == "string" and dir ~= "" then return dir end
    local home
    pcall(function() home = require("lib/bookshelf_home_dir").get() end)
    return (home or require("datastorage"):getDataDir()) .. "/MangaDex"
end

-- ── Network ───────────────────────────────────────────────────────────────

local _online_at, _online = 0, false
-- online() -> Wi-Fi is on now (asked at most every few seconds: fetch runs
-- on every render). Never prompts.
function M.online()
    local t = os.time()
    if t - _online_at < 3 then return _online end
    _online_at = t
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not (ok and NetworkMgr and NetworkMgr.isConnected) then
        _online = true
    else
        local ok2, v = pcall(function() return NetworkMgr:isConnected() end)
        _online = ok2 and v and true or false
    end
    return _online
end

-- whenOnline(fn) -> fn now, or once the reader has turned Wi-Fi on.
function M.whenOnline(fn)
    _online_at = 0
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if ok and NetworkMgr and NetworkMgr.runWhenOnline then
        NetworkMgr:runWhenOnline(fn)
    else
        fn()
    end
end

-- changed(background) -- tell the shelf there is more to show. Answers
-- often land in runs (covers, probes, a batch of downloads): one redraw for
-- the run. A background answer (a list's later page, its covers, a probe:
-- nothing the reader is waiting on) waits while more of the shelf is still
-- loading, up to CHANGED_HOLD_S: each redraw rebuilds the whole shelf, which
-- on a PW5 took seconds a time while a long list came in page by page.
local _changed_pending, _held_since, _urgent = false, nil, false
local function fireChanged()
    _changed_pending, _held_since, _urgent = false, nil, false
    require("lib/bookshelf_sources").changed(M.ID)
end
local function stillLoading()
    return Jobs.pending("meta") + Jobs.pending("bg") + Jobs.pending("covers") > 0
end
local function settle()
    if not _urgent and _held_since and stillLoading()
            and os.time() - _held_since < M.CHANGED_HOLD_S then
        require("ui/uimanager"):scheduleIn(M.CHANGED_DELAY_S, settle)
        return
    end
    fireChanged()
end
function M._resetChanged() _changed_pending, _held_since, _urgent = false, nil, false end
function M.changed(background)
    if not background then _urgent = true
    elseif not _held_since then _held_since = os.time() end
    local UI = package.loaded["ui/uimanager"]
    if not (UI and UI.scheduleIn) then return fireChanged() end
    if _changed_pending then return end
    _changed_pending = true
    UI:scheduleIn(M.CHANGED_DELAY_S, settle)
end

-- notify(text, opts) -- a note to the reader, a toast. With opts.stay, a
-- message that wraps and stays until tapped instead, for what must be read
-- whole: a folder that could not be made, and why, which a toast (one
-- line, cut to the screen's width, gone in two seconds) would never show.
-- Only the caller asks for one, never the text itself: a chapter title or
-- a server's reply can hold a line break too, and MangaDex's data must not
-- decide what goes over the screen. The next such message replaces the
-- last, so a batch of downloads failing the same way leaves one to read,
-- not one per chapter. While a book is on screen, a stay note is a toast
-- of opts.brief, the caller's note without the folder and reason (the whole
-- text when there is none): a message over the page would take the
-- reader's next tap or page turn key, and a batch failing would put one up
-- every few seconds. What it leaves out is the caller's to log
-- (queueDownload logs every failed download's folder and reason).
local _long_note = nil

-- readerOpen() -> true while KOReader's reader has a book on screen. A
-- reader parked under the shelf (hot parking keeps its book open for a
-- while after the reader goes back to the shelf) does not count: the shelf
-- is in front. The park module is only asked when it is loaded.
local function readerOpen()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local reader = type(ReaderUI) == "table" and ReaderUI.instance
    if not (type(reader) == "table" and reader.document ~= nil) then return false end
    local Park = package.loaded["lib/bookshelf_reader_park"]
    return not (type(Park) == "table" and Park.isParked and Park.isParked())
end

local function notify(text, opts)
    if type(opts) == "table" and opts.stay and type(text) == "string" then
        if readerOpen() then
            if type(opts.brief) == "string" then text = opts.brief end
        else
            local shown = pcall(function()
                local UIManager = require("ui/uimanager")
                local InfoMessage = require("ui/widget/infomessage")
                if _long_note then UIManager:close(_long_note) end
                local msg
                msg = InfoMessage:new{ text = text, dismiss_callback = function()
                    if _long_note == msg then _long_note = nil end
                end }
                _long_note = msg
                UIManager:show(msg)
            end)
            if shown then return end
        end
    end
    local ok = pcall(function()
        local Notification = require("ui/widget/notification")
        require("ui/uimanager"):show(Notification:new{ text = text })
    end)
    if not ok then
        pcall(function()
            local InfoMessage = require("ui/widget/infomessage")
            require("ui/uimanager"):show(InfoMessage:new{ text = text, timeout = 3 })
        end)
    end
end
M.notify = notify

-- logWarn(...) -- a line in KOReader's log, which a report's crash.log
-- carries: for what a note on screen leaves out.
local function logWarn(...)
    local ok, logger = pcall(require, "logger")
    if ok and type(logger) == "table" and logger.warn then logger.warn("[bookshelf] mangadex:", ...) end
end

-- errorText(err, detail) -> what to tell the reader when a request failed.
-- detail is the worker's (reply.detail): for "no_dir", { dir, reason }, the
-- folder that could not be made and the system's reason, put on a line of
-- their own after the usual words.
function M.errorText(err, detail)
    if err == "offline" then return _("Could not reach MangaDex. Check the Wi-Fi connection.") end
    if err == "ratelimited" then return _("MangaDex asked us to slow down. Try again in a minute.") end
    if err == "auth" then return _("MangaDex did not accept the sign-in. Sign in again under Bookshelf > Online tools > MangaDex.") end
    if err == "forbidden" then return _("MangaDex refused the request. Try again later.") end
    if err == "not_found" then return _("MangaDex could not find that.") end
    if err == "no_pages" then return _("This chapter has no pages on MangaDex.") end
    if err == "format" then return _("This chapter's pages are in a format KOReader cannot show.") end
    if err == "no_dir" then
        local text = _("Could not create the download folder.")
        if type(detail) == "table" and type(detail.dir) == "string" and detail.dir ~= "" then
            text = text .. "\n" .. detail.dir
            if type(detail.reason) == "string" and detail.reason ~= "" then
                text = text .. ": " .. detail.reason
            end
        end
        return text
    end
    if err == "no_zip" then return _("This KOReader cannot write CBZ files. Please update KOReader.") end
    if err == "cancelled" then return _("Download stopped.") end
    return T(_("Something went wrong with MangaDex (%1). Try again later."), tostring(err or "?"))
end

-- A finished task may carry refreshed tokens (even when it failed after
-- refreshing them); a sign-in MangaDex no longer takes, even with the saved
-- password, signs out but keeps the details for signing in again.
local function afterAuth(err, reply)
    if type(reply) == "table" and reply.auth then Account.update(reply.auth) end
    if err == "auth" and Account.signedIn() then
        Account.dropTokens()
        M.changed()   -- the cards read as signed out now
    end
end

-- The sign-in a task carries is read when the task starts, not when it was
-- queued: another task may have refreshed the tokens meanwhile.
local function withAuth(args) args.auth = Account.auth() end

-- ── Keys ──────────────────────────────────────────────────────────────────

local function listNeedsAuth(source)
    local l = A.LISTS[source.list or ""]
    return l and l.auth or false
end

-- levelKey(source) -> one cache key per list and per setting that changes
-- what the list holds.
local function ids(list) return type(list) == "table" and table.concat(list, ",") or "" end

-- The shelf's sort and filters (A.filterKey) join the key only when set,
-- so a shelf without them keeps the cache it had.
function M.levelKey(source)
    local o = M.opts()
    local key = table.concat({
        tostring(source.list), tostring(source.query or source.list_id or source.status or source.of or ""),
        ids(source.tags), ids(source.exclude), tostring(source.author or ""), tostring(source.not_id or ""),
        o.lang, o.rating, o.no_long_strip and "1" or "0",
    }, "|")
    local f = A.filterKey(source)
    return f ~= "" and (key .. "|" .. f) or key
end

local function plain(source)
    return { kind = source.kind, list = source.list, query = source.query,
             list_id = source.list_id, status = source.status,
             tags = source.tags, exclude = source.exclude, author = source.author,
             not_id = source.not_id, sort = source.sort, pub_status = source.pub_status,
             demographic = source.demographic, year = source.year, origin = source.origin,
             of = source.of, related = source.related }
end

-- listLevel(source, drill) -> the source and drill to serve: a drill that
-- stands for a whole list of its own (drill.list_source: "More like this",
-- an author's titles) is served as that list, inside the shelf it was
-- opened from.
local function listLevel(source, drill)
    if type(drill) == "table" and type(drill.list_source) == "table" then
        -- A title opened from that list (stamped by viaList): the list's
        -- source, not the shelf's underneath. On the Downloaded shelf, the
        -- shelf's would show only the title's downloads ("Nothing
        -- downloaded yet" for a related title never fetched).
        if drill.manga then return drill.list_source, drill end
        return drill.list_source, nil
    end
    return source, drill
end

-- viaList(recs, list_source) -> recs whose drills carry the list they came
-- from, so a title opened from "Related", "More like this", an author or a
-- search is fetched as that list's, whatever shelf it was opened on. Copies:
-- the records are the list's memo.
local function viaList(recs, list_source)
    local out = {}
    for i, r in ipairs(recs) do
        if type(r) == "table" and type(r.drill) == "table" and r.drill.manga then
            local c, d = {}, {}
            for k, v in pairs(r) do c[k] = v end
            for k, v in pairs(r.drill) do d[k] = v end
            d.list_source = list_source
            c.drill = d
            out[i] = c
        else
            out[i] = r
        end
    end
    return out
end
M._viaList = viaList
M._listLevel = listLevel

local _failed = {}   -- key -> time of the last failure

local function recentlyFailed(key)
    return _failed[key] and os.time() - _failed[key] < M.RETRY_S
end

-- ── Requests ──────────────────────────────────────────────────────────────

local function queueCovers(list, key)
    if #list == 0 then return end
    enqueue("covers", {
        key = "covers:" .. key, kind = "covers", args = { list = list },
        on_done = function(res)
            if type(res) ~= "table" then return end
            local any = false
            for _i, c in ipairs(list) do
                if res[c.path] then
                    local lk = res[c.path]
                    if type(lk) == "table" then
                        pcall(function()
                            require("lib/bookshelf_spine_shelf").noteCoverLook(
                                c.path, lk[1], lk[2], lk[3], lk[4])
                        end)
                    end
                    Store.coverArrived(c.manga_id, c.file)
                    any = true
                end
            end
            -- A list's covers wait for the rest of the list; a title's
            -- volume covers show as each batch lands.
            if any then M.changed(not key:find("^manga:")) end
        end,
    })
end

local function coverJob(manga_id, file)
    return { url = A.coverUrl(manga_id, file, 512), path = Store.coverPath(manga_id, file),
             manga_id = manga_id, file = file }
end

local function coversFor(items)
    local list = {}
    for _i, m in ipairs(items) do
        if m.cover_file and not Store.coverIfHeld(m.id, m.cover_file) then
            list[#list + 1] = coverJob(m.id, m.cover_file)
        end
    end
    return list
end

-- requestList(source, offset, limit, cb) -- one page of a list.
function M.requestList(source, offset, limit, cb)
    local key = M.levelKey(source)
    local o = M.opts()
    local needs = listNeedsAuth(source)
    if needs and not Account.signedIn() then
        if cb then cb(nil, "auth") end
        return
    end
    limit = math.max(1, math.min(M.MAX_PAGE, limit))
    -- An MDList goes signed in when the reader is: a private list is only
    -- there for its owner. A public one loads either way.
    local signed = needs or (source.list == "mdlist" and Account.signedIn())
    enqueue("meta", {
        key = "list:" .. key .. ":" .. tostring(offset), kind = "list",
        args = { source = plain(source), offset = offset, limit = limit,
                 lang = o.lang, rating = o.rating, no_long_strip = o.no_long_strip },
        prepare = signed and withAuth or nil,
        on_done = function(res, err, reply)
            afterAuth(err, reply)
            if type(res) == "table" and type(res.items) == "table" then
                _failed[key] = nil
                Store.putLevel(key, res, offset > 0)
                queueCovers(coversFor(res.items), key .. ":" .. tostring(offset))
                -- The first page redraws at once; later ones join the run.
                M.changed(offset > 0)
            else
                _failed[key] = os.time()
            end
            if cb then cb(res, err) end
        end,
    })
end

-- requestManga(manga_id, cb, background) -- a title's chapters, volume
-- covers and (when signed in) read markers. background: behind what the
-- reader is waiting on (a shelf fetching ahead), not in front.
function M.requestManga(manga_id, cb, background)
    local o = M.opts()
    enqueue("meta", {
        key = "manga:" .. manga_id, kind = "manga", front = not background,
        args = { manga_id = manga_id, lang = o.lang },
        prepare = Account.signedIn() and withAuth or nil,
        on_done = function(res, err, reply)
            afterAuth(err, reply)
            if type(res) == "table" and type(res.chapters) == "table" then
                _failed["manga:" .. manga_id] = nil
                local c = Store.putChapters(manga_id, res)
                -- The probe brought up to date, so the box agrees with the
                -- title even where the chapters file is gone. Where the
                -- title starts stays what the shelf's probe said (buildList).
                Store.putProbe({ [manga_id] = M.probeFromChapters(c.chapters, res.uploads,
                    (Store.probeOf(manga_id) or {}).first) })
                if #c.chapters == 0 then
                    notify(_("Nothing to read here in this language. MangaDex only links to the publisher for this title (it is licensed), or it has no chapters yet."))
                end
                -- The covers of the volumes there are chapters of, in
                -- volume order, a few per job: each lands and shows as it
                -- comes, not after every volume MangaDex has art for.
                local list = {}
                local m = Store.manga[manga_id]
                if m then list = coversFor({ m }) end
                local vols = A.byVolume(c.chapters)
                for _i, v in ipairs(vols) do
                    local file = c.volume_covers and c.volume_covers[v.volume]
                    if file and not Store.coverIfHeld(manga_id, file) then list[#list + 1] = coverJob(manga_id, file) end
                end
                for i = 1, #list, M.COVERS_PER_JOB do
                    local part, files = {}, {}
                    for j = i, math.min(i + M.COVERS_PER_JOB - 1, #list) do
                        part[#part + 1] = list[j]
                        files[#files + 1] = list[j].file
                    end
                    -- Named by the covers it carries, so a re-open that
                    -- batches differently never reuses another job's key.
                    queueCovers(part, "manga:" .. manga_id .. ":" .. table.concat(files, ","))
                end
                M.changed(background)
            else
                _failed["manga:" .. manga_id] = os.time()
            end
            if cb then cb(res, err) end
        end,
    })
end

-- probeFromChapters(chapters, uploads, first) -> a probe's answer from a
-- title's whole chapter list: its first ones for the box, complete with the
-- count when they all fit, as a probe of the first chapters gives.
-- `uploads`: the feed's own total (what a quick probe compares against);
-- `first`: where the title starts, as the shelf's probe saw it.
function M.probeFromChapters(chapters, uploads, first)
    local Work = require("lib/bookshelf_mangadex_work")
    local keep = {}
    for i = 1, math.min(Work.PROBE_KEEP, #chapters) do keep[i] = Work.slim(chapters[i]) end
    local complete = #chapters <= Work.PROBE_KEEP
    -- No chapters means nothing was readable, whatever the feed counted. No
    -- `first` means no shelf probe has said where the title starts: the
    -- answer is stale on arrival, so the next shelf view asks.
    return { readable = #chapters == 0 and 0 or uploads or #chapters, first = first, chapters = keep,
             complete = complete, count = complete and #chapters or nil,
             stale = first == nil or nil }
end

-- requestProbe(ids, limit) -- for titles on a shelf: is there anything to
-- read here (limit 1), and on Spines their first chapters too (limit
-- PROBE_FULL), so they stand as box sets before they are opened.
function M.requestProbe(ids, limit)
    if #ids == 0 then return end
    table.sort(ids)
    enqueue("bg", {
        key = "probe:" .. tostring(limit) .. ":" .. Store.hash(table.concat(ids, ",")), kind = "probe",
        args = { ids = ids, lang = M.opts().lang, limit = limit },
        on_done = function(res)
            if type(res) ~= "table" then _failed.probe = os.time() return end
            if res._stopped then _failed.probe = os.time() end
            local any = false
            for _id, entry in pairs(res) do
                if type(entry) == "table" then any = true break end
            end
            if any then
                Store.putProbe(res)
                M.changed(true)
            end
        end,
    })
end

-- ── Records ───────────────────────────────────────────────────────────────

function M.chapterLabel(ch)
    if ch.chapter then
        if ch.title then return T(_("Chapter %1: %2"), ch.chapter, ch.title) end
        return T(_("Chapter %1"), ch.chapter)
    end
    return ch.title or _("Extra")
end

local function volumeLabel(v)
    return T(_("Volume %1"), v)
end

-- chapterSpan(chapters) -> "Chapters 113-152.5", "Chapter 113", or nil when
-- none has a number: which chapters a volume holds, numbered as MangaDex
-- gives them and ordered by value. Unnumbered extras count for nothing.
function M.chapterSpan(chapters)
    local lo, hi
    for _i, ch in ipairs(chapters or {}) do
        local n = ch.chapter and tonumber(tostring(ch.chapter):match("^%s*(%-?[%d%.]+)") or "")
        if n then
            if not lo or n < lo.n then lo = { n = n, s = tostring(ch.chapter) } end
            if not hi or n > hi.n then hi = { n = n, s = tostring(ch.chapter) } end
        end
    end
    if not lo then return nil end
    if lo.n == hi.n then return T(_("Chapter %1"), lo.s) end
    return T(_("Chapters %1-%2"), lo.s, hi.s)
end

-- withSpan(span, description) -> the volume's description: its chapter
-- span in brackets, then the title's blurb on the same line, so the blurb
-- keeps the room ("[Chapters 1-6] Just like how...").
local function withSpan(span, description)
    if not span then return description end
    if type(description) == "string" and description ~= "" then
        return "[" .. span .. "] " .. description
    end
    return span
end

-- spanned(span, description) -> the description as it should be: the span
-- in brackets at its head. One written the old way (the span on a line of
-- its own) is put in the new form; one already right is returned as it is.
-- nil when nothing needs doing.
local function spanned(span, description)
    local desc = type(description) == "string" and description or nil
    if not span then return nil end
    if not desc or desc == "" then return desc ~= span and span or nil end
    if desc == span or desc:sub(1, #span + 3) == "[" .. span .. "] " then return nil end
    local rest = desc:sub(1, #span) == span and desc:sub(#span + 1):match("^%s*\n%s*(.*)$")
    if rest and rest ~= "" then return withSpan(span, rest) end
    return withSpan(span, desc)
end

-- How its books are bound: manga volumes are paperbacks, so every record
-- says so (binding_hint, which a series' own binding still overrides).
M.BINDING = "paperback"

-- bookTitle(manga_title, label) -> a downloaded book's own title: the
-- manga's name, then the chapter's or volume's label. The top panel, book
-- details and KOReader's screens show it whole; a spine in the manga's own
-- run or box drops the name again (SpineShelf.shownTitle). The shape is
-- A.joinTitle's, which A.splitTitle takes apart.
function M.bookTitle(manga_title, label)
    return A.joinTitle(manga_title, label)
end

local function mangaOf(id)
    return Store.manga[id] or (Store.dl_manga and Store.dl_manga[id])
end
M.mangaOf = mangaOf

-- dress(rec, manga) -- what a title says about every book of it, on a
-- remote record: its tags as genres (the top panel's pills, a Genres
-- shelf's grouping), and MangaDex's readers' rating as community stars, out
-- of five (MangaDex rates out of ten).
local function dress(rec, manga)
    if not manga then return rec end
    rec.reads_rtl = A.readsRtl(manga)
    if type(manga.tags) == "table" and #manga.tags > 0 then rec.genres = manga.tags end
    local score = tonumber(manga.score)
    if score and score > 0 then rec.community_rating = math.floor(score * 5 + 0.5) / 10 end
    return rec
end
M._dress = dress

-- ── Tags (the genre picker's) ─────────────────────────────────────────────
-- MangaDex's tags, every group its own filter offers (genres, themes, format,
-- content): about eighty, nearly never changing. Kept on disk once fetched;
-- fetched when the tag picker is first opened. TAGS_V: a list kept before the
-- picker had every group (genres and themes only) is fetched again.
M.TAGS_V = 2
local _tags = nil
local function tagsFile() return Store.cacheDir() .. "/tags.lua" end

function M.tagList()
    if _tags then return _tags end
    local t = require("lib/bookshelf_mangadex_serial").readFile(tagsFile())
    if type(t) == "table" and t.v == M.TAGS_V and type(t.list) == "table" and #t.list > 0 then _tags = t.list end
    return _tags
end

function M.loadTags(cb)
    if M.tagList() then return cb(_tags) end
    M.whenOnline(function()
        enqueue("meta", {
            key = "tags", kind = "tags", args = {}, front = true,
            on_done = function(res)
                if type(res) == "table" and type(res.list) == "table" and #res.list > 0 then
                    _tags = res.list
                    pcall(function()
                        Store._mkdirs(Store.cacheDir())
                        require("lib/bookshelf_mangadex_serial").writeFile(tagsFile(), { list = res.list, v = M.TAGS_V })
                    end)
                end
                cb(_tags)
            end,
        })
    end)
end

-- ── The reader's MangaDex reading statuses ─────────────────────────────────
-- Every title they gave a status (one request, kept for STATUS_TTL): shown in
-- a title's details, and a Completed title counts as read through, even
-- where its chapters were never marked one by one.
--
-- Each answer is also kept on disk (statuses.lua in the cache), for the
-- Reading list module to show offline and after a restart. Only statuses()
-- reads that copy: statusOf, which the shelves' read state goes by, is this
-- session's answer alone, so a title Completed on MangaDex does not start
-- reading as read on the shelves from a copy that may be old.
M.STATUS_TTL = 600
local _statuses = { map = nil, at = 0, busy = false, cbs = {} }
local _saved_statuses = nil   -- { map, at } read from disk, false: none
-- Moved by dropStatuses (sign-in, sign-out, a status changed): an answer to
-- a request made before it is the old account's or out of date, and is let go.
local _statuses_gen = 0

local function statusesFile() return Store.cacheDir() .. "/statuses.lua" end

function M.statusOf(manga_id)
    return _statuses.map and _statuses.map[manga_id] or nil
end

-- statuses() -> map, at: this session's answer, else the one kept on disk;
-- nil when there is neither.
function M.statuses()
    if _statuses.map then return _statuses.map, _statuses.at end
    if _saved_statuses == nil then
        local t = require("lib/bookshelf_mangadex_serial").readFile(statusesFile())
        _saved_statuses = (type(t) == "table" and type(t.map) == "table" and tonumber(t.at)) and t or false
    end
    if _saved_statuses then return _saved_statuses.map, _saved_statuses.at end
    return nil
end

-- statusesAt() -> when the statuses held were fetched, or nil.
function M.statusesAt()
    local _m, at = M.statuses()
    return at
end

local function statusesAnswered(map, err)
    local cbs = _statuses.cbs
    _statuses.cbs = {}
    for _i, cb in ipairs(cbs) do pcall(cb, map, err) end
end

-- requestStatuses(force, cb) -- fetch them (when signed in, online, and
-- the ones held are older than STATUS_TTL or force). cb(map | nil, err),
-- optional, once there is an answer.
function M.requestStatuses(force, cb)
    if not Account.signedIn() then
        if cb then cb(nil, "auth") end
        return
    end
    if not force and _statuses.map and os.time() - _statuses.at < M.STATUS_TTL then
        if cb then cb(_statuses.map) end
        return
    end
    if cb then _statuses.cbs[#_statuses.cbs + 1] = cb end
    if _statuses.busy then return end
    if not M.online() then return statusesAnswered(nil, "offline") end
    _statuses.busy = true
    local gen = _statuses_gen
    enqueue("meta", {
        -- Keyed by generation: a request after a drop never joins one
        -- still running from before it.
        key = "statuses:" .. gen, kind = "statuses", args = {}, prepare = withAuth,
        on_done = function(res, err, reply)
            afterAuth(err, reply)
            if gen ~= _statuses_gen then return end
            _statuses.busy = false
            if type(res) == "table" and type(res.map) == "table" then
                _statuses.map, _statuses.at = res.map, os.time()
                _saved_statuses = nil
                pcall(function()
                    Store._mkdirs(Store.cacheDir())
                    require("lib/bookshelf_mangadex_serial").writeFile(statusesFile(),
                        { map = res.map, at = _statuses.at })
                end)
                Store.bump()
                M.changed()
                statusesAnswered(res.map)
            else
                statusesAnswered(nil, err or "failed")
            end
        end,
    })
end

local function dropStatuses()
    _statuses_gen = _statuses_gen + 1
    _statuses.map, _statuses.at = nil, 0
    _statuses.busy = false   -- the request in flight no longer counts
    _saved_statuses = false
    os.remove(statusesFile())
    -- Callers waiting: answered by the next request when still signed in
    -- (a status change asks again at once), else told now.
    if not Account.signedIn() then statusesAnswered(nil, "auth") end
end

-- A title marked Completed: every chapter read, whatever the markers say.
local READ_ALL = setmetatable({}, { __index = function() return true end })
local function readFor(manga_id, read)
    if manga_id and M.statusOf(manga_id) == "completed" then return READ_ALL end
    return read
end
M._readFor = readFor

-- isRead(read, id) -> read on MangaDex (signed in), or finished here.
local function isRead(read, id)
    return (read and read[id]) or Store.finishedHere(id)
end

-- countRead(chapters, read) -> how many of them isRead. With no marks and
-- nothing finished here that is 0, found without a lookup per chapter: a
-- whole shelf of boxes counts every chapter of every title (PW5, a Popular
-- shelf: 7,403 lookups a build). An empty marks table is no marks; READ_ALL
-- is empty too but answers through its metatable, so it never counts as one.
local function countRead(chapters, read)
    if read ~= nil and next(read) == nil and getmetatable(read) == nil then read = nil end
    if read == nil and not Store.anyFinishedHere() then return 0 end
    local n = 0
    for _i, ch in ipairs(chapters or {}) do
        if isRead(read, ch.id) then n = n + 1 end
    end
    return n
end

-- chapterRecord(ch, manga, cover, read) -> the book a chapter is on the
-- shelf. `cover`: its volume's MangaDex cover (or the title's), which its
-- Ch. badge tells from the volume's own. With none at all, a made cover of
-- its number and name (cover_text); a downloaded one then shows its file's.
function M.chapterRecord(ch, manga, cover, read)
    read = readFor(manga and manga.id or ch.manga_id, read)
    local dl = Store.download(ch.id)
    local label = M.chapterLabel(ch)
    local authors = manga and manga.authors or {}
    -- Titled as its download is (bookTitle): the top panel and book details
    -- say which manga; a spine inside the title drops the name again.
    local title = M.bookTitle(manga and manga.title, label)
    local rec = {
        binding_hint = M.BINDING,
        filepath = dl and dl.path or (M.PREFIX .. "chapter/" .. ch.id),
        title = title, display_title = title,
        authors = authors, author = authors[1],
        series_name = manga and manga.title or nil,
        series = manga and manga.title or nil,
        series_num = ch.chapter,
        series_index = tonumber(ch.chapter or ""),
        page_count = (ch.pages or 0) > 0 and ch.pages or nil,
        format = "CBZ",
        -- The title's own blurb, for the top panel's preview of a chapter.
        description = manga and manga.description or nil,
        md_chapter = ch.id, md_manga = manga and manga.id or ch.manga_id,
        md_volume = ch.volume,
        -- A look set by hand keeps its key when the chapter downloads and
        -- its path becomes a file's (SpineShelf.poseKey).
        pose_key = M.PREFIX .. "chapter/" .. ch.id,
    }
    if cover then
        rec.cover_image_path, rec.has_cover = cover, true
    elseif dl then
        rec.has_cover = true
    else
        rec.has_cover = false
        local Badge = require("lib/bookshelf_series_badge")
        local mtitle = manga and manga.title ~= "" and manga.title or nil
        rec.cover_text = ch.chapter
            and { title = Badge.label("chapter", ch.chapter), subtitle = ch.title or mtitle, tint = true }
            or { title = label, subtitle = mtitle, tint = true }
    end
    if dl then
        -- On the device: KOReader's own progress counts, read from its
        -- sidecar as for any book, and its own page count (ours would only
        -- cover the "downloaded" tick with a page pill).
        rec.downloaded = true
        rec.page_count = nil
        if manga then rec.reads_rtl = A.readsRtl(manga) end
    else
        dress(rec, manga)
        -- On its way (queued or coming down): its cloud says so.
        rec.downloading = Jobs.busy(M.jobKey(rec)) or nil
        local done = isRead(read, ch.id) and true or false
        rec.status = done and "finished" or "unread"
        rec.read_status = rec.status
        rec.book_pct = done and 1 or 0
        rec.percent_finished = rec.book_pct
    end
    return rec
end

-- volumeRecord(manga, vol, cover, read) -> the book a whole volume is: one
-- book of its chapters, downloaded as one CBZ (downloadVolume). vol is
-- { volume, chapters }.
function M.volumeRecord(manga, vol, cover, read)
    read = readFor(manga.id, read)
    local dl = Store.volumeDownload(manga.id, vol.volume)
    local label = M.bookTitle(manga.title, volumeLabel(vol.volume))
    local authors = manga.authors or {}
    local pages = 0
    for _i, ch in ipairs(vol.chapters or {}) do
        pages = pages + (tonumber(ch.pages) or 0)
    end
    local nread = countRead(vol.chapters, read)
    local rec = {
        binding_hint = M.BINDING,
        filepath = dl and dl.path or (M.PREFIX .. "volume/" .. manga.id .. "/" .. vol.volume .. "/book"),
        pose_key = M.PREFIX .. "volume/" .. manga.id .. "/" .. vol.volume .. "/book",
        title = label, display_title = label,
        authors = authors, author = authors[1],
        series_name = manga.title, series = manga.title,
        series_num = vol.volume, series_index = tonumber(vol.volume),
        page_count = pages > 0 and pages or nil,
        format = "CBZ",
        -- Which chapters it holds, above the blurb: the top panel and book
        -- details show it with no line of their own.
        description = withSpan(M.chapterSpan(vol.chapters), manga.description),
        md_volume_book = true, md_manga = manga.id, md_volume = vol.volume,
        md_chapters = #(vol.chapters or {}),
    }
    if cover then
        rec.cover_image_path, rec.has_cover = cover, true
    elseif not dl then
        -- No cover of its own yet: a made one of its number and the title's
        -- name, as a remote chapter has (never another volume's art).
        rec.has_cover = false
        rec.cover_text = { title = require("lib/bookshelf_series_badge").label("volume", vol.volume),
                           subtitle = manga.title ~= "" and manga.title or nil, tint = true }
    end
    if dl then
        rec.downloaded = true
        rec.page_count = nil
        rec.reads_rtl = A.readsRtl(manga)
    else
        dress(rec, manga)
        rec.downloading = Jobs.busy(M.jobKey(rec)) or nil
        local n = #(vol.chapters or {})
        local status = (n > 0 and nread >= n) and "finished" or (nread > 0 and "reading" or "unread")
        rec.status, rec.read_status = status, status
        rec.book_pct = n > 0 and nread / n or 0
        rec.percent_finished = rec.book_pct
    end
    return rec
end

local function coverForChapter(manga, vol_covers, ch)
    if not manga then return nil end
    local file = ch.volume and vol_covers and vol_covers[ch.volume]
    return (file and Store.coverIfHeld(manga.id, file)) or Store.coverIfHeld(manga.id, manga.cover_file)
end

-- volumeCover(manga, c, volume, own) -> the volume's own cover if held, else
-- the title's. `own`: the volume's own or none, for a volume standing as a
-- book of its own (a title's level), where the title's cover is another
-- volume's art (MangaDex's latest); it then wears a made cover until its own
-- lands.
function M.volumeCover(manga, c, volume, own)
    local file = c and c.volume_covers and c.volume_covers[volume]
    local held = file and Store.coverIfHeld(manga.id, file)
    if held or own then return held or nil end
    return Store.coverIfHeld(manga.id, manga.cover_file)
end

-- finishedIn(chapters, read) -> how many of a title's chapters are read,
-- counted over all of them (a box set stands on only its first ones).
local function finishedIn(chapters, read)
    return countRead(chapters, read)
end

-- volumeLevel(manga, chapters, vol_covers, coverOf, read, cap) ->
-- what opening a title shows with volumes as books: its volumes, then the
-- chapters no volume holds yet; how many there are in all, and how many are
-- read. The one count a title's box and its drill both give.
-- coverOf(volume) -> a volume's cover; `cap`: records built at most.
local function volumeLevel(manga, chapters, vol_covers, coverOf, read, cap)
    local vols, loose = A.byVolume(chapters)
    local out, done = {}, 0
    local cread = readFor(manga.id, read)
    for _i, v in ipairs(vols) do
        if not cap or #out < cap then
            out[#out + 1] = M.volumeRecord(manga, v, coverOf(v.volume), read)
        end
        local n = countRead(v.chapters, cread)
        if #v.chapters > 0 and n >= #v.chapters then done = done + 1 end
    end
    for _i, ch in ipairs(loose) do
        if not cap or #out < cap then
            out[#out + 1] = M.chapterRecord(ch, manga, coverForChapter(manga, vol_covers, ch), read)
        end
    end
    done = done + countRead(loose, cread)
    return out, #vols + #loose, done
end

-- members(manga) -> chapter records for a title's box set, its chapter
-- count and how many are read; nil while nothing is known, or when there
-- are fewer than two: a box of one stands as that one book (Bookshelf's
-- rule for a series), and a catalogue's title would then show as a bare
-- "Chapter 5" and open straight into a download. It stays a title.
local function members(manga)
    local out, count, finished = M._members(manga)
    if out and #out < 2 then return nil end
    return out, count, finished
end
function M._members(manga)
    local c = Store.chapters[manga.id] or Store.chaptersOf(manga.id)
    local out = {}
    if c then
        if M.volumeBooks() then
            -- The box holds what opening it shows: volumes, then the loose
            -- chapters.
            return volumeLevel(manga, c.chapters, c.volume_covers,
                function(v) return M.volumeCover(manga, c, v) end, c.read, M.MEMBERS_CAP)
        end
        for _i, ch in ipairs(c.chapters) do
            if #out >= M.MEMBERS_CAP then break end
            out[#out + 1] = M.chapterRecord(ch, manga, coverForChapter(manga, c.volume_covers, ch), c.read)
        end
        return out, #c.chapters, finishedIn(c.chapters, readFor(manga.id, c.read))
    end
    local p = Store.probeOf(manga.id)
    if p and p.chapters and #p.chapters > 0 then
        local cover = Store.coverIfHeld(manga.id, manga.cover_file)
        if M.volumeBooks() then
            -- Grouped as opening the title will show them. Counted only when
            -- the probe saw every chapter: else how many volumes there are is
            -- not known until the title is opened (false: the box says no
            -- count, rather than a wrong one).
            local recs, count, done = volumeLevel(manga, p.chapters, nil,
                function() return cover end, nil, M.MEMBERS_CAP)
            if p.complete then return recs, count, done end
            return recs, false, done
        end
        for _i, ch in ipairs(p.chapters) do
            if #out >= M.MEMBERS_CAP then break end
            out[#out + 1] = M.chapterRecord(ch, manga, cover, nil)
        end
        -- p.readable counts uploads, a few more than chapters where groups
        -- overlap: near enough for a box's label until the title is opened.
        return out, p.count or p.readable, finishedIn(p.chapters, nil)
    end
    return nil
end

-- mangaRecord(manga, books, count, finished) -> the folder a title is.
-- count false: not known yet (count_unknown; its box prints no count).
function M.mangaRecord(manga, books, count, finished)
    local cover = Store.coverIfHeld(manga.id, manga.cover_file)
    local rec = {
        binding_hint = M.BINDING,
        is_folder = true, series = true,
        id = "m:" .. manga.id,
        filepath = M.PREFIX .. "manga/" .. manga.id,
        title = manga.title, display_title = manga.title, label = manga.title,
        authors = manga.authors, author = manga.authors and manga.authors[1] or nil,
        md_manga = manga.id,
        drill = { label = manga.title, manga = manga.id },
        -- On "New for you": how many chapters are new since read.
        new_chapters = manga.new_chapters,
    }
    dress(rec, manga)
    -- Something of it on the device: the cover's downloaded mark.
    if Store.hasDownloads(manga.id) then rec.downloaded = true end
    if cover then rec.cover_image_path, rec.has_cover = cover, true end
    if books and #books > 0 then
        rec.books = books
        rec.book_count = count or #books
        if count == false then rec.count_unknown = true end
        rec.finished_count = finished
    end
    return rec
end

-- titleOrOnlyBook(rec) -> rec, or the one book a title holds, all told: it
-- stands on the shelf as that book and is one, selected by a tap and opened
-- by the next, its hold menu the book's. A title of one volume stood as one
-- cover and opened, like a folder, onto a level with that one book in it
-- (maintainer, PW5).
local function titleOrOnlyBook(rec)
    local only = type(rec.books) == "table" and #rec.books == 1
        and rec.book_count == 1 and not rec.count_unknown and rec.books[1]
    if only and not only.is_folder and not only.books and not only.md_skeleton then
        return only
    end
    return rec
end
M._titleOrOnlyBook = titleOrOnlyBook

-- onlyBook(manga) -> the one book a title holds, all told (its count
-- known and 1), or nil. members() leaves a title of fewer than two books
-- with none, so this asks _members itself.
local function onlyBook(manga)
    local out, count = M._members(manga)
    if not (out and #out == 1 and count == 1) then return nil end
    local probe = { books = out, book_count = 1 }
    local one = titleOrOnlyBook(probe)
    return one ~= probe and one or nil
end

-- skeletons(n) -> stand-in books for a level on its way: the shelf keeps
-- its planks and its shape, the books blank (skeleton = true: drawn plain,
-- not opened), and the footer says it is loading (empty's loading flag).
M.SKELETONS = 12
local function skeletons(n)
    local out = {}
    for i = 1, n do
        out[i] = { filepath = M.PREFIX .. "loading/" .. i, title = "", display_title = "",
                   skeleton = true, md_skeleton = true }
    end
    return out
end
M._skeletons = skeletons

local function slice(list, offset, limit)
    local out = {}
    for i = offset + 1, math.min(offset + limit, #list) do out[#out + 1] = list[i] end
    return out
end

-- ── The built-records memo ────────────────────────────────────────────────
--
-- One entry per level asked for (a list, a title, a volume; whole or paged),
-- valid while Store.gen and the settings it read stand. A redraw, a page
-- turn, the covers view's whole-level call for series boxes: all slices of
-- the same build.
local _memo = {}
local MEMO_KEEP = 16
local _memo_tick = 0

local function memoGet(key)
    local e = _memo[key]
    if e and e.gen == Store.gen then
        _memo_tick = _memo_tick + 1
        e.used = _memo_tick
        return e
    end
    return nil
end

local function memoPut(key, entry)
    _memo_tick = _memo_tick + 1
    entry.gen, entry.used = Store.gen, _memo_tick
    _memo[key] = entry
    local keys = {}
    for k in pairs(_memo) do keys[#keys + 1] = k end
    if #keys > MEMO_KEEP then
        table.sort(keys, function(a, b) return _memo[a].used > _memo[b].used end)
        for i = MEMO_KEEP + 1, #keys do _memo[keys[i]] = nil end
    end
    return entry
end

-- ── fetch ─────────────────────────────────────────────────────────────────

local function wholeLevel(limit) return limit >= 500 end

local function ratingOk(manga)
    if not manga or not manga.rating then return true end
    for _i, r in ipairs(A.ratingsFor(M.opts().rating)) do
        if r == manga.rating then return true end
    end
    return false
end
-- ratingOk(manga) -> the title is within the content setting (or the
-- parent's lock): what every shelf and module may show.
M.ratingOk = ratingOk

-- The Downloaded shelf: titles with chapters on the device, no network.
-- The content setting applies here too: a title downloaded at a higher
-- setting stays off the shelf until it is raised again.
local function buildDownloaded(drill)
    local groups = Store.downloadedManga()
    local recs = {}
    for _i, g in ipairs(groups) do
        if ratingOk(g.manga) and (not (drill and drill.manga) or g.manga.id == drill.manga) then
            local books = {}
            -- The title's chapter list as kept on the device (read once a
            -- session), for each volume's own cover. Memory holds it only
            -- once the title was opened, so after a restart every volume
            -- wore the title's cover while its file, and so the top panel,
            -- showed its own.
            local c = Store.chaptersOf(g.manga.id)
            for _j, v in ipairs(g.volumes or {}) do
                local rec = M.volumeRecord(g.manga, { volume = v.volume, chapters = v.chapters },
                    M.volumeCover(g.manga, c, v.volume), nil)
                -- Everything here is on the device: no downloaded mark.
                rec.downloaded_mark_off = true
                books[#books + 1] = rec
            end
            for _j, ch in ipairs(g.chapters) do
                local rec = M.chapterRecord(ch, g.manga,
                    coverForChapter(g.manga, c and c.volume_covers, ch), nil)
                rec.downloaded_mark_off = true
                books[#books + 1] = rec
            end
            if drill and drill.manga then return books end
            -- Read counts from KOReader's own sidecars (the box asks them).
            local rec = M.mangaRecord(g.manga, books, #books, nil)
            rec.drill.downloaded = true
            rec.downloaded_mark_off = true
            recs[#recs + 1] = rec
        end
    end
    return recs
end

local function fetchDownloaded(drill, offset, limit)
    local key = "downloaded|" .. tostring(drill and drill.manga) .. "|" .. M.opts().rating
    local e = memoGet(key) or memoPut(key, { recs = buildDownloaded(drill) })
    return slice(e.recs, offset, limit), #e.recs
end

-- A title's level: volumes and loose chapters, or a volume's chapters.
local function buildManga(c, manga, drill)
    local id = manga.id
    local recs = {}
    local function chapterRecs(list)
        local out = {}
        for _i, ch in ipairs(list) do
            out[#out + 1] = M.chapterRecord(ch, manga, coverForChapter(manga, c.volume_covers, ch), c.read)
        end
        return out
    end
    local vols, loose = A.byVolume(c.chapters)
    if drill.volume then
        for _i, v in ipairs(vols) do
            if v.volume == drill.volume then return chapterRecs(v.chapters) end
        end
        return recs
    end
    if M.volumeBooks() and #vols > 0 then
        -- Volumes as whole books, then the chapters no volume holds yet:
        -- built as the title's box builds them (volumeLevel), so the two
        -- agree on what there is.
        -- A volume's own cover only, never another's; but a title's one
        -- volume takes the title's cover (it is that volume's art), not a
        -- made one (maintainer, PW5: Suikoden Vol.1 came up blank).
        -- Not when it has a cover of its own still to come: that one is
        -- its own, and the title's may be another volume's art.
        local function titleCoverOk(v)
            if #vols ~= 1 then return false end
            local own = c.volume_covers and c.volume_covers[v]
            return own == nil or own == manga.cover_file
        end
        return (volumeLevel(manga, c.chapters, c.volume_covers,
            function(v) return M.volumeCover(manga, c, v, not titleCoverOk(v)) end, c.read))
    end
    if #vols <= 1 then return chapterRecs(c.chapters) end
    for _i, v in ipairs(vols) do
        -- A volume's box: its chapters keep the volume's picture for it.
        local books = chapterRecs(v.chapters)
        local file = c.volume_covers and c.volume_covers[v.volume]
        local cover = (file and Store.coverIfHeld(id, file)) or Store.coverIfHeld(id, manga.cover_file)
        local label = volumeLabel(v.volume)
        local rec = {
            binding_hint = M.BINDING,
            is_folder = true, series = true,
            id = "v:" .. id .. ":" .. v.volume,
            filepath = M.PREFIX .. "volume/" .. id .. "/" .. v.volume,
            title = label, display_title = label, label = label,
            authors = manga.authors, author = manga.authors and manga.authors[1] or nil,
            md_manga = id, md_volume = v.volume,
            books = books, book_count = #books, finished_count = finishedIn(v.chapters, readFor(id, c.read)),
            drill = { label = label, manga = id, volume = v.volume },
            reads_rtl = A.readsRtl(manga),
        }
        if cover then rec.cover_image_path, rec.has_cover = cover, true end
        recs[#recs + 1] = rec
    end
    for _i, r in ipairs(chapterRecs(loose)) do recs[#recs + 1] = r end
    return recs
end

local function fetchManga(source, drill, offset, limit)
    local id = drill.manga
    local c = Store.chaptersOf(id)
    local fresh = c and not c.from_disk and os.time() - (c.at or 0) < M.TTL.chapters
    if not fresh and M.online() and not recentlyFailed("manga:" .. id) then
        M.requestManga(id)
    end
    if not c then
        if M.online() and not recentlyFailed("manga:" .. id) then
            local sk = skeletons(math.min(limit, M.SKELETONS))
            return sk, #sk
        end
        return {}, nil
    end
    local key = "manga|" .. id .. "|" .. tostring(drill.volume)
    local e = memoGet(key)
    if not e then
        local manga = mangaOf(id) or { id = id, title = drill.label or "", authors = {} }
        e = memoPut(key, { recs = buildManga(c, manga, drill) })
    end
    return slice(e.recs, offset, limit), #e.recs
end

-- The titles of a list, as folders; with books (box sets) for a whole level.
-- engagedSet() -> a function telling whether the reader has engaged with a
-- title: opened it (its chapters held), follows it, gave it a reading
-- status, has any of it on the device, or read it here (a chapter finished,
-- a status queued for the account).
-- Such a title is exempt from "Hide titles that start part-way", a rule
-- for discovery: one the reader opened must not vanish from the shelf it was
-- opened from once its probe says it starts at chapter 74.1. Asked only for
-- part-way titles, so the follows lists are read once and only then.
local function engagedSet()
    local followed
    return function(m, p)
        local id = m.id
        if Store.hasDownloads(id) or M.statusOf(id) or Store.startedHere(id) then return true end
        local c = Store.chaptersOf(id)
        if c then return true end
        if p and p.chapters and Store.anyFinishedHere() then
            for _i, ch in ipairs(p.chapters) do
                if ch.id and Store.finishedHere(ch.id) then return true end
            end
        end
        if not followed then
            followed = {}
            for key, lv in pairs(Store.levels) do
                if type(key) == "string" and key:match("^follows|") and type(lv) == "table" then
                    for _i, rec in ipairs(lv.items or {}) do
                        if type(rec) == "table" and rec.id then followed[rec.id] = true end
                    end
                end
            end
        end
        return followed[id] == true
    end
end
M._engagedSet = engagedSet
-- Test hook: stand in for the reader's reading statuses (nil: none).
function M._setStatusesForTest(map) _statuses.map = map end

local function buildList(l, whole)
    local recs, need_probe, need_title, hidden = {}, {}, {}, 0
    local hide_empty = M.setting("hide_empty", true) ~= false
    -- Titles whose chapters here start part-way (a licensed series' early
    -- ones taken down): no use to someone reading from the beginning.
    -- Decided from the shelf's own probe only (p.first), never from the
    -- chapters of a title the reader opened: opening a title must not take
    -- it off the shelf it was opened from.
    local hide_partway = M.setting("hide_partway", true) ~= false
    local t = os.time()
    local not_id = l.not_id
    local engaged = engagedSet()
    -- The shelf's probes in one query, not one per title.
    local ids = {}
    for _i, m in ipairs(l.items) do ids[#ids + 1] = m.id end
    Store.prefetchProbes(ids)
    for _i, m in ipairs(l.items) do
      if m.id ~= not_id then
        local p = Store.probeOf(m.id)
        local c = Store.chapters[m.id]
        local probe_ttl = (p and p.failed) and Store.PROBE_FAILED_TTL or Store.PROBE_TTL
        local stale = not p or t - (p.at or 0) > probe_ttl
        if (not c or (p and p.first == nil and not p.failed)) and (stale or (whole and not p.failed and not p.chapters and (p.readable or 0) > 0)) then
            need_probe[#need_probe + 1] = m.id
        end
        local empty = (c and #c.chapters == 0) or (not c and p and not p.failed and (p.readable or 0) == 0)
        local first = p and not p.failed and p.first or nil
        local partway = first ~= nil and first >= A.PARTWAY_FROM
        if partway and hide_partway and engaged(m, p) then partway = false end
        local one = not ((empty and hide_empty) or (partway and hide_partway))
            and (whole or c) and onlyBook(m) or nil
        if (empty and hide_empty) or (partway and hide_partway) then
            hidden = hidden + 1
        elseif one then
            -- A title of one book, all told, is that book (titleOrOnlyBook).
            -- Paged, asked only when its chapters are held already: no work
            -- a grid of titles did not do before.
            recs[#recs + 1] = one
            -- Known from the shelf's probe alone, it stands in the title's
            -- own cover (often a later volume's): the title is loaded, so
            -- its volume's cover shows before a download brings it.
            if not Store.chaptersOf(m.id) then need_title[#need_title + 1] = m.id end
        elseif whole then
            recs[#recs + 1] = M.mangaRecord(m, members(m))
        else
            recs[#recs + 1] = M.mangaRecord(m)
        end
      end
    end
    return { recs = recs, need_probe = need_probe, need_title = need_title, hidden = hidden }
end

function M.fetch(source, drill, offset, limit)
    -- A list of its own opened inside a shelf (openList): its titles keep it.
    local via = type(drill) == "table" and type(drill.list_source) == "table"
        and not drill.manga and drill.list_source or nil
    source, drill = listLevel(source or {}, drill)
    source = source or {}
    offset, limit = offset or 0, limit or 20
    -- A shelf visit sends what waits to go up (at most every SYNC_EVERY_S).
    if offset == 0 then M.syncNow(false); M.requestStatuses(false) end
    if source.list == "downloaded" then return fetchDownloaded(drill, offset, limit) end
    if drill and drill.manga then
        if drill.downloaded then return fetchDownloaded(drill, offset, limit) end
        local recs, total = fetchManga(source, drill, offset, limit)
        -- A volume opened from a title opened from a list keeps the list too.
        if drill.list_source and type(recs) == "table" then recs = viaList(recs, drill.list_source) end
        return recs, total
    end
    local key = M.levelKey(source)
    local l = Store.level(key)
    local whole = wholeLevel(limit)
    local own = A.LISTS[source.list or ""] and (A.LISTS[source.list].auth or source.list == "mdlist")
    local ttl = own and M.TTL.own or M.TTL.list
    local can = M.online() and not recentlyFailed(key)
        and not (listNeedsAuth(source) and not Account.signedIn())

    local e
    if l then
        local mkey = "list|" .. key .. "|" .. (whole and "w" or "p") .. "|"
            .. tostring(M.setting("hide_empty", true)) .. "|" .. tostring(M.setting("hide_partway", true))
        l.not_id = source.not_id
        e = memoGet(mkey) or memoPut(mkey, buildList(l, whole))
    end

    if can then
        if not l or l.from_disk or os.time() - (l.at or 0) > ttl then
            M.requestList(source, 0, whole and M.SPINES_WANT or math.max(M.PAGE, offset + limit))
        elseif not l.complete and #l.items < (l.total or 0) then
            -- Enough VISIBLE titles for what is asked: hidden ones (nothing
            -- to read) do not fill a page.
            local want = whole and M.SPINES_WANT or (offset + limit)
            local have = e and #e.recs or 0
            if have < want then
                M.requestList(source, #l.items, math.max(M.PAGE, want - have))
            end
        end
        if e and #e.need_probe > 0 and not recentlyFailed("probe") then
            -- The visible part first: a page's worth on a paged shelf.
            local cap = whole and 30 or math.max(limit, 12)
            local first = {}
            for i = 1, math.min(cap, #e.need_probe) do first[i] = e.need_probe[i] end
            M.requestProbe(first, whole and M.PROBE_FULL or 1)
        end
        for _i, id in ipairs(e and e.need_title or {}) do
            if not recentlyFailed("manga:" .. id) and not Jobs.busy("manga:" .. id) then
                M.requestManga(id, nil, true)
            end
        end
    end
    if not e then
        if can then
            local sk = skeletons(math.min(limit, M.SKELETONS))
            return sk, #sk
        end
        return {}, nil
    end
    -- A Spines shelf lays out what it is given as the whole level; a paged
    -- view is told how many there are in all, so it offers further pages.
    local total = (whole or l.complete) and #e.recs
        or math.max(#e.recs, math.min(l.total or #e.recs, A.WINDOW) - e.hidden)
    local page = slice(e.recs, offset, limit)
    if via then page = viaList(page, via) end
    return page, total
end

-- empty(source, drill) -> title, hint for an empty shelf level: why it is
-- empty, and what to do about it.
function M.empty(source, drill)
    source, drill = listLevel(source or {}, drill)
    source = source or {}
    if source.list == "downloaded" or (drill and drill.downloaded) then
        return _("Nothing downloaded yet"),
            _("Open a title on another MangaDex shelf and tap a chapter to download it.")
    end
    if listNeedsAuth(source) and not Account.signedIn() then
        return _("Not signed in to MangaDex"), _("Sign in under Bookshelf > Online tools > MangaDex to see this list.")
    end
    if not M.online() then
        return _("MangaDex needs Wi-Fi"), _("Turn on Wi-Fi, then swipe down to load this shelf.")
    end
    local key = drill and drill.manga and ("manga:" .. drill.manga) or M.levelKey(source)
    if _failed[key] then
        return _("Could not load from MangaDex"), _("Swipe down to try again.")
    end
    if not drill then
        local l = Store.level(M.levelKey(source))
        if l and not l.from_disk then
            if #l.items > 0 and (M.setting("hide_empty", true) ~= false or M.setting("hide_partway", true) ~= false) then
                return _("Nothing to read here"),
                    _("These titles have no chapters to read in your language, or start part-way. Hiding them can be turned off under Bookshelf > Online tools > MangaDex.")
            end
            return _("Nothing here yet"), nil
        end
    end
    if drill and drill.manga then
        local c = Store.chapters[drill.manga]
        if c and #c.chapters == 0 then
            return _("Nothing to read here"),
                _("MangaDex only links to the publisher for this title, or it has no chapters yet in your language.")
        end
        -- Loaded: whatever shows is what there is.
        if c then return _("Nothing here yet"), nil end
    end
    return _("Loading from MangaDex…"), nil, { loading = true }
end

-- ── Downloads ─────────────────────────────────────────────────────────────

-- The at-home server endpoint allows 40 calls a minute; a chapter costs one
-- (or a few, when an image node fails). Counted when each download STARTS,
-- so a long batch never waits for minutes that have already passed.
local _at_home = {}
local function atHomeWait()
    local t = os.time()
    local keep = {}
    for _i, at in ipairs(_at_home) do if t - at < 60 then keep[#keep + 1] = at end end
    _at_home = keep
    if #keep < 35 then return 0 end
    return math.max(0, keep[1] + 61 - t)
end

local _progress_job = nil  -- the status line's job, while it is ours
local _held_awake = false
local _walk_dirty = false

local function progressShelf()
    local Progress = require("lib/bookshelf_scan_progress")
    return Progress.liveShelf()
end

-- downloadsBegin(in_front) -- the awake hold, and the status line. A
-- download the reader waits on (in_front) has its own progress bar, so it
-- gets no status line: two bars for one download said the same twice.
local function downloadsBegin(in_front)
    local ok, Progress = pcall(require, "lib/bookshelf_scan_progress")
    if not ok then return end
    if _progress_job then return end
    -- Another job (Extract page counts) owns the status line and the
    -- awake hold: leave both to it.
    if Progress.active and Progress.active() then return end
    if not _held_awake then
        pcall(Progress.holdAwake, true)
        _held_awake = true
    end
    if in_front then return end
    _progress_job = Progress.begin{ title = _("Downloading manga…"), shelf = progressShelf }
end

-- toBackground() -- the reader stopped waiting on a download: what is left
-- shows on the status line.
function M.toBackground()
    if Jobs.pending("download") > 0 then downloadsBegin(false) end
end

local function downloadsEnd()
    if Jobs.pending("download") > 0 then return end
    if _walk_dirty then
        -- The library walk learns of every new file once, at the end of a
        -- batch, not once per chapter.
        _walk_dirty = false
        pcall(function() require("lib/bookshelf_book_repository").invalidateWalkCache() end)
    end
    local ok, Progress = pcall(require, "lib/bookshelf_scan_progress")
    if not ok then return end
    if _held_awake then
        _held_awake = false
        -- Another job that began meanwhile (Extract page counts) shares the
        -- one awake hold: it releases it when it ends.
        local other = Progress.active and Progress.active()
            and not (Progress.job and Progress.job() == _progress_job)
        if not other then pcall(Progress.holdAwake, false) end
    end
    if _progress_job and Progress.job and Progress.job() == _progress_job then
        pcall(Progress.finish)
    end
    _progress_job = nil
end

local function downloadsProgress(title, fraction)
    local ok, Progress = pcall(require, "lib/bookshelf_scan_progress")
    if not ok or not _progress_job then return end
    if Progress.job and Progress.job() ~= _progress_job then return end
    if Progress.stopped and Progress.stopped() then
        Jobs.cancel("download")
        return
    end
    pcall(Progress.update, { title = title, fraction = fraction })
end

-- writeMetadata(path, manga, ch) -- KOReader's custom metadata for the CBZ,
-- so the title, series and number show everywhere a book does (Bookshelf's
-- shelves and series, KOReader's file browser, History, search), not the
-- file name. A CBZ carries no metadata KOReader reads itself.
function M.writeMetadata(path, manga, ch)
    pcall(function()
        local DocSettings = require("docsettings")
        local cds = DocSettings.openSettingsFile()
        cds:saveSetting("doc_props", {})
        local props = {
            title = M.bookTitle(manga.title, M.chapterLabel(ch)),
            series = manga.title,
            series_index = tonumber(ch.chapter or ""),
        }
        if manga.authors and #manga.authors > 0 then props.authors = table.concat(manga.authors, "\n") end
        if manga.description then props.description = manga.description end
        -- The title's tags as the book's keywords: Bookshelf's genres.
        if type(manga.tags) == "table" and #manga.tags > 0 then props.keywords = table.concat(manga.tags, ", ") end
        if ch.lang then props.language = ch.lang end
        cds:saveSetting("custom_props", props)
        cds:flushCustomMetadata(path)
    end)
end

local function findChapter(manga_id, chapter_id)
    local c = Store.chaptersOf(manga_id)
    for _i, ch in ipairs(c and c.chapters or {}) do
        if ch.id == chapter_id then return ch end
    end
end
M.findChapter = findChapter

-- fileFor(manga, ch) -> dir, file name. Two different titles of the same
-- name would share a folder and file names: the second one's chapter gets
-- its id on its name rather than overwrite the first's.
local _queued_paths = {}   -- path -> chapter id, while its download is queued
local function titleDir(manga)
    return Store.titleDirOf(manga.id) or (M.downloadDir() .. "/" .. A.safeName(manga.title, 60))
end

local function fileFor(manga, ch)
    local dir = titleDir(manga)
    local name = A.chapterFileName(manga.title, ch)
    local other = Store.downloadByPath(dir .. "/" .. name) or _queued_paths[dir .. "/" .. name]
    if other and other ~= ch.id then
        name = name:gsub("%.cbz$", "") .. " " .. ch.id:sub(1, 8) .. ".cbz"
    end
    return dir, name
end

-- volumeBooks() -> download and show a title's numbered volumes as whole
-- books (the "volumes" setting, on by default); off, every chapter is its
-- own book as before.
function M.volumeBooks() return M.setting("volumes", true) ~= false end

local function volumeOf(manga_id, volume)
    local c = Store.chaptersOf(manga_id)
    if not c then return nil end
    local vols = A.byVolume(c.chapters)
    for _i, v in ipairs(vols) do
        if v.volume == volume then return v end
    end
end
M.volumeOf = volumeOf

-- jobKey(book) -> the download job's key for a chapter or a volume book.
function M.jobKey(book)
    if book.md_volume_book then return "dlv:" .. Store.volKey(book.md_manga, book.md_volume) end
    return "dl:" .. tostring(book.md_chapter)
end

-- hooks(key, opts) -- the caller's own callbacks (a foreground progress bar)
-- on a download that is queued or under way: joined to its job, after the
-- task that files the download, so a path handed to on_done is filed.
local function hooks(key, opts, stored)
    if not (opts.on_done or opts.on_progress) then return end
    -- Already over (an inline job, in the tests): answer now, from the index.
    if not Jobs.busy(key) then
        if opts.on_done then
            local path = stored and stored()
            opts.on_done(path, (not path) and "failed" or nil)
        end
        return
    end
    Jobs.enqueue("download", {
        key = key, kind = "noop",
        on_progress = opts.on_progress and function(fr) opts.on_progress(fr) end or nil,
        on_done = function(res, err, reply)
            if opts.on_done then
                opts.on_done(type(res) == "table" and res.path or nil, err, type(reply) == "table" and reply.detail or nil)
            end
        end,
    })
end

-- queueDownload(key, kind, args, label, file, opts) -- the shared half of a
-- chapter's and a volume's download: the status line, the at-home budget,
-- the note, the job. file(res) files what came down.
local function queueDownload(key, kind, args, label, title_text, at_home_calls, file, opts)
    local dest = args.dir .. "/" .. args.file_name
    _queued_paths[dest] = key
    downloadsBegin(opts.in_front)
    -- The shelf shows it on its way (the book's cloud turns to cloud-sync):
    -- a new build of the records (rec.downloading), not the memo's.
    Store.bump()
    M.changed()
    if not opts.quiet then notify(T(_("Downloading %1, %2…"), title_text, label)) end
    enqueue("download", {
        key = key, kind = kind, front = opts.front and true or false, args = args,
        prepare = function(a)
            local wait = atHomeWait()
            a.at_home_wait = wait
            _at_home[#_at_home + 1] = os.time() + wait
        end,
        on_progress = function(fraction)
            local left = Jobs.pending("download") - 1
            local t
            if left == 1 then
                t = T(_("Downloading %1, %2 (1 more after this)…"), title_text, label)
            elseif left > 1 then
                t = T(_("Downloading %1, %2 (%3 more after this)…"), title_text, label, left)
            else
                t = T(_("Downloading %1, %2…"), title_text, label)
            end
            downloadsProgress(t, fraction)
        end,
        on_done = function(res, err, reply)
            _queued_paths[dest] = nil
            local ok, e = pcall(function()
                if type(res) == "table" and res.path then
                    for _i = 2, (res.at_home or at_home_calls or 1) do _at_home[#_at_home + 1] = os.time() end
                    file(res)
                    _walk_dirty = true
                    M.changed()
                    -- Said for a download nobody is waiting on in front.
                    if opts.quiet == nil and not opts.on_done then
                        notify(T(_("Downloaded %1, %2"), title_text, label))
                    end
                elseif err ~= "cancelled" then
                    local detail = type(reply) == "table" and reply.detail or nil
                    -- The folder and the reason go to the log, in this
                    -- process, so crash.log has them (what a report brings)
                    -- even when the note on screen is the one-line toast.
                    if type(detail) == "table" and detail.dir then
                        logWarn(kind, "failed:", tostring(err), tostring(detail.dir) .. ":",
                                tostring(detail.reason or "no reason given"))
                    end
                    -- A message that stays only for a folder that could not
                    -- be made for a download the reader started; one the
                    -- "ahead" setting started is the one-line toast it
                    -- always was, as is every other failure.
                    -- With a book on screen, notify gives brief as a toast.
                    local stay = err == "no_dir" and not opts.auto
                    local brief = T(_("%1: %2"), label, M.errorText(err))
                    notify(stay and T(_("%1: %2"), label, M.errorText(err, detail)) or brief,
                           stay and { stay = true, brief = brief } or nil)
                end
                -- Stopped or failed: back to a plain cloud.
                if not (type(res) == "table" and res.path) then Store.bump(); M.changed() end
            end)
            downloadsEnd()   -- always: the status line and the awake hold
            if not ok then error(e) end
        end,
    })
    -- The MangaDex modules (a Downloads card counts the queue), when any
    -- are loaded; the source does not load them.
    local Mods = package.loaded["lib/bookshelf_mangadex_modules"]
    if type(Mods) == "table" and Mods.poke then pcall(Mods.poke) end
end

-- loadThen(manga_id, opts, retry) -> true when the title's chapters are
-- being fetched first. A book on a list shelf can come from the shelf's
-- quick probe, before its title was ever opened: its download fetches the
-- chapter list itself and then goes ahead (once), rather than telling the
-- reader to open the title first.
local function loadThen(manga_id, opts, retry)
    if opts._loaded or not mangaOf(manga_id) then return false end
    M.requestManga(manga_id, function(res)
        local again = {}
        for k, v in pairs(opts) do again[k] = v end
        again._loaded = true
        if type(res) == "table" then
            retry(again)
        else
            notify(_("Could not load this title's chapters. Check the connection and try again."))
            if opts.on_done then opts.on_done(nil, "load") end
        end
    end)
    return true
end

-- embedCoverUrl(manga, volume) -> the full-size cover a whole volume's
-- download puts first in its file (Online tools > MangaDex > Cover in the
-- downloaded file, on by default): the volume's own, else the title's. nil
-- when the setting is off. On by default: of 41 volumes sampled from the
-- most followed titles, about one opened on its cover already (most open on
-- scanlation credits or a chapter title page), so the duplicate it can make
-- is rare, and comparing images could not tell those few apart. Volumes
-- only: a chapter opening on the volume's cover would be a page of noise in
-- front of every chapter. Set apart from the custom cover the shelf gives a
-- download (writeMetadata), which lives in the book's settings and goes
-- with Reset book data.
function M.embedCoverUrl(manga, volume)
    if M.setting("embed_cover", true) == false or type(manga) ~= "table" then return nil end
    local c = Store.chaptersOf(manga.id)
    local file = volume and c and c.volume_covers and c.volume_covers[volume]
    return A.coverUrl(manga.id, file or manga.cover_file)
end

-- download(chapter_id, manga_id, opts) -- queue a chapter's download. It
-- never opens by itself: a reader waiting for it holds a progress bar
-- (opts.on_done), anything else just lands on the shelf.
--   opts.quiet        no "Downloading…" note (a batch says it once)
--   opts.front        ahead of the queue (the one the reader is waiting on)
--   opts.on_done      function(path | nil, err, detail), when it lands or
--                     fails; detail is for errorText(err, detail)
--   opts.on_progress  function(fraction)
--   opts.auto         nobody asked for it (the "ahead" setting): a folder
--                     that cannot be made is a toast, not a message that
--                     stays over the page until tapped
--   opts.reading      it is being opened: the title counts as Reading
--   opts.in_front     the reader watches its own progress bar (no status line)
function M.download(chapter_id, manga_id, opts)
    opts = opts or {}
    local ch = findChapter(manga_id, chapter_id)
    local manga = mangaOf(manga_id)
    if not (ch and manga) then
        if loadThen(manga_id, opts, function(o) M.download(chapter_id, manga_id, o) end) then
            return true
        end
        notify(_("Open the title once to load its chapters, then try again."))
        return false
    end
    local key = "dl:" .. chapter_id
    local have = Store.downloadChecked(chapter_id)
    if have then
        if opts.on_done then opts.on_done(have.path) end
        return true
    end
    if Jobs.busy(key) then
        if opts.front then Jobs.promote(key) end
        hooks(key, opts)
        return true
    end
    M.noteStarted(manga_id, opts.reading and "reading" or "plan_to_read")
    M.syncNow(true)
    local dir, file_name = fileFor(manga, ch)
    queueDownload(key, "download",
        { chapter = ch, manga = manga, dir = dir, file_name = file_name,
          data_saver = M.setting("data_saver", true) == true },
        M.chapterLabel(ch), manga.title, 1,
        function(res)
            Store.addDownload(ch, manga, res.path, res.bytes)
            M.writeMetadata(res.path, manga, ch)
            M.amendNow({ kind = "download", key = ch.id, entry = Store.downloads[ch.id], manga = manga })
        end, opts)
    hooks(key, opts, function() local d = Store.download(chapter_id); return d and d.path end)
    return true
end

-- writeVolumeMetadata(path, manga, volume, ranges) -- a whole volume's
-- custom metadata (as writeMetadata), and a table of contents of its
-- chapters: KOReader's own hand-made TOC, so the menu jumps between them and
-- the progress bar marks where each starts. A CBZ has none of its own.
function M.writeVolumeMetadata(path, manga, volume, ranges)
    pcall(function()
        local DocSettings = require("docsettings")
        local cds = DocSettings.openSettingsFile()
        cds:saveSetting("doc_props", {})
        local props = {
            title = M.bookTitle(manga.title, volumeLabel(volume)),
            series = manga.title,
            series_index = tonumber(volume),
        }
        if manga.authors and #manga.authors > 0 then props.authors = table.concat(manga.authors, "\n") end
        props.description = withSpan(M.chapterSpan(ranges), manga.description)
        if type(manga.tags) == "table" and #manga.tags > 0 then props.keywords = table.concat(manga.tags, ", ") end
        cds:saveSetting("custom_props", props)
        cds:flushCustomMetadata(path)
    end)
    pcall(function()
        local toc = {}
        for _i, r in ipairs(ranges or {}) do
            toc[#toc + 1] = { title = M.chapterLabel(r), page = r.start, depth = 1 }
        end
        if #toc == 0 then return end
        local ds = require("docsettings"):open(path)
        ds:saveSetting("handmade_toc", toc)
        ds:saveSetting("handmade_toc_enabled", true)
        ds:flush()
    end)
end

-- ── Bringing a download's metadata up to date ────────────────────────────
-- Each downloaded chapter and volume is brought up to date ONCE, marked on
-- its own index entry (meta_v = META_V), so one an older version left and
-- one the lost-files pass found again later are both seen to:
--   * a title still the bare label an older version wrote ("Volume 1",
--     "Chapter 3: Name") takes the manga's name at its head; any other title
--     (one a reader edited, one already named) is left alone;
--   * a volume's description starts with the chapters it holds;
--   * its MangaDex cover (a volume's own; a chapter's volume's, or the
--     title's) becomes KOReader's custom cover for the file, so the top
--     panel, the file browser and History show it, not the CBZ's first page
--     (often a scanlation group's credits). A cover already set is kept.
-- From what is held (the index, the chapter list, covers on disk), never the
-- network. A book whose cover or chapter list is not held yet stays unmarked
-- and is tried again on a later load. Not inside the load: the work (a few
-- stats, a read and a rewrite per book) runs after the shelf is shown,
-- AMEND_BATCH books per UI tick.
M.META_V = 2
M.AMEND_BATCH = 10
M.AMEND_DELAY = 2
local function amendProps(path, want, old_label, span, tags)
    local DocSettings = require("docsettings")
    local cmf = DocSettings:findCustomMetadataFile(path)
    if not cmf then return false end
    local cds = DocSettings.openSettingsFile(cmf)
    local props = cds:readSetting("custom_props")
    if type(props) ~= "table" then return false end
    local did = false
    if want and props.title == old_label then
        props.title, did = want, true
    end
    local fixed = spanned(span, props.description)
    if fixed then props.description, did = fixed, true end
    -- The title's genres as its keywords, when the file has none (written by
    -- an older version, or found again): never over a reader's own.
    if (props.keywords == nil or props.keywords == "") and type(tags) == "table" and #tags > 0 then
        props.keywords, did = table.concat(tags, ", "), true
    end
    if not did then return false end
    cds:saveSetting("custom_props", props)
    cds:flushCustomMetadata(path)
    return true
end

-- amendCover(path, image) -> "kept" (a custom cover is there already),
-- "wrote", or nil (no image to give it).
local function amendCover(path, image)
    local DocSettings = require("docsettings")
    if DocSettings:findCustomCoverFile(path) then return "kept" end
    if not image then return nil end
    if DocSettings:flushCustomCover(path, image) then return "wrote" end
    return nil
end

-- amendOne(item) -> changed, complete. item: { kind = "download" | "volume",
-- key, entry, manga }.
local function amendOne(item)
    local e, m = item.entry, item.manga
    if type(e) ~= "table" or type(e.path) ~= "string" then return false, true end
    local mid = e.manga_id or (m and m.id)
    -- A title record made from a file's ComicInfo (the lost-files pass) has
    -- no genres or rating: filled in from the title as cached, if it is.
    if mid then m = Store.fillDownloadedManga(mid) or m end
    local c = mid and (Store.chapters[mid] or Store.chaptersOf(mid)) or nil
    local label, span, image
    local span_final, cover_final = true, false
    if item.kind == "volume" then
        label = volumeLabel(e.volume)
        local chapters = type(e.chapters) == "table" and #e.chapters > 0 and e.chapters or nil
        if not chapters and c then
            local vols = A.byVolume(c.chapters)
            for _i, v in ipairs(vols) do
                if v.volume == e.volume then chapters = v.chapters break end
            end
        end
        span = chapters and M.chapterSpan(chapters) or nil
        local file = c and c.volume_covers and c.volume_covers[e.volume]
        image = file and Store.coverIfHeld(mid, file) or nil
        -- Not final while the chapter list is unknown (its span and its
        -- cover's name with it), or its cover is named but not held yet.
        span_final = chapters ~= nil or c ~= nil
        cover_final = c ~= nil and (file == nil or image ~= nil)
    else
        label = M.chapterLabel({ chapter = e.chapter, title = e.title })
        image = m and coverForChapter(m, c and c.volume_covers, e) or nil
        local named = (e.volume and c and c.volume_covers and c.volume_covers[e.volume]) or (m and m.cover_file)
        cover_final = named == nil or image ~= nil
    end
    local want
    if m and type(m.title) == "string" and m.title ~= "" then want = M.bookTitle(m.title, label) end
    local did = amendProps(e.path, want, label, span, m and m.tags)
    local cover = amendCover(e.path, image)
    return did or cover == "wrote", span_final and (cover_final or cover == "kept")
end
M._amendOne = amendOne

-- Out of the pass, once: the book caches drop their titles, and KOReader its
-- cached row for each changed book (as a book information edit does), so
-- every screen reads the new one.
local function refreshAmended(changed)
    pcall(function()
        local Repo = require("lib/bookshelf_book_repository")
        if Repo.invalidateBookCache then Repo.invalidateBookCache("mangadex-titles") end
        if Repo.invalidateLightMeta then Repo.invalidateLightMeta() end
    end)
    pcall(function()
        local Event = require("ui/event")
        local UIManager = require("ui/uimanager")
        for _i, path in ipairs(changed) do
            UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", path))
            UIManager:broadcastEvent(Event:new("BookMetadataChanged", { filepath = path }))
        end
    end)
end

-- amendNow(item) -- one book at once (a download just written): marked when
-- it is complete.
function M.amendNow(item)
    local ok, changed, complete = pcall(amendOne, item)
    if ok and changed then refreshAmended({ item.entry.path }) end
    if ok and complete then Store.markMeta(item.kind, item.key, item.entry) end
end

-- amend(items, mark, done) -- the books given, in batches after the shelf
-- is shown; mark(item) for each one brought fully up to date, done() at the
-- end. A newer pass (the store loaded again) stops an older one. opts.now
-- (a reader's refresh) starts on the next tick, not after AMEND_DELAY.
local _amend_pass = 0
function M.amend(items, mark, done, opts)
    _amend_pass = _amend_pass + 1
    local pass = _amend_pass
    local changed, i = {}, 0
    local ok_um, UIManager = pcall(require, "ui/uimanager")
    if not (ok_um and type(UIManager) == "table" and UIManager.nextTick and UIManager.scheduleIn) then
        UIManager = nil
    end
    local step
    step = function()
        if pass ~= _amend_pass then return end
        local stop = math.min(#items, i + (M.AMEND_BATCH or 10))
        while i < stop do
            i = i + 1
            local it = items[i]
            local ok, did, complete = pcall(amendOne, it)
            if not ok then
                local ok_l, logger = pcall(require, "logger")
                if ok_l and type(logger) == "table" and logger.warn then
                    logger.warn("MangaDex: could not update", it.entry and it.entry.path, did)
                end
            else
                if did then changed[#changed + 1] = it.entry.path end
                if complete and mark then mark(it) end
            end
        end
        if i < #items then
            if UIManager then UIManager:nextTick(step) end
            return true
        end
        if #changed > 0 then refreshAmended(changed) end
        if done then done() end
    end
    if UIManager and opts and opts.now then
        UIManager:nextTick(step)
    elseif UIManager then
        UIManager:scheduleIn(M.AMEND_DELAY or 2, step)
    else
        while step() do end
    end
end
Store.amend, Store.META_V = M.amend, M.META_V

-- downloadRating(path) -> MangaDex's community rating (out of five) for a
-- downloaded chapter's or volume's file, or nil: what its remote record
-- shows (dress), for a top panel built from the file. Only once the
-- download index is loaded (never loaded for this), so a paint costs a
-- table lookup.
function M.downloadRating(path)
    if type(path) ~= "string" or Store.downloads == nil then return nil end
    local _k, v = Store.volumeByPath(path)
    local mid = v and v.manga_id
    if not mid then
        local _id, d = Store.downloadByPath(path)
        mid = d and d.manga_id
    end
    if not mid then return nil end
    local m = (Store.dl_manga and Store.dl_manga[mid]) or Store.manga[mid]
    return m and dress({}, m).community_rating or nil
end
Store.downloadDir = function() return M.downloadDir() end

-- downloadVolume(manga_id, volume, opts) -- a whole volume as one book. The
-- opts are download()'s.
function M.downloadVolume(manga_id, volume, opts)
    opts = opts or {}
    local manga = mangaOf(manga_id)
    local vol = volumeOf(manga_id, volume)
    if not (manga and vol and #vol.chapters > 0) then
        if not vol and loadThen(manga_id, opts, function(o) M.downloadVolume(manga_id, volume, o) end) then
            return true
        end
        notify(_("Open the title once to load its chapters, then try again."))
        return false
    end
    local key = "dlv:" .. Store.volKey(manga_id, volume)
    local have = Store.volumeChecked(manga_id, volume)
    if have then
        if opts.on_done then opts.on_done(have.path) end
        return true
    end
    if Jobs.busy(key) then
        if opts.front then Jobs.promote(key) end
        hooks(key, opts)
        return true
    end
    M.noteStarted(manga_id, opts.reading and "reading" or "plan_to_read")
    M.syncNow(true)
    local dir = titleDir(manga)
    local file_name = A.volumeFileName(manga.title, volume)
    local label = volumeLabel(volume)
    queueDownload(key, "download_volume",
        { chapters = vol.chapters, manga = manga, volume = volume, title = label,
          dir = dir, file_name = file_name, data_saver = M.setting("data_saver", true) == true,
          cover_url = M.embedCoverUrl(manga, volume) },
        label, manga.title, #vol.chapters,
        function(res)
            Store.addVolume(manga, volume, res.path,
                { title = label, pages = res.pages, ranges = res.ranges, lang = vol.chapters[1].lang,
                  bytes = res.bytes })
            M.writeVolumeMetadata(res.path, manga, volume, res.ranges)
            local key = Store.volKey(manga.id, volume)
            M.amendNow({ kind = "volume", key = key, entry = Store.volumes[key], manga = manga })
        end, opts)
    hooks(key, opts, function() local v = Store.volumeDownload(manga_id, volume); return v and v.path end)
    return true
end

-- downloadBook(book, opts) -- a chapter or a volume book, whichever it is.
function M.downloadBook(book, opts)
    if book.md_volume_book then return M.downloadVolume(book.md_manga, book.md_volume, opts) end
    return M.download(book.md_chapter, book.md_manga, opts)
end

function M.cancelBook(book) return Jobs.cancelKey(M.jobKey(book)) end

-- nextChapters(manga_id, chapter_id, n) -> the n chapters after one, in
-- reading order.
function M.nextChapters(manga_id, chapter_id, n)
    local c = Store.chaptersOf(manga_id)
    local out, after = {}, false
    for _i, ch in ipairs(c and c.chapters or {}) do
        if after then
            if #out >= n then break end
            out[#out + 1] = ch
        elseif ch.id == chapter_id then
            after = true
        end
    end
    return out
end

-- nextVolume(manga_id, volume) -> the volume after one, or nil.
function M.nextVolume(manga_id, volume)
    local c = Store.chaptersOf(manga_id)
    local vols = c and A.byVolume(c.chapters) or {}
    for i, v in ipairs(vols) do
        if v.volume == volume then return vols[i + 1] and vols[i + 1].volume or nil end
    end
end

-- downloadMany(manga_id, chapters) -- a batch, said once. With volume books
-- on, the chapters' volumes come down whole, and the loose ones one by one.
function M.downloadMany(manga_id, chapters)
    M.whenOnline(function()
        local n, vols_done = 0, {}
        for _i, ch in ipairs(chapters) do
            if M.volumeBooks() and ch.volume and ch.volume ~= "none" then
                if not vols_done[ch.volume] then
                    vols_done[ch.volume] = true
                    if not Store.volumeDownload(manga_id, ch.volume)
                            and not Jobs.busy("dlv:" .. Store.volKey(manga_id, ch.volume)) then
                        if M.downloadVolume(manga_id, ch.volume, { quiet = true }) then n = n + 1 end
                    end
                end
            elseif not Store.download(ch.id) and not Jobs.busy("dl:" .. ch.id) then
                if M.download(ch.id, manga_id, { quiet = true }) then n = n + 1 end
            end
        end
        if n == 1 then
            notify(_("Downloading 1 book…"))
        elseif n > 1 then
            notify(T(_("Downloading %1 books…"), n))
        else
            notify(_("Those are already on the device."))
        end
    end)
end

-- finishedOnDevice(path) -> KOReader says the book at path was read to the
-- end (its sidecar), for a chapter about to be deleted.
local function finishedOnDevice(path)
    local done = false
    pcall(function()
        local ds = require("docsettings"):open(path)
        local summary = ds:readSetting("summary")
        local pct = ds:readSetting("percent_finished")
        done = (type(summary) == "table" and summary.status == "complete")
            or (type(pct) == "number" and pct >= 0.99)
    end)
    return done
end

-- deleteDownload(chapter_id) -- the CBZ and its KOReader sidecar. A chapter
-- read to the end stays marked read on the shelf.
function M.deleteDownload(chapter_id)
    local d = Store.download(chapter_id)
    if not d then return false end
    if d.in_volume then return M.deleteVolume(d.manga_id, d.volume) end
    if finishedOnDevice(d.path) then Store.setFinishedHere(chapter_id, true) end
    pcall(function()
        local DocSettings = require("docsettings")
        DocSettings:open(d.path):purge()
    end)
    os.remove(d.path)
    Store.removeDownload(chapter_id)
    pcall(function() require("lib/bookshelf_book_repository").invalidateWalkCache() end)
    M.changed()
    return true
end

-- deleteVolume(manga_id, volume) -- a whole volume's CBZ and sidecar. Read
-- to the end, its chapters stay read on the shelf.
function M.deleteVolume(manga_id, volume)
    local key = Store.volKey(manga_id, volume)
    local v = Store.volumeDownload(manga_id, volume)
    if not v then return false end
    if finishedOnDevice(v.path) then
        for _i, r in ipairs(v.chapters or {}) do Store.setFinishedHere(r.id, true) end
    end
    pcall(function() require("docsettings"):open(v.path):purge() end)
    os.remove(v.path)
    Store.removeVolume(key)
    pcall(function() require("lib/bookshelf_book_repository").invalidateWalkCache() end)
    M.changed()
    return true
end

-- ── Spec hooks ────────────────────────────────────────────────────────────

-- jumpTo(path, page) -- open a downloaded volume at a chapter's first page:
-- KOReader starts a paged book where its sidecar says it was.
local function jumpTo(path, page)
    if not page or page < 1 then return end
    pcall(function()
        local ds = require("docsettings"):open(path)
        ds:saveSetting("last_page", page)
        ds:flush()
    end)
end
M._jumpTo = jumpTo

-- downloadAhead(book) -- the "ahead" setting, after a book is opened: the
-- next N chapters, or for a volume the next N volumes.
local function downloadAhead(book)
    local ahead = tonumber(M.setting("ahead", 0)) or 0
    if ahead <= 0 or not M.online() then return end
    if book.md_volume_book then
        local v = book.md_volume
        for _i = 1, ahead do
            v = M.nextVolume(book.md_manga, v)
            if not v then break end
            if not Store.volumeDownload(book.md_manga, v) then
                M.downloadVolume(book.md_manga, v, { quiet = true, auto = true })
            end
        end
        return
    end
    for _i, ch in ipairs(M.nextChapters(book.md_manga, book.md_chapter, ahead)) do
        if not Store.download(ch.id) then M.download(ch.id, book.md_manga, { quiet = true, auto = true }) end
    end
end
M.downloadAhead = downloadAhead

-- bookOpened(path) -- a book opened in the reader, by any route: from the
-- shelf, or KOReader's own (Open next file at the end of a chapter, the file
-- browser, history). A MangaDex download downloads ahead from there, as a
-- tap on the shelf already did: the end-of-chapter route never passed the
-- shelf, so reading on stopped bringing the next ones down.
function M.bookOpened(path)
    local _key, v = Store.volumeByPath(path)
    if v and v.manga_id then
        return downloadAhead({ md_manga = v.manga_id, md_volume_book = true, md_volume = v.volume })
    end
    local id, d = Store.downloadByPath(path)
    if id and d and d.manga_id and not d.in_volume then
        return downloadAhead({ md_manga = d.manga_id, md_chapter = id })
    end
end

-- open(book, ctx) -- a chapter or volume book tapped. On the device: its
-- path (a chapter that came down inside a volume opens at its first page).
-- Not yet: the reader is asked, download and open (a progress bar in front)
-- or download in the background (lib/bookshelf_mangadex_ui openChoice).
function M.open(book, ctx)
    if book and book.md_skeleton then return true end   -- a stand-in: nothing yet
    if not (book and (book.md_chapter or book.md_volume_book)) then return false end
    if book.md_volume_book then
        local v = Store.volumeChecked(book.md_manga, book.md_volume)
        if v then downloadAhead(book) return v.path end
    else
        local d = Store.downloadChecked(book.md_chapter)
        if d then
            if d.in_volume then jumpTo(d.path, d.start) end
            downloadAhead(book)
            return d.path
        end
    end
    require("lib/bookshelf_mangadex_ui").openChoice(book, ctx)
    return true
end

-- A swipe-down is answered at once: a short notice up until the work is
-- done, and gone after REFRESH_NOTICE_S whatever happens (Wi-Fi declined: no
-- callback ever comes).
M.REFRESH_NOTICE_S = 20
local function refreshNotice(text)
    local ok_u, UIManager = pcall(require, "ui/uimanager")
    local ok_i, InfoMessage = pcall(require, "ui/widget/infomessage")
    if not (ok_u and ok_i and UIManager and InfoMessage) then return function() end end
    local msg = InfoMessage:new{ text = text }
    UIManager:show(msg)
    pcall(function() UIManager:forceRePaint() end)
    local closed = false
    local function close()
        if closed then return end
        closed = true
        pcall(function() UIManager:unschedule(close) end)
        UIManager:close(msg)
    end
    UIManager:scheduleIn(M.REFRESH_NOTICE_S, close)
    return close
end

-- refreshDownloads(manga_id, done) -- the upkeep that needs no network, now:
-- the lost-files pass over the download folder (the whole shelf only), then
-- every download's title, span and cover brought up to date (a title's own
-- with manga_id), in small batches.
function M.refreshDownloads(manga_id, done)
    local function amend()
        if not Store.amendPending({ manga_id = manga_id, now = true, done = done }) then done() end
    end
    if manga_id then return amend() end
    Store.reconcileRun(amend)
end

function M.refresh(source, drill, done)
    source, drill = listLevel(source or {}, drill)
    local local_only = (drill and drill.manga and drill.downloaded) or (not drill and source.list == "downloaded")
    local close = refreshNotice(local_only and _("Refreshing downloads\xE2\x80\xA6") or _("Checking MangaDex\xE2\x80\xA6"))
    local function finish()
        close()
        done()
    end
    if local_only then
        local manga = drill and drill.manga or nil
        if manga then
            -- A title from the Downloaded shelf: its upkeep, then its chapters
            -- again when online (never asking for Wi-Fi: the notice goes).
            M.refreshDownloads(manga, function()
                if M.online() then
                    _failed["manga:" .. manga] = nil
                    M.requestManga(manga, function(_res, err)
                        if err then notify(M.errorText(err)) end
                        finish()
                    end)
                else
                    finish()
                end
            end)
        else
            M.refreshDownloads(nil, finish)
        end
        return
    end
    M.whenOnline(function()
        if drill and drill.manga then
            _failed["manga:" .. drill.manga] = nil
            M.requestManga(drill.manga, function(_res, err)
                if err then notify(M.errorText(err)) end
                finish()
            end)
            return
        end
        local key = M.levelKey(source)
        _failed[key] = nil
        M.requestList(source, 0, M.PAGE, function(_res, err)
            if err then notify(M.errorText(err)) end
            finish()
        end)
    end)
end

-- ── Syncing with the reader's MangaDex account ────────────────────────────
-- What the reader does in Bookshelf goes up to their account (the setting
-- "sync_read", on by default):
--   a chapter finished (read to the end, or marked Finished) > read
--   a finished chapter set back to unread                     > unread
--   a chapter downloaded > the title in their library as Plan to read
--   a chapter opened or marked Reading > the title as Reading
-- (never replacing a status they chose on MangaDex; see Work.library), and
-- the title followed. Queued on the device (Store.queueRead/queueStart), so
-- nothing is lost while offline or before signing in; syncNow sends the
-- queue when signed in and online, after something the reader did.

M.SYNC_EVERY_S = 600     -- the shelf-visit trigger, at most this often
local _sync_busy, _sync_at = false, 0

local function syncOn() return M.setting("sync_read", true) == true end
M.syncOn = syncOn

function M.noteRead(chapter_id, manga_id, read)
    if not (syncOn() and chapter_id and manga_id) then return end
    Store.queueRead(chapter_id, manga_id, read)
end

function M.noteStarted(manga_id, status)
    if not (syncOn() and manga_id) then return end
    Store.queueStart(manga_id, status)
end

-- syncNow(force) -- send the queue. Without force (a shelf visit) at most
-- every SYNC_EVERY_S. Never prompts for Wi-Fi: offline, it waits.
function M.syncNow(force)
    if _sync_busy or not syncOn() or not Account.signedIn() then return end
    local reads, starts = Store.pendingSync()
    if next(reads) == nil and next(starts) == nil then return end
    if not force and os.time() - _sync_at < M.SYNC_EVERY_S then return end
    if not M.online() then return end
    _sync_at, _sync_busy = os.time(), true
    local tasks = {}
    local per, order = {}, {}
    for ch, q in pairs(reads) do
        if type(q) == "table" and type(q.m) == "string" then
            local m = per[q.m]
            if not m then m = { read = {}, unread = {} }; per[q.m] = m; order[#order + 1] = q.m end
            local list = q.r and m.read or m.unread
            if #list < 100 then list[#list + 1] = ch end
        end
    end
    table.sort(order)
    for _i, mid in ipairs(order) do
        local m = per[mid]
        tasks[#tasks + 1] = function(done)
            enqueue("meta", {
                key = "sync:read:" .. mid, kind = "mark_read",
                args = { manga_id = mid, read = m.read, unread = m.unread },
                prepare = withAuth,
                on_done = function(res, err, reply)
                    afterAuth(err, reply)
                    if res or err == "not_found" then
                        Store.readSynced(m.read, true)
                        Store.readSynced(m.unread, false)
                    end
                    if res then
                        Store.setRead(mid, m.read, true)
                        Store.setRead(mid, m.unread, false)
                    end
                    done(err)
                end,
            })
        end
    end
    local mids = {}
    for mid in pairs(starts) do mids[#mids + 1] = mid end
    table.sort(mids)
    for _i, mid in ipairs(mids) do
        local want = starts[mid]
        tasks[#tasks + 1] = function(done)
            enqueue("meta", {
                key = "sync:library:" .. mid, kind = "library",
                args = { manga_id = mid, want = want },
                prepare = withAuth,
                on_done = function(res, err, reply)
                    afterAuth(err, reply)
                    if res or err == "not_found" then Store.startSynced(mid, want) end
                    done(err)
                end,
            })
        end
    end
    local k = 0
    local function step(err)
        -- Offline, signed out or told to slow down: the rest waits.
        if err == "offline" or err == "auth" or err == "ratelimited" then
            _sync_busy = false
            return
        end
        k = k + 1
        if not tasks[k] then
            _sync_busy = false
            M.changed()
            return
        end
        tasks[k](step)
    end
    step()
end

-- bookClosed(path, finished) -- a book was closed. A downloaded chapter read
-- to the end counts as read on its shelf, and goes up to MangaDex as read.
-- volumePassed(path, v, finished) -> the volume's chapters read to their
-- last page (or all of them, finished): KOReader's own last page.
local function volumePassed(path, v, finished)
    local out = {}
    local last = 0
    if not finished then
        pcall(function()
            last = tonumber(require("docsettings"):open(path):readSetting("last_page")) or 0
        end)
    end
    for _i, r in ipairs(v.chapters or {}) do
        if finished or (r.last and last >= r.last) then out[#out + 1] = r.id end
    end
    return out
end
M._volumePassed = volumePassed

function M.bookClosed(path, finished)
    local key, v = Store.volumeByPath(path)
    if key and v then
        -- A whole volume: each chapter read past goes up as read.
        local c = Store.chapters[v.manga_id]
        for _i, id in ipairs(volumePassed(path, v, finished)) do
            if not Store.finishedHere(id) then Store.setFinishedHere(id, true) end
            if not (c and c.read and c.read[id]) then M.noteRead(id, v.manga_id, true) end
        end
        M.noteStarted(v.manga_id, "reading")
        M.syncNow(true)
        return
    end
    local id, d = Store.downloadByPath(path)
    if not (id and d) then return end
    if finished then
        Store.setFinishedHere(id, true)
        local c = d.manga_id and Store.chapters[d.manga_id]
        if not (c and c.read and c.read[id]) then M.noteRead(id, d.manga_id, true) end
    end
    if d.manga_id then M.noteStarted(d.manga_id, "reading") end
    M.syncNow(true)
end

-- statusChanged(path) -- what the book's own status (KOReader's summary)
-- now says, for a downloaded chapter: Finished, Reading or back to unread,
-- set from the book's menu or by opening it.
function M._statusOf(path)
    local ok, st = pcall(function()
        local summary = require("docsettings"):open(path):readSetting("summary")
        return type(summary) == "table" and summary.status or nil
    end)
    return ok and st or nil
end

function M.statusChanged(path)
    local vkey, v = Store.volumeByPath(path)
    if vkey and v then
        local st = M._statusOf(path)
        local queued = false
        if st == "complete" then
            for _i, r in ipairs(v.chapters or {}) do
                if not Store.finishedHere(r.id) then Store.setFinishedHere(r.id, true) end
                M.noteRead(r.id, v.manga_id, true)
            end
            M.noteStarted(v.manga_id, "reading")
            queued = true
        elseif st == "reading" then
            M.noteStarted(v.manga_id, "reading")
            queued = true
        elseif st == "new" then
            for _i, r in ipairs(v.chapters or {}) do
                if Store.finishedHere(r.id) then
                    Store.setFinishedHere(r.id, false)
                    M.noteRead(r.id, v.manga_id, false)
                    queued = true
                end
            end
        end
        if queued then M.syncNow(true) end
        return
    end
    local id, d = Store.downloadByPath(path)
    if not (id and d and d.manga_id) then return end
    local st = M._statusOf(path)
    local queued = false
    if st == "complete" then
        if not Store.finishedHere(id) then Store.setFinishedHere(id, true) end
        M.noteRead(id, d.manga_id, true)
        M.noteStarted(d.manga_id, "reading")
        queued = true
    elseif st == "reading" then
        M.noteStarted(d.manga_id, "reading")
        queued = true
    elseif st == "new" and Store.finishedHere(id) then
        Store.setFinishedHere(id, false)
        M.noteRead(id, d.manga_id, false)
        queued = true
    end
    if queued then M.syncNow(true) end
end

-- invalidate(filepath) -- Bookshelf says a book changed: a downloaded
-- chapter's file deleted from the file browser or the book popup leaves
-- the shelf.
function M.invalidate(filepath)
    if type(filepath) ~= "string" or not filepath:lower():match("%.cbz$") then return end
    if Store.forgetIfGone(filepath) then M.changed() return end
    M.statusChanged(filepath)
end

-- markRead(manga_id, ids, read, cb)
function M.markRead(manga_id, ids, read, cb)
    if not Account.signedIn() then return end
    enqueue("meta", {
        key = "read:" .. manga_id .. ":" .. table.concat(ids, ","), kind = "mark_read",
        args = { manga_id = manga_id, read = read and ids or {}, unread = (not read) and ids or {} },
        prepare = withAuth,
        on_done = function(res, err, reply)
            afterAuth(err, reply)
            if res then
                Store.setRead(manga_id, ids, read)
                M.changed()
            end
            if cb then cb(res, err) end
        end,
    })
end

-- authTask(kind, args, cb) -- a signed-in action (status, follow).
local _auth_seq = 0
function M.authTask(kind, args, cb)
    if not Account.signedIn() then
        if cb then cb(nil, "auth") end
        return
    end
    _auth_seq = _auth_seq + 1
    enqueue("meta", {
        key = kind .. ":" .. tostring(args.manga_id) .. ":" .. _auth_seq, kind = kind,
        args = args, front = true, prepare = withAuth,
        on_done = function(res, err, reply)
            afterAuth(err, reply)
            if cb then cb(res, err) end
        end,
    })
end

-- What the account owns, by what changes it. dropOwnLists() -- signed in or
-- out: every list that depends on the account goes, "New for you" and the
-- statuses with them, so the next account never sees this one's.
-- dropStatusLists() -- a reading status changed: the status shelves and the
-- statuses (the caller asks for them again). dropFollowLists() -- a follow
-- changed: Followed and "New for you". Each tells the shelf and the cards.
local function dropLists(lists)
    for key in pairs(Store.levels) do
        local list = key:match("^([^|]+)")
        if lists[list] then Store.dropLevel(key) end
    end
    -- Ones not read this session are only on disk, under a hashed name:
    -- those for the current settings.
    if lists.updates then Store.dropLevel(M.levelKey({ list = "updates" })) end
    if lists.follows then Store.dropLevel(M.levelKey({ list = "follows" })) end
    if lists.status then
        for _i, st in ipairs(A.STATUSES) do Store.dropLevel(M.levelKey({ list = "status", status = st })) end
    end
end
function M.dropOwnLists()
    dropLists({ follows = true, status = true, updates = true })
    dropStatuses()
    M.changed()
end
function M.dropStatusLists()
    dropLists({ status = true })
    dropStatuses()
    M.changed()
end
function M.dropFollowLists()
    dropLists({ follows = true, updates = true })
    M.changed()
end

-- ── A random title (the Discover module) ──────────────────────────────────
-- One title at a random place among the RANDOM_POOL most followed with
-- chapters in the reader's language, through the ordinary list worker. No
-- shelf's level is written: the title goes with the others (Store.manga)
-- and its cover is fetched. One re-roll when it is one of the last few.
M.RANDOM_POOL = 1000
-- randomBelow(n) -> 0..n-1, from a generator of our own (Park and Miller's
-- minimal standard; its products stay exact in a double, for LuaJIT), so
-- the global math.random is neither reseeded nor relied on being seeded.
local _rng = (os.time() + math.floor(os.clock() * 1e6)) % 2147483646 + 1
local function randomBelow(n)
    _rng = (_rng * 16807) % 2147483647
    return _rng % n
end
M.RANDOM_RECENT = 20
local _random = { total = nil, recent = {}, busy = false, seq = 0 }

-- requestRandom(cb, avoid) -- cb(rec | nil, err). avoid: more ids to
-- re-roll on (a module's own list, kept across restarts).
function M.requestRandom(cb, avoid)
    if _random.busy then
        if cb then cb(nil, "busy") end
        return
    end
    local skip = {}
    for _i, id in ipairs(_random.recent) do skip[id] = true end
    for _i, id in ipairs(type(avoid) == "table" and avoid or {}) do skip[id] = true end
    local o = M.opts()
    local rerolled = false
    _random.busy = true
    local function finish(rec, err)
        _random.busy = false
        if cb then cb(rec, err) end
    end
    local function roll()
        local pool = math.max(1, math.min(M.RANDOM_POOL, _random.total or M.RANDOM_POOL))
        local offset = randomBelow(pool)
        _random.seq = _random.seq + 1
        enqueue("meta", {
            key = "random:" .. _random.seq, kind = "list", front = true,
            args = { source = { kind = M.ID, list = "popular" }, offset = offset, limit = 1,
                     lang = o.lang, rating = o.rating, no_long_strip = o.no_long_strip },
            on_done = function(res, err)
                local rec = type(res) == "table" and type(res.items) == "table" and res.items[1] or nil
                if type(res) == "table" and tonumber(res.total) then _random.total = tonumber(res.total) end
                if not rec then return finish(nil, err or "not_found") end
                if skip[rec.id] and not rerolled then
                    rerolled = true
                    return roll()
                end
                Store.holdManga(rec)
                local recent = _random.recent
                recent[#recent + 1] = rec.id
                while #recent > M.RANDOM_RECENT do table.remove(recent, 1) end
                queueCovers(coversFor({ rec }), "random:" .. tostring(rec.id))
                finish(rec)
            end,
        })
    end
    roll()
end

-- spec() -> the source spec registered with lib/bookshelf_sources.
function M.spec()
    local function UI() return require("lib/bookshelf_mangadex_ui") end
    return {
        api = 1,
        label = function() return _("MangaDex") end,
        available = function() return M.enabled() end,
        fetch = function(source, drill, offset, limit) return M.fetch(source, drill, offset, limit) end,
        open_folder = function(rec) return rec.drill end,
        spines = true,
        remote_prefix = M.PREFIX,
        open = function(book, ctx) return M.open(book, ctx) end,
        info = function(book, ctx) return UI().chapterDialog(book, ctx) end,
        detail = function(book, ctx) return UI().detail(book, ctx) end,
        local_detail = function(book, ctx) return UI().localDetail(book, ctx) end,
        shelf_name = function(source) return UI().shelfName(source) end,
        search = function(source, ctx) return UI().openSearch(source, ctx) end,
        search_anywhere = function(query, ctx) return UI().searchAnywhere(query, ctx) end,
        folder_info = function(rec, ctx) return UI().folderDialog(rec, ctx) end,
        refresh = function(source, drill, done) return M.refresh(source, drill, done) end,
        pick = function(draft, done) return UI().pick(draft, done) end,
        editor_rows = function(draft) return UI().editorRows(draft) end,
        empty = function(source, drill) return M.empty(source, drill) end,
        invalidate = function(filepath) return M.invalidate(filepath) end,
        owns = function(book) return type(book) == "table" and (book.md_chapter ~= nil or book.md_volume_book == true or book.md_skeleton == true) end,
        new_shelf = function(draft) M.shelfDefaults(draft) end,
    }
end

-- shelfDefaults(tab) -- a new MangaDex shelf's look on Spines: every book
-- faces out (manga sell on their covers, and a chapter's spine carries
-- little), one height for every book (a wide chapter cover stands as tall as
-- a volume) and each title a series box with its cover on the front (every
-- chapter of a title is one book; the title is the series). Only what the
-- shelf has not set itself.
function M.shelfDefaults(tab)
    if tab.series_boxes == nil then tab.series_boxes = true end
    if tab.spine_face_out == nil then tab.spine_face_out = "all" end
    if tab.spine_same_size == nil then tab.spine_same_size = "height" end
end

-- Tests.
function M._reset()
    _tags = nil
    _failed, _at_home, _progress_job = {}, {}, nil
    _held_awake, _walk_dirty, _memo, _changed_pending = false, false, {}, false
    _queued_paths, _pace_ready = {}, false
    _sync_busy, _sync_at = false, 0
    _statuses = { map = nil, at = 0, busy = false, cbs = {} }
    _saved_statuses = nil
    _random = { total = nil, recent = {}, busy = false, seq = 0 }
    _online_at, _online = 0, false
    _last_lock = false
    require("lib/bookshelf_mangadex_txt")._reset()
end
function M._setOnline(v) _online_at, _online = math.huge, v end

return M
