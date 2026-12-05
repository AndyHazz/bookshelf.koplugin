-- lib/bookshelf_opds_covers.lua
-- Disk cache for OPDS feed cover images, keyed by server + selected-URL hash.
-- A feed entry may carry both a full-size image link and a thumbnail link;
-- coverUrl below prefers the full-size image (thumbnails are typically only
-- ~100px, visibly soft on a high-DPI e-reader screen) and falls back to the
-- thumbnail when no image link is present. Fetching is a plain blocking loop
-- (CoverFetch.download per URL) run by the widget inside Trapper. Rendering
-- is NOT this module's job: a cached cover is exposed only as a PATH
-- (cachedPath below), which the repo attaches as book.cover_image_path --
-- the same external-cover mechanism Hardcover uses, rendered by SpineWidget
-- via ImageSource.loadImage (a cache-owned bb, never freed). This module
-- used to also hand back a decoded BlitBuffer (cachedCoverBB); that bb was
-- one-shot per the BIM convention, but the same OPDS record is painted
-- twice (grid cell + hero preview) and repainted on later network events, so
-- whichever widget painted first freed the bb out from under the other --
-- corruption on a real device. Removed rather than fixed: a one-shot-bb
-- factory sitting here just invites the same mistake again.
local M = {}

-- coverUrl(rec) -> url | nil
-- The URL this module fetches and caches for rec: the feed's full-size image
-- link when present, else its thumbnail link. Both cachePath and
-- fetchMissing (and the credentials gate) must agree on this choice --
-- hashing or downloading a different URL than the one the gate checked would
-- reintroduce the cross-host credential leak that gate exists to prevent.
local function coverUrl(rec)
    local o = rec and rec.opds
    return o and (o.image_url or o.thumbnail_url)
end

function M.cacheDir()
    local DataStorage = require("datastorage")
    return require("lib/bookshelf_paths").cacheFile("covers/opds")
end

-- The catalog a record came from: the server key its OPDS://<key>/ path
-- carries, which also names its folder in the cache.
local function serverOf(rec)
    return type(rec) == "table" and type(rec.filepath) == "string"
        and rec.filepath:match("^OPDS://([^/]+)/") or nil
end

function M.cachePath(rec)
    local url = coverUrl(rec)
    if not url then return nil end
    if type(rec.filepath) ~= "string" then return nil end
    local OpdsSource = require("lib/bookshelf_opds_source")
    local server = serverOf(rec) or "unknown"
    return M.cacheDir() .. "/" .. server .. "/"
        .. OpdsSource.serverKey(url) .. ".img"
end

-- cachedPath(rec) -> path | nil
-- The cache path for rec's cover URL, but only when a file actually exists
-- there yet -- cachePath alone is a deterministic name, not a promise the
-- fetch has landed. Callers use this to decide whether to attach
-- cover_image_path (render now) vs. leave the record for fetchMissing.
function M.cachedPath(rec)
    local path = M.cachePath(rec)
    if not path then return nil end
    local lfs = require("libs/libkoreader-lfs")
    local ok_a, a = pcall(lfs.attributes, path)
    if not (ok_a and a and a.mode == "file") then return nil end
    return path
end

