--[[
bookshelf_mangadex_work.lua -- the work a MangaDex task does, run inside a
forked child by lib/bookshelf_mangadex_jobs. Each worker is
  Work.<kind>(args, progress) -> result, err, detail
blocking, plain data in and out. progress(fraction, text) reports back to
the UI process. detail, when there is one, says more about err for the
reader (a download's "no_dir": the folder that could not be made, and why).

Signed-in work carries args.auth = { client_id, client_secret, refresh,
access, access_exp }. A worker refreshes an expired access token itself and
hands the new tokens back as result.auth, for the UI process to keep.
]]

local A = require("lib/bookshelf_mangadex_api")
local Net = require("lib/bookshelf_mangadex_net")

local W = {}

-- How much of a reader's own list is fetched (titles), and of one manga's
-- chapters (feed pages of 500).
W.OWN_LIST_CAP = 500
W.FEED_PAGES_CAP = 10

local function now() return os.time() end

-- ── Sign-in ───────────────────────────────────────────────────────────────

local function tokensFrom(data, auth)
    return {
        client_id = auth.client_id, client_secret = auth.client_secret,
        access = data.access_token,
        access_exp = now() + (tonumber(data.expires_in) or 900) - 30,
        refresh = data.refresh_token or auth.refresh,
    }
end

-- token(args) -> access token or nil, err. Refreshes when needed; the new
-- tokens go on args._auth_update for the worker to return.
local function token(args)
    local auth = args.auth
    if type(auth) ~= "table" then return nil, "auth" end
    if auth.access and (auth.access_exp or 0) > now() then return auth.access end
    if not (auth.refresh and auth.client_id and auth.client_secret) then return nil, "auth" end
    local data, err = Net.token{
        { "grant_type", "refresh_token" }, { "refresh_token", auth.refresh },
        { "client_id", auth.client_id }, { "client_secret", auth.client_secret },
    }
    -- The refresh token ran out (MangaDex keeps them for weeks, not for
    -- ever): sign in again with the saved details rather than ask for them.
    if not data and err == "auth" and auth.username and auth.password then
        data, err = Net.token{
            { "grant_type", "password" },
            { "username", auth.username }, { "password", auth.password },
            { "client_id", auth.client_id }, { "client_secret", auth.client_secret },
        }
    end
    if not data then return nil, err end
    local fresh = tokensFrom(data, auth)
    -- Kept for a second refresh in the same task; the UI process merges
    -- what comes back with what it saved, never storing it twice.
    fresh.username, fresh.password = auth.username, auth.password
    args.auth, args._auth_update = fresh, fresh
    return fresh.access
end

-- Not worth a note: no answer, slow down, nothing there.
local PASSING = { offline = true, ratelimited = true, not_found = true }

-- note(args, url, opts, why, code, rid) -- a signed-in call MangaDex refused,
-- kept for the UI process to log (jobs.lua: crash.log, where a reader can
-- find it and paste it): the endpoint with its ids masked, MangaDex's reason,
-- the HTTP status, its request id, and the token's shape (Net.tokenShape,
-- never the token). The first in a task. Issue 642: "Invalid token sub
-- format" on every shelf, and nothing in crash.log to say why.
local UUID_ANY = "%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x"
local function note(args, url, opts, why, code, rid)
    -- No status: nothing reached MangaDex (Net.api's hold after an IP ban).
    if args._diag or PASSING[why] or code == nil then return end
    local path = (url:match("^https://[^/]+(/[^?]*)") or "?"):gsub(UUID_ANY, ":id")
    local method = opts.method or ((opts.json or opts.form) and "POST" or "GET")
    args._diag = string.format("%s %s: %s, HTTP %s, request %s, %s", method, path, tostring(why),
        tostring(code or "?"), tostring(rid or "?"), Net.tokenShape(opts.token))
end

-- api(args, url, opts) -> data, err; signed in when args.auth is given. An
-- access token the server no longer takes is refreshed once.
local function api(args, url, opts)
    opts = opts or {}
    if not args.auth then return Net.api(url, opts) end
    local tok, err = token(args)
    if not tok then return nil, err end
    opts.token = tok
    local data, why, code, rid = Net.api(url, opts)
    if why == "auth" and args.auth.refresh then
        args.auth.access = nil
        tok, err = token(args)
        if not tok then return nil, err end
        opts.token = tok
        data, why, code, rid = Net.api(url, opts)
    end
    if not data then note(args, url, opts, why, code, rid) end
    return data, why
end

local function withAuth(args, result)
    if type(result) == "table" and args._auth_update then result.auth = args._auth_update end
    return result
end

-- login(args) -> { auth, username }
function W.login(args)
    local data, err = Net.token{
        { "grant_type", "password" },
        { "username", args.username or "" }, { "password", args.password or "" },
        { "client_id", args.client_id or "" }, { "client_secret", args.client_secret or "" },
    }
    if not data then return nil, err end
    local auth = tokensFrom(data, args)
    local me_url, me_opts = A.API .. "/user/me", { token = auth.access }
    local me, why, code, rid = Net.api(me_url, me_opts)
    if not me then
        note(args, me_url, me_opts, why, code, rid)
        -- A token MangaDex's own API refuses straight after its sign-in
        -- server gave it out (issue 642, "Invalid token sub format") is no
        -- sign-in: said now, with MangaDex's reason, rather than "Signed in"
        -- and every shelf failing after. Only a definite refusal: a 401, or
        -- MangaDex's own error on a 400 or 200. A 403 may be an IP ban, and
        -- a 5xx, no answer or a page that is not MangaDex's (a 400 with no
        -- reason, a 200 that is not JSON) passing trouble: those sign in as
        -- before, under the name typed.
        local said = type(why) == "string" and why ~= "bad_response" and not why:match("^http ")
        if code == 401 then
            return nil, "refused: HTTP 401"
        elseif (code == 400 or code == 200 or code == 201) and said then
            return nil, "refused: " .. why
        end
    end
    local name = me and type(me.data) == "table" and type(me.data.attributes) == "table"
        and A.str(me.data.attributes.username) or args.username
    return { auth = auth, username = name }