-- Credentials for the server a record came from, resolved from its own
-- OPDS://<server_key>/ path. A password-protected catalogue (Calibre-Web et al)
-- 401s an anonymous cover-image GET, so without these the covers never appear
-- at all. Memoised per pass: OpdsSource.servers() re-reads and re-parses the
-- stock plugin's opds.lua on every call, and a page is typically all one
-- server. Unknown key (server deleted, filepath not ours) -> download
-- anonymously rather than error; that is exactly the pre-existing behaviour.
--
-- Credentials only travel to the server's own origin: the selected cover URL
-- came from the feed's XML, which a hostile or misconfigured server could
-- point at a foreign host, and Basic auth must not follow it there.
local NO_CREDS = {}
local function credentialsFor(rec, cache)
    local key = type(rec.filepath) == "string"
        and rec.filepath:match("^OPDS://([^/]+)/") or nil
    if not key then return nil, nil end
    local hit = cache[key]
    if not hit then
        hit = NO_CREDS
        local ok_s, OpdsSource = pcall(require, "lib/bookshelf_opds_source")
        if ok_s and type(OpdsSource) == "table" then
            local ok_g, server = pcall(OpdsSource.getServer, key)
            if ok_g and type(server) == "table" then
                hit = { user = server.username, password = server.password, url = server.url }
            end
        end
        cache[key] = hit
    end
    local url = coverUrl(rec)
    local ok_f, OpdsFeed = pcall(require, "lib/bookshelf_opds_feed")
    if not (ok_f and hit.url and url and OpdsFeed.sameOrigin(hit.url, url)) then
        return nil, nil
    end
    return hit.user, hit.password
end

-- How long a cover-fetch pass may hold the main loop. This runs serially and
-- uncancellably off a scheduleIn, so the defaults matter: CoverFetch's
-- socketutil LARGE pair is 10s block / 30s total, which for a full page of
-- slots against a server that accepts the connection but never answers is
-- minutes of frozen shelf after an ordinary page turn. Two bounds instead:
-- a tight per-request timeout (a cover image is at most a few hundred KB -
-- anything slower than this is not going to arrive usefully), and a
-- whole-batch deadline so the freeze is bounded no matter how many covers
-- are missing. Whatever the budget cuts off is simply retried by the next
-- render of the same page, and the on-disk cache means each pass starts
-- where the last one stopped.
M.THUMB_BLOCK_TIMEOUT = 5
M.THUMB_TOTAL_TIMEOUT = 10
-- Whole-batch deadline. Now only ever reached via the detail-modal's on-tap
-- fetch of a SINGLE cover (the shelf no longer bulk-downloads covers), so the
-- generous bound just lets one user-requested cover finish.
M.BATCH_BUDGET        = 20