end

-- ── Lists ─────────────────────────────────────────────────────────────────

local function allowed(rec, args)
    local ok = {}
    for _i, r in ipairs(A.ratingsFor(args.rating)) do ok[r] = true end
    if rec.rating and not ok[rec.rating] then return false end
    if args.no_long_strip and rec.long_strip then return false end
    return true
end

-- byIds(args, ids) -> manga records for ids, in the ids' order.
local function byIds(args, ids, progress)
    local out, found = {}, {}
    for i = 1, #ids, 100 do
        local slice = {}
        for j = i, math.min(i + 99, #ids) do slice[#slice + 1] = ids[j] end
        local url = A.mangaListUrl({ list = "popular" }, {
            ids = slice, rating = args.rating, no_long_strip = args.no_long_strip, lang = args.lang,
        }, 0, #slice)
        local data, err = Net.api(url)
        if not data then return nil, err end
        for _k, rec in ipairs((A.mangaList(data, args.lang))) do found[rec.id] = rec end
        if progress then progress(math.min(1, (i + 99) / #ids)) end
    end
    for _i, id in ipairs(ids) do
        if found[id] then out[#out + 1] = found[id] end
    end
    return out
end

-- list(args) -> { items = {manga}, total, complete }
--   args.source  the shelf's source table
--   args.offset, args.limit  for a catalogue list (paged)
-- A reader's own lists (follows, a reading status, an MDList) come whole, up
-- to OWN_LIST_CAP, with complete = true.
-- addScores(items) -- MangaDex's readers' rating and follows onto each
-- title: one request a hundred titles. A failure leaves them unscored.
local function addScores(items)
    for i = 1, #items, 100 do
        local ids = {}
        for j = i, math.min(i + 99, #items) do ids[#ids + 1] = items[j].id end
        local data = Net.api(A.statisticsUrl(ids))
        if not data then return end
        local st = A.statistics(data)
        for j = i, math.min(i + 99, #items) do
            local s = st[items[j].id]
            if s then items[j].score, items[j].follows = s.score, s.follows end
        end
    end
end
W._addScores = addScores

local listItems
function W.list(args, progress)
    local res, err = listItems(args, progress)
    if type(res) == "table" and type(res.items) == "table" and #res.items > 0 then
        addScores(res.items)
    end
    return res, err
end

listItems = function(args, progress)
    local source = args.source or {}
    local kind = source.list
    if kind == "follows" then
        local items = {}
        local offset, total = 0, nil
        repeat
            local data, err = api(args, A.followsUrl(offset, 100))
            if not data then return nil, err end
            local page, t = A.mangaList(data, args.lang)
            total = t
            for _i, rec in ipairs(page) do
                if allowed(rec, args) then items[#items + 1] = rec end
            end
            offset = offset + 100
            if progress and total > 0 then progress(math.min(1, offset / total)) end
        until offset >= total or offset >= W.OWN_LIST_CAP or #page == 0
        return withAuth(args, { items = items, total = #items, complete = true })
    elseif kind == "status" then
        local data, err = api(args, A.statusUrl(source.status or "reading"))
        if not data then return nil, err end
        local ids = {}
        for id in pairs(A.statuses(data)) do ids[#ids + 1] = id end
        table.sort(ids)
        while #ids > W.OWN_LIST_CAP do table.remove(ids) end
        local items, e2 = byIds(args, ids, progress)
        if not items then return nil, e2 end
        table.sort(items, function(a, b) return a.title:lower() < b.title:lower() end)
        return withAuth(args, { items = items, total = #items, complete = true })
    elseif kind == "updates" then
        -- The newest chapters of every followed title; the titles with any
        -- not read yet, in the order their newest chapter came out, and how
        -- many new ones each has.
        local data, err = api(args, A.followsFeedUrl(args.lang, 100))
        if not data then return nil, err end
        local order, per = {}, {}
        for _i, c in ipairs(type(data.data) == "table" and data.data or {}) do
            local ch = A.chapter(c)
            if ch and ch.manga_id then
                if not per[ch.manga_id] then per[ch.manga_id] = {}; order[#order + 1] = ch.manga_id end
                local list = per[ch.manga_id]
                list[#list + 1] = ch.id
            end
        end
        if #order == 0 then return withAuth(args, { items = {}, total = 0, complete = true }) end
        local read = {}
        local rd = api(args, A.readMarkersBatchUrl(order))
        if rd then read = A.readGrouped(rd) end
        local keep, counts = {}, {}
        for _i, mid in ipairs(order) do
            local n = 0
            for _j, cid in ipairs(per[mid]) do
                if not (read[mid] and read[mid][cid]) then n = n + 1 end
            end
            if n > 0 then keep[#keep + 1] = mid; counts[mid] = n end
        end
        local items, e2 = byIds(args, keep, progress)
        if not items then return nil, e2 end
        for _i, m in ipairs(items) do m.new_chapters = counts[m.id] end
        return withAuth(args, { items = items, total = #items, complete = true })
    elseif kind == "related" then
        -- The title's own list of them, in the order given (relationOrder).
        local ids, rel = {}, {}
        for _i, r in ipairs(type(source.related) == "table" and source.related or {}) do
            if type(r) == "table" and A.isId(r.id) and not rel[r.id] then
                ids[#ids + 1], rel[r.id] = r.id, r.rel
            end
        end
        while #ids > W.OWN_LIST_CAP do table.remove(ids) end
        local items, e2 = byIds(args, ids, progress)
        if not items then return nil, e2 end
        for _i, m in ipairs(items) do m.relation = rel[m.id] end
        return withAuth(args, { items = items, total = #items, complete = true })
    elseif kind == "mdlist" then
        if not source.list_id then return nil, "not_found" end
        local data, err = api(args, A.listUrl(source.list_id))
        if not data then return nil, err end
        local ids, name = A.listMangaIds(data)
        while #ids > W.OWN_LIST_CAP do table.remove(ids) end
        local items, e2 = byIds(args, ids, progress)
        if not items then return nil, e2 end
        return withAuth(args, { items = items, total = #items, complete = true, name = name })
    end
    local offset = args.offset or 0
    local limit = args.limit or 30
    if offset + limit > A.WINDOW then limit = A.WINDOW - offset end
    if limit <= 0 then return { items = {}, total = offset } end
    local url = A.mangaListUrl(source, {
        lang = args.lang, rating = args.rating, no_long_strip = args.no_long_strip,
    }, offset, limit)
    if not url then return nil, "bad_list" end
    local data, err = Net.api(url)
    if not data then return nil, err end
    local items, total = A.mangaList(data, args.lang)
    return { items = items, total = math.min(total, A.WINDOW), offset = offset }
end

-- manga(args) -> { chapters, volume_covers, read }
--   args.manga_id, args.lang; args.auth for read markers
-- Every readable chapter in the reader's language, one upload each, with
-- the volume covers to dress them in.
function W.manga(args, progress)
    local raw, offset, total = {}, 0, nil
    local pages = 0
    repeat
        local data, err = Net.api(A.feedUrl(args.manga_id, { lang = args.lang }, offset))
        if not data then return nil, err end
        for _i, c in ipairs(type(data.data) == "table" and data.data or {}) do
            local ch = A.chapter(c)
            if ch then raw[#raw + 1] = ch end
        end
        total = tonumber(data.total) or #raw
        offset = offset + A.FEED_LIMIT
        pages = pages + 1
        if progress and total > 0 then progress(math.min(0.8, 0.8 * offset / total)) end
    until offset >= total or pages >= W.FEED_PAGES_CAP
    local chapters = A.pickChapters(raw)
    local covers = {}
    local cdata = Net.api(A.coversUrl(args.manga_id))
    if cdata then covers = A.volumeCovers(cdata, args.lang) end
    local read
    if args.auth then
        local rdata = api(args, A.readMarkersUrl(args.manga_id))
        if rdata then read = A.readMarkers(rdata) end
    end
    if progress then progress(1) end
    -- uploads: the feed's total, as a probe counts (readable).
    return withAuth(args, { chapters = chapters, volume_covers = covers, read = read, uploads = total })
end

-- probe(args) -> { [manga_id] = { readable = n, chapters = {...} } }
--   args.ids, args.lang, args.limit (1: is there anything to read?; up to
--   100: the first chapters too, for a title's box set on Spines)
-- MangaDex lists a title as having chapters when they are only links to a
-- publisher's site (licensed titles), and a catalogue cannot filter those
-- out. One small request per title, links left out, answers it.
W.PROBE_KEEP = 40   -- chapters a probe keeps for a box set (its first ones)

-- slim(ch) -> just what a box set's spine needs, so a probe's answer (kept
-- on disk for every title on a shelf) stays small.
local function slim(ch)
    return { id = ch.id, chapter = ch.chapter, volume = ch.volume, title = ch.title, pages = ch.pages }
end
W.slim = slim

function W.probe(args, progress)
    local out = {}
    local ids = args.ids or {}
    local limit = args.limit or 1
    for i, id in ipairs(ids) do
        local data, err = Net.api(A.feedUrl(id, { lang = args.lang, limit = limit, bare = true }, 0))
        if data then
            local raw = {}
            for _j, c in ipairs(type(data.data) == "table" and data.data or {}) do
                local ch = A.chapter(c)
                if ch then raw[#raw + 1] = ch end
            end
            -- Oldest first, so the first chapter is here even when only one
            -- was asked for: where the title starts (A.PARTWAY_FROM).
            local entry = { readable = tonumber(data.total) or #raw, first = A.firstChapter(raw) }
            if limit > 1 then
                local picked = A.pickChapters(raw)
                local keep = {}
                for k = 1, math.min(W.PROBE_KEEP, #picked) do keep[k] = slim(picked[k]) end
                entry.chapters = keep
                entry.complete = (tonumber(data.total) or 0) <= limit and #picked <= W.PROBE_KEEP
                entry.count = entry.complete and #picked or nil
            end
            out[id] = entry
        elseif err == "ratelimited" or err == "offline" then
            -- Stop: MangaDex asked us to (and holds every lane), or the
            -- connection went. What was answered so far still counts.
            out._stopped = err
            break
        else
            -- A title the feed refuses (gone, or an error): remembered for
            -- a while, so it is not asked again on every redraw.
            out[id] = { failed = true }
        end
        if progress then progress(i / #ids) end
    end
    return out
end

-- coverLook(path) -> { r, g, b, aspect } | nil: a fresh cover's spine
-- colour and shape, sampled here in the child so the shelf never decodes
-- it just for that (SpineShelf.sampleCoverFile / noteCoverLook).
function W.coverLook(path)
    local ok, look = pcall(function()
        local r, g, b, a = require("lib/bookshelf_spine_shelf").sampleCoverFile(path)
        if not r then return nil end
        local function round(v) return math.floor(v + 0.5) end
        return { round(r), round(g), round(b), a and math.floor(a * 10000 + 0.5) / 10000 }
    end)
    return ok and look or nil
end

-- covers(args) -> { [path] = true | { r, g, b, aspect } } for each
-- { url, path } fetched (or already there); a table for a cover fetched
-- now, holding its sampled look.
function W.covers(args, progress)
    local done = {}
    local list = args.list or {}
    for i, c in ipairs(list) do
        local f = io.open(c.path, "rb")
        if f then
            f:close()
            done[c.path] = true
        else
            local parent = c.path:match("^(.*)/[^/]+$")
            if parent then W._mkdir(parent) end
            local ok, info = Net.fetchFile(c.url, c.path, { total_timeout = 30, light = true })
            if ok and W.imageKind(c.path) then
                done[c.path] = W.coverLook(c.path) or true
            else
                os.remove(c.path)
                if info and info.err == "ratelimited" then break end
            end
        end
        if progress then progress(i / #list) end
    end
    return done
end

-- ── Reader actions ────────────────────────────────────────────────────────

-- markRead(args) -> {} ; args.manga_id, args.read = {ids}, args.unread = {ids}
function W.mark_read(args)
    -- No ?updateHistory=true: MangaDex turned reading history off and
    -- answers 400 ("Persistent history is temporarily disabled") to any
    -- request that asks for it, read marks and all. An empty list is left
    -- out rather than sent: an empty Lua table encodes as {} not [].
    local body = {}
    if args.read and #args.read > 0 then body.chapterIdsRead = args.read end
    if args.unread and #args.unread > 0 then body.chapterIdsUnread = args.unread end
    if next(body) == nil then return withAuth(args, {}) end
    local data, err = api(args, A.readMarkersUrl(args.manga_id), { method = "POST", json = body })
    if not data then return nil, err end
    return withAuth(args, {})
end

-- set_status(args) -> {} ; args.status nil removes it.
function W.set_status(args)
    local body = { status = args.status or nil }
    if not args.status then
        -- JSON null: the API's way to clear a status.
        local ok, rapidjson = pcall(require, "rapidjson")
        body.status = ok and rapidjson.null or nil
    end
    local data, err = api(args, A.API .. "/manga/" .. A.urlEncode(args.manga_id) .. "/status",
        { method = "POST", json = body })
    if not data then return nil, err end
    return withAuth(args, {})
end

-- follow(args) -> {} ; args.follow true follows, false unfollows.
function W.follow(args)
    local data, err = api(args, A.API .. "/manga/" .. A.urlEncode(args.manga_id) .. "/follow",
        { method = args.follow and "POST" or "DELETE", json = args.follow and {} or nil })
    if not data then return nil, err end
    return withAuth(args, {})
end

-- manga_state(args) -> { status, following } for the signed-in reader.
function W.manga_state(args)
    local s, serr = api(args, A.API .. "/manga/" .. A.urlEncode(args.manga_id) .. "/status")
    -- Signed out, offline or slowed down: say so, rather than report "no
    -- status, not following", which reads as true.
    if not s then return nil, serr end
    local _f, ferr = api(args, A.API .. "/user/follows/manga/" .. A.urlEncode(args.manga_id))
    if ferr and ferr ~= "not_found" then return nil, ferr end
    return withAuth(args, {
        status = s and A.str(s.status) or nil,
        following = ferr == nil,
    })
end

-- library(args) -> { status, followed } ; args.manga_id, args.want
-- ("plan_to_read" or "reading"): brings the title's library status up to
-- want, and follows it. A status the reader chose on MangaDex is never
-- lowered or replaced: completed, on hold, dropped and re-reading stay, and
-- reading stays reading when want is plan_to_read.
local RANK = { plan_to_read = 1, reading = 2 }
function W.library(args)
    local s, err = api(args, A.API .. "/manga/" .. A.urlEncode(args.manga_id) .. "/status")
    if not s then return nil, err end
    local cur = A.str(s.status)
    local status = cur
    if RANK[args.want] and (cur == nil or (RANK[cur] and RANK[cur] < RANK[args.want])) then
        local ok, e2 = api(args, A.API .. "/manga/" .. A.urlEncode(args.manga_id) .. "/status",
            { method = "POST", json = { status = args.want } })
        if not ok then return nil, e2 end
        status = args.want
    end
    local _f, ferr = api(args, A.API .. "/user/follows/manga/" .. A.urlEncode(args.manga_id))
    local followed = ferr == nil
    if ferr == "not_found" then
        local ok = api(args, A.API .. "/manga/" .. A.urlEncode(args.manga_id) .. "/follow",
            { method = "POST", json = {} })
        followed = ok ~= nil
    end
    return withAuth(args, { status = status, followed = followed })
end

-- tags(args) -> { list = { { id, name, group } } }: the genre picker's.
function W.tags(args)
    local data, err = Net.api(A.tagsUrl())
    if not data then return nil, err end
    return { list = A.tags(data) }
end

-- statuses(args) -> { map = { [manga_id] = status } }: every reading status
-- the signed-in reader gave.
function W.statuses(args)
    local data, err = api(args, A.allStatusesUrl())
    if not data then return nil, err end
    return withAuth(args, { map = A.statuses(data) })
end

-- ── Downloads ─────────────────────────────────────────────────────────────

-- imageKind(path) -> "jpg" / "png" / "gif" / "webp", or nil for anything
-- KOReader cannot show (AVIF, HEIC, an error page).
function W.imageKind(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local head = f:read(12) or ""
    f:close()
    if head:sub(1, 3) == "\255\216\255" then return "jpg" end
    if head:sub(1, 8) == "\137PNG\r\n\26\n" then return "png" end
    if head:sub(1, 4) == "GIF8" then return "gif" end
    if head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then return "webp" end
    return nil
end

-- mkdir(path) -> true, or nil, the folder that could not be made, and the
-- system's reason (lfs.mkdir's, e.g. "Read-only file system"). The folder
-- and its missing parents are made top down. Each folder is still tried
-- when a parent failed, as it always was, but the one named is the first
-- that could not be made: an SD card that is not mounted, or mounted
-- read-only, reads as the card's folder, not as the title folder that
-- failed after it for want of a parent. A folder that is there after its
-- mkdir failed (another task made it meanwhile) counts as made. Without
-- lfs, mkdir -p says nothing back: the folder asked for, and no reason.
local function mkdir(path)
    -- Trailing slashes off (the root kept): a home folder set by hand can
    -- end in one, which leaves a "//" in the download folder's path, and the
    -- parent match below finds no parent for a level ending in "/". The
    -- climb would stop there and name that level, not the first one missing
    -- above it (an SD card's mount point).
    path = path:gsub("(.)/+$", "%1")
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok and lfs then
        if lfs.attributes(path, "mode") == "directory" then return true end
        local parent = path:match("^(.*)/[^/]+$")
        local made_parent, failed, why = true, nil, nil
        if parent and parent ~= "" then made_parent, failed, why = mkdir(parent) end
        local made, err = lfs.mkdir(path)
        if made or lfs.attributes(path, "mode") == "directory" then return true end
        if not made_parent then return nil, failed, why end
        return nil, path, err
    end
    local rc = os.execute("mkdir -p " .. require("lib/bookshelf_http").shellQuote(path))
    if rc == 0 or rc == true then return true end   -- 5.1 gives the status, 5.2+ true
    return nil, path
end
W._mkdir = mkdir

-- madeDir(path) -> true, or nil, "no_dir" and what the reader is told about
-- it: { dir = the folder that could not be made, reason = the system's }.
local function madeDir(path)
    local ok, failed, why = mkdir(path)
    if ok then return true end
    return nil, "no_dir", { dir = failed or path, reason = why }
end

local function rmtree(dir)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok and lfs) or lfs.attributes(dir, "mode") ~= "directory" then return end
    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." then os.remove(dir .. "/" .. name) end
    end
    lfs.rmdir(dir)
end
W._rmtree = rmtree

-- _zip(dest, files, comic_info) -> true or nil, err. files = { {name, path} }.
-- Stored, not compressed: the pages are JPEG/PNG already, and a stored CBZ
-- opens faster on a slow reader.
function W._zip(dest, files, comic_info)
    local ok_a, Archiver = pcall(require, "ffi/archiver")
    if not (ok_a and Archiver and Archiver.Writer) then return nil, "no_zip" end
    local w = Archiver.Writer:new{}
    if not w:open(dest, "zip") then return nil, "zip: " .. tostring(w.err) end
    if w.setZipCompression then w:setZipCompression("store") end
    local t = os.time()
    if comic_info then w:addFileFromMemory("ComicInfo.xml", comic_info, t) end
    for _i, f in ipairs(files) do
        local fh = io.open(f.path, "rb")
        if not fh then w:close() return nil, "missing page" end
        local bytes = fh:read("*a")
        fh:close()
        if not w:addFileFromMemory(f.name, bytes, t) then
            local e = w.err
            w:close()
            return nil, "zip: " .. tostring(e)
        end
    end
    w:close()
    return true
end

-- download(args) -> { path, pages, bytes, at_home }
--   args.chapter, args.manga   records
--   args.dir, args.file_name   where the CBZ goes
--   args.data_saver            smaller pages
--   args.at_home_wait          seconds to wait first (the 40/min budget)
-- Pages land in a hidden folder beside the CBZ and are kept if the job is
-- stopped, so trying again picks up where it stopped. The CBZ appears
-- complete or not at all.
-- fetchPages(ch, work, prefix, data_saver, on_page) -> files, at_home calls
-- | nil, err. One chapter's pages into the work folder, named prefix..NNN,
-- each kept if it is already there (a download that stopped carries on).
-- on_page(i, n) after each page.
local function fetchPages(ch, work, prefix, data_saver, on_page)
    local at_home_calls = 0
    local urls, base
    local function server()
        at_home_calls = at_home_calls + 1
        local data, err = Net.api(A.atHomeUrl(ch.id))
        if not data then return nil, err end
        local u, b = A.pageUrls(data, data_saver)
        if not u then return nil, b end
        urls, base = u, b
        return true
    end
    local ok, err = server()
    if not ok then return nil, err end
    local files = {}
    local n = #urls
    local i = 1
    local failures = 0
    while i <= n do
        local url = urls[i]
        local ext = (url:match("%.(%a+)$") or "jpg"):lower()
        local name = string.format("%s%03d.%s", prefix, i, ext)
        local path = work .. "/" .. name
        local have = W.imageKind(path)
        if not have then
            local got, info = Net.fetchFile(url, path)
            if A.needsReport(base) then Net.report(url, got, info) end
            if got and not W.imageKind(path) then
                os.remove(path)
                return nil, "format"
            end
            if not got then
                failures = failures + 1
                if failures > 3 then return nil, info.err or "page" end
                -- A node that failed: ask MangaDex for another (it may be
                -- the same one; it learns from the report either way).
                if at_home_calls >= 3 then return nil, info.err or "page" end
                Net._sleep(2)
                ok, err = server()
                if not ok then return nil, err end
                n = #urls
                i = i - 1
            end
        end
        if i >= 1 and W.imageKind(path) then
            files[#files + 1] = { name = name, path = path }
        end
        i = i + 1
        if on_page then on_page(math.min(i - 1, n), n) end
    end
    -- A retry that came round again may have listed a page twice.
    local seen, unique = {}, {}
    for _i, f in ipairs(files) do
        if not seen[f.name] then seen[f.name] = true; unique[#unique + 1] = f end
    end
    table.sort(unique, function(a, b) return a.name < b.name end)
    return unique, at_home_calls
end

-- fileSize(path) -> the written file's size, or nil.
local function fileSize(path)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok and lfs then return tonumber(lfs.attributes(path, "size")) end
    local f = io.open(path, "rb")
    if not f then return nil end
    local sz = f:seek("end")
    f:close()
    return sz
end

-- fetchCover(args, work) -> { name, path } of the cover put first in the
-- file (args.cover_url), or nil: a cover that will not come down leaves the
-- book without it rather than failing the download. Named to sort before
-- every page ("c001_001.jpg"). Whole volumes only (embedCoverUrl).
local function fetchCover(args, work)
    if type(args.cover_url) ~= "string" then return nil end
    local ext = (args.cover_url:match("%.(%a+)$") or "jpg"):lower()
    local name = "000_cover." .. ext
    local path = work .. "/" .. name
    if not W.imageKind(path) then
        local got = Net.fetchFile(args.cover_url, path, { total_timeout = 30 })
        if not (got and W.imageKind(path)) then os.remove(path) return nil end
    end
    return { name = name, path = path }
end
W._fetchCover = fetchCover

local function finishZip(args, files, info)
    local dest = args.dir .. "/" .. args.file_name
    local part = dest .. ".part"
    local zok, zerr = W._zip(part, files, info)
    if not zok then os.remove(part) return nil, zerr end
    os.remove(dest)
    if not os.rename(part, dest) then os.remove(part) return nil, "rename failed" end
    return dest
end

function W.download(args, progress)
    local ch, manga = args.chapter or {}, args.manga or {}
    if (args.at_home_wait or 0) > 0 then Net._sleep(args.at_home_wait) end
    local made, err, detail = madeDir(args.dir)
    if not made then return nil, err, detail end
    local work = args.dir .. "/.mangadex-" .. tostring(ch.id) .. ".part"
    made, err, detail = madeDir(work)
    if not made then return nil, err, detail end
    local files, calls = fetchPages(ch, work, "", args.data_saver, function(i, n)
        if progress then progress(0.95 * i / n, ch.id) end
    end)
    if not files then return nil, calls end
    local dest, zerr = finishZip(args, files, A.comicInfo(manga, ch))
    if not dest then return nil, zerr end
    rmtree(work)
    if progress then progress(1, ch.id) end
    return { path = dest, pages = #files, at_home = calls, bytes = fileSize(dest) }
end

-- A volume asks the at-home endpoint once per chapter; Net.api spaces those
-- calls to under its 40 a minute (Net.AT_HOME_GAP_S).

-- download_volume(args) -> { path, pages, ranges, at_home, bytes } ; a whole volume
-- as one book, its chapters one after another.
--   args.chapters  the volume's chapters, in reading order
--   args.manga, args.volume, args.dir, args.file_name, args.data_saver
-- ranges: { { id, chapter, title, start, last } } the pages each chapter
-- took, for the book's table of contents and for marking chapters read.
function W.download_volume(args, progress)
    local manga, chapters = args.manga or {}, args.chapters or {}
    if #chapters == 0 then return nil, "no_pages" end
    if (args.at_home_wait or 0) > 0 then Net._sleep(args.at_home_wait) end
    local made, err, detail = madeDir(args.dir)
    if not made then return nil, err, detail end
    local work = args.dir .. "/.mangadex-vol-" .. tostring(manga.id) .. "-" .. tostring(args.volume) .. ".part"
    made, err, detail = madeDir(work)
    if not made then return nil, err, detail end
    local total = 0
    for _i, ch in ipairs(chapters) do total = total + math.max(1, tonumber(ch.pages) or 1) end
    local done_before = 0
    local all, ranges, calls_total, groups, seen_g = {}, {}, 0, {}, {}
    -- The cover first, when asked for: every chapter's pages come after it,
    -- and its ranges (the table of contents, read marks) say so.
    local cover = fetchCover(args, work)
    if cover then all[1] = cover end
    for k, ch in ipairs(chapters) do
        local weight = math.max(1, tonumber(ch.pages) or 1)
        local files, calls = fetchPages(ch, work, string.format("c%03d_", k), args.data_saver, function(i, n)
            if progress then progress(0.95 * (done_before + weight * i / n) / total, ch.id) end
        end)
        if not files then return nil, calls end
        calls_total = calls_total + calls
        local start = #all + 1
        for _j, f in ipairs(files) do all[#all + 1] = f end
        ranges[#ranges + 1] = { id = ch.id, chapter = ch.chapter, title = ch.title,
                                start = start, last = #all }
        for _j, g in ipairs(ch.groups or {}) do
            if not seen_g[g] then seen_g[g] = true; groups[#groups + 1] = g end
        end
        done_before = done_before + weight
    end
    local info = A.comicInfo(manga, { title = args.title, volume = args.volume, pages = #all,
                                      groups = groups, lang = chapters[1].lang })
    local dest, zerr = finishZip(args, all, info)
    if not dest then return nil, zerr end
    rmtree(work)
    if progress then progress(1) end
    return { path = dest, pages = #all, ranges = ranges, at_home = calls_total, bytes = fileSize(dest) }
end

return W