-- Interim bound on the on-disk cache.
--
-- Nothing bounded this directory before: one full-size cover image per entry
-- the user ever looked at, never removed. (What used to empty it was an
-- accident -- the Cover tab's working-dir sweep, CoverApply.resetWorkingCache,
-- which owned the parent dir and recursed into this one. That now skips
-- opds/, which is why this needs a bound of its own: "cleared whenever the
-- user happens to close a book-detail modal" was never a policy.)
--
-- Deliberately dumb: total the files, and if they exceed the cap drop
-- oldest-by-mtime until they don't. mtime is "when it was downloaded", NOT
-- "when it was last looked at", so this evicts by age rather than by use --
-- a cover on a shelf the user opens daily is as evictable as one they saw
-- once. Slice 3 owns the real design (LRU on use, sharing the fetched_at
-- idiom the window store already carries); this exists so the dir cannot grow
-- without limit in the meantime.
M.CACHE_CAP_BYTES = 64 * 1024 * 1024

-- cacheFiles() -> files, total bytes, server dirs
-- Every file in the cache. Only ever looks at cacheDir()/<server>/<file> --
-- two levels, files only -- so nothing outside the OPDS cache can be reached,
-- let alone deleted, by the sweep or the clear below. Every lfs call is
-- pcall'd and a missing dir is simply an empty cache.
local function cacheFiles()
    local lfs = require("libs/libkoreader-lfs")
    local root = M.cacheDir()
    local files, total, dirs = {}, 0, {}
    local ok_root, iter, dobj = pcall(lfs.dir, root)
    if not ok_root then return files, total, dirs end
    for server in iter, dobj do
        if server ~= "." and server ~= ".." then
            local sub = root .. "/" .. server
            local ok_sub, siter, sdobj = pcall(lfs.dir, sub)
            if ok_sub then
                dirs[#dirs + 1] = sub
                for name in siter, sdobj do
                    if name ~= "." and name ~= ".." then
                        local path = sub .. "/" .. name
                        local ok_a, a = pcall(lfs.attributes, path)
                        if ok_a and type(a) == "table" and a.mode == "file" then
                            local size = a.size or 0
                            total = total + size
                            files[#files + 1] = { path = path, size = size,
                                                  mtime = a.modification or 0 }
                        end
                    end
                end
            end
        end
    end
    return files, total, dirs
end

-- Walk the cache and enforce CACHE_CAP_BYTES.
function M.sweepCache()
    local files, total = cacheFiles()
    if total <= M.CACHE_CAP_BYTES then return end
    table.sort(files, function(a, b) return a.mtime < b.mtime end)
    local dropped, freed = 0, 0
    for _i = 1, #files do
        if total <= M.CACHE_CAP_BYTES then break end
        local f = files[_i]
        local ok_rm, done = pcall(os.remove, f.path)
        if ok_rm and done then
            total = total - f.size
            freed = freed + f.size
            dropped = dropped + 1
        end
    end
    local ok_log, logger = pcall(require, "logger")
    if ok_log and logger then
        logger.dbg("[bookshelf] opds cover cache over cap: dropped", dropped,
                   "file(s),", freed, "bytes;", total, "bytes left")
    end
end

-- clearCache() -> how many files went
-- Empty the cache, for Settings > Clear cover cache (issue 637). A server can
-- change a cover behind a url that stays the same (calibre does), and this is
-- the reader's way to have every catalog cover downloaded again, whatever the
-- server does or does not say about it.
function M.clearCache()
    local files, _total, dirs = cacheFiles()
    local n = 0
    for _i = 1, #files do
        local ok_rm, done = pcall(os.remove, files[_i].path)
        if ok_rm and done then n = n + 1 end
    end
    local lfs = require("libs/libkoreader-lfs")
    for _i = 1, #dirs do pcall(lfs.rmdir, dirs[_i]) end
    return n
end

-- Explicit refreshes this session, per catalog (the server key above): when
-- the reader last asked for the catalog again, and which covers have been
-- fetched since. Memory only; a restart forgets them, which is fine, because
-- a refresh is a request for now, not a setting.
local _refreshes = {}

-- noteRefresh(server_key[, now])
-- The reader refreshed this catalog (a swipe down, or the "refresh the
-- library" action, which runs the same thing). Every cover of it on disk is
-- stale from here (isStale), so each is downloaded again the first time its
-- book is shown, on this page or one reached later. Issue 637: calibre keeps a
-- cover's url when the cover changes, so a cover cached under it was never
-- asked for again. The maintainer's choice was a plain "a refresh fetches
-- covers again" over reading the entries' <updated> stamps.
function M.noteRefresh(server_key, now)
    if type(server_key) ~= "string" or server_key == "" then return end
    _refreshes[server_key] = { at = now or os.time(), tried = {} }
end

-- isStale(rec) -> boolean
-- rec's cover is on disk, its catalog has been refreshed since it was
-- downloaded (the file's mtime is when it landed), and no fetch of it has
-- finished since that refresh. Never stale without a refresh this session.
--
-- A stale cover keeps its cover_image_path, so the old picture stays drawn
-- while the new one downloads; the download replaces the file in one rename
-- (CoverFetch.download), so a failed one leaves the old picture too.
function M.isStale(rec)
    local server = serverOf(rec)
    local r = server and _refreshes[server]
    if not r then return false end
    local path = M.cachePath(rec)
    if not path or r.tried[path] then return false end
    local lfs = require("libs/libkoreader-lfs")
    local ok_a, mtime = pcall(lfs.attributes, path, "modification")
    return (ok_a and type(mtime) == "number" and mtime < r.at) and true or false
end

-- noteTried(rec)
-- A fetch of rec's cover has finished, landed or not. Once per refresh: one
-- that landed is newer than the refresh anyway, and one that failed (offline,
-- server down) keeps its old file and is not asked for again until the next
-- refresh, rather than on every pass over its page. The mark also keeps a
-- clock set back after the refresh from making a fresh download look stale.
function M.noteTried(rec)
    local server = serverOf(rec)
    local r = server and _refreshes[server]
    if not r then return end
    local path = M.cachePath(rec)
    if path then r.tried[path] = true end
end

-- needsFetch(rec) -> boolean
-- Does this record have a cover worth downloading that is not on disk yet, or
-- is on disk but stale (isStale)?
-- Split out of fetchMissing so the caller can ask the question WITHOUT
-- spending the download: the shelf's stepwise cover pass drives its own loop
-- one record per tick and needs to skip cached records without paying a tick
-- for each, and the deadline in fetchMissing must only be charged against
-- records that were actually going to cost something.
function M.needsFetch(rec)
    local lfs = require("libs/libkoreader-lfs")
    local path = M.cachePath(rec)
    if not path then return false end
    local ok_a, a = pcall(lfs.attributes, path)
    if not (ok_a and a) then return true end
    return M.isStale(rec)
end

-- fetchOne(rec, creds) -> boolean (did bytes land)
-- ONE cover, blocking, no time budget of its own beyond the per-request
-- timeouts. `creds` is a caller-owned table memoising server lookups across
-- calls, so a run over many records of one catalog resolves it once.
--
-- The single download primitive: fetchMissing loops it under a deadline, and
-- the shelf's stepwise pass calls it once per tick. Both therefore agree on
-- which url a record's cover is and on the credential gate, which is the
-- agreement coverUrl's comment insists on -- two implementations is exactly
-- how that gets broken.
-- fetchPlan(rec, creds) -> { url, path, user, password, net_opts } | nil
-- Everything needed to fetch ONE cover, resolved in one place.
--
-- Exists because the fetch can now happen in a forked subprocess, which must
-- agree with the parent about which url this record's cover is, where it
-- caches, and which credentials may travel to it. Handing the child a plan
-- built here keeps that agreement in the same function it has always been in
-- -- a second copy in the widget is exactly how coverUrl's "these must agree"
-- warning gets violated.
function M.fetchPlan(rec, creds)
    local path = M.cachePath(rec)
    if not path then return nil end
    local url = coverUrl(rec)
    if not url then return nil end
    local user, password = credentialsFor(rec, creds or {})
    return {
        url = url, path = path, user = user, password = password,
        net_opts = { block_timeout = M.THUMB_BLOCK_TIMEOUT,
                     total_timeout = M.THUMB_TOTAL_TIMEOUT },
    }
end

function M.fetchOne(rec, creds)
    local CoverFetch = require("lib/bookshelf_cover_fetch")
    local plan = M.fetchPlan(rec, creds)
    if not plan then return false end
    local got = CoverFetch.download(plan.url, plan.path, plan.user,
                                    plan.password, plan.net_opts)
    M.noteTried(rec)
    return got and true or false
end

function M.fetchMissing(records, on_done)
    local fetched = 0
    local creds = {}
    local deadline = os.time() + M.BATCH_BUDGET
    for _i, rec in ipairs(records or {}) do
        -- Deadline charged only against records that were going to cost a
        -- download: a batch of already-cached records must never be abandoned
        -- part-way just because the clock moved.
        if M.needsFetch(rec) then
            if os.time() >= deadline then break end
            if M.fetchOne(rec, creds) then fetched = fetched + 1 end
        end
    end
    -- Only when this pass actually added bytes, and BEFORE on_done: the
    -- callback rebuilds the shelf, and it should render what is on disk after
    -- the sweep rather than briefly show a cover the sweep just dropped.
    -- Called through M so a test can observe it.
    if fetched > 0 then M.sweepCache() end
    if on_done then on_done(fetched) end
end

return M
