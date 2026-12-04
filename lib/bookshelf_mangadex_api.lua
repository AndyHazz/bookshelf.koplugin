--[[
bookshelf_mangadex_api.lua -- MangaDex's public API (api.mangadex.org), as pure
functions: the URLs to ask, and what the answers mean. No network and no
KOReader here, so every rule is tested against real responses
(tests/fixtures/mangadex).

Everything the API sends goes through str()/num() before it is used. A JSON
null does not decode to nil (KOReader's decoders give a sentinel value), and
MangaDex sends an empty ARRAY where a language map is empty, which Lua cannot
tell from an empty map anyway. A field of the wrong type therefore reads as
missing, never as a crash.

A manga record (M.manga) and a chapter record (M.chapter) are small plain
tables of strings and numbers: they cross a process boundary (the network
work runs in a forked child) and are written to the disk cache, so they hold
nothing a serializer would trip on.
]]

local M = {}

M.API     = "https://api.mangadex.org"
M.COVERS  = "https://uploads.mangadex.org/covers"
M.AUTH    = "https://auth.mangadex.org/realms/mangadex/protocol/openid-connect/token"
M.REPORT  = "https://api.mangadex.network/report"
M.SITE    = "https://mangadex.org"

-- The API's page cap: offset + limit may not pass this.
M.WINDOW = 10000

-- Tag ids are stable across MangaDex (they are the tag's UUID, not its name).
M.TAG_LONG_STRIP = "3e2b8dae-350e-4ab8-a8ce-016e844b9f0d"

M.RATINGS = { "safe", "suggestive", "erotica", "pornographic" }

-- ── Values off the wire ───────────────────────────────────────────────────

local function str(v)
    return (type(v) == "string" and v ~= "") and v or nil
end
M.str = str

local function num(v)
    if type(v) == "number" then return v end
    if type(v) == "string" then return tonumber(v) end
    return nil
end

local function tbl(v) return type(v) == "table" and v or nil end

-- isId(v) -> v when it is a MangaDex id (a UUID), else nil. Ids go into
-- file and folder names (a chapter's download folder, a title's cover
-- folder), so anything else from the server is refused outright.
local UUID = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"
local function isId(v)
    return (type(v) == "string" and v:match(UUID)) and v or nil
end
M.isId = isId

-- localized(map, lang) -> text in `lang`, else English, else any language.
-- Sorted keys for the "any" step, so the same response always gives the
-- same answer.
function M.localized(map, lang)
    map = tbl(map)
    if not map then return nil end
    local text = (lang and str(map[lang])) or str(map.en)
    if text then return text end
    local keys = {}
    for k, v in pairs(map) do
        if type(k) == "string" and str(v) then keys[#keys + 1] = k end
    end
    table.sort(keys)
    return keys[1] and map[keys[1]] or nil
end

-- titleOf(attributes, lang) -> the title to show. MangaDex keeps the main
-- title in its romanized form ("ja-ro") for most series, with the English
-- name among altTitles, a list of one-key maps. A reader wants the name in
-- their own language when there is one.
function M.titleOf(attr, lang)
    attr = tbl(attr) or {}
    local title = tbl(attr.title) or {}
    local function inAlts(code)
        for _i, alt in ipairs(tbl(attr.altTitles) or {}) do
            local t = tbl(alt) and str(alt[code])
            if t then return t end
        end
    end
    -- An alt name can drop what tells two entries of one series apart:
    -- Chiikawa's daily strips are "... (Webcomic Pages)" in the main title
    -- and plain "Something small and cute" in English, the same name as the
    -- collected series. A bracket at the end of the main title comes along
    -- when the alt name does not already carry it.
    local function qualified(alt)
        local main = M.localized(title, lang)
        local q = main and (main:match("%s(%b())%s*$") or main:match("%s(%b[])%s*$"))
        if not q or alt:lower():find(q:lower(), 1, true) then return alt end
        return alt .. " " .. q
    end
    if lang then
        local own = str(title[lang])
        if own then return own end
        own = inAlts(lang)
        if own then return qualified(own) end
    end
    if lang ~= "en" then
        local en = str(title.en)
        if en then return en end
        en = inAlts("en")
        if en then return qualified(en) end
    end
    return M.localized(title, lang)
end

-- plainText(markdown) -> the description as plain text. MangaDex writes
-- descriptions in markdown, often with a "---" footer of links.
function M.plainText(s)
    s = str(s)
    if not s then return nil end
    s = s:gsub("\r", "")
    s = s:gsub("\n%-%-%-+%s*\n.*$", "")       -- the links footer
    s = s:gsub("%[([^%]]-)%]%b()", "%1")       -- [text](url) -> text
    s = s:gsub("%*%*", ""):gsub("__", "")      -- bold
    s = s:gsub("[ \t]+\n", "\n")              -- markdown's line-break spaces
    s = s:gsub("\n\n\n+", "\n\n")
    return (s:match("^%s*(.-)%s*$"))
end

local function rels(obj, kind)
    local out = {}
    for _i, r in ipairs(tbl(obj) and tbl(obj.relationships) or {}) do
        if type(r) == "table" and r.type == kind then out[#out + 1] = r end
    end
    return out
end

-- ── Query strings ─────────────────────────────────────────────────────────

local function encode(s)
    return (tostring(s):gsub("[^%w%-%._~]", function(c)
        return string.format("%%%02X", c:byte())
    end))
end
M.urlEncode = encode

-- query{ {key, value}, ... } -> "a=1&b%5B%5D=x". A value that is a list
-- repeats `key[]=` per item (the API's array form); a key may already carry
-- its own brackets ("order[rating]"). Brackets are always percent-encoded,
-- the same way every time, so a URL is also a stable cache key.
function M.query(pairs_list)
    local out = {}
    for _i, kv in ipairs(pairs_list) do
        local k, v = kv[1], kv[2]
        if type(v) == "table" then
            for _j, item in ipairs(v) do
                out[#out + 1] = encode(k .. "[]") .. "=" .. encode(item)
            end
        elseif v ~= nil and v ~= false then
            out[#out + 1] = encode(k) .. "=" .. encode(v)
        end
    end
    return table.concat(out, "&")
end

-- ratingsFor(level) -> the contentRating[] list for a setting:
-- "safe", "suggestive" (safe + suggestive), "erotica", "all".
function M.ratingsFor(level)
    -- Anything unknown is safe only: never more than the reader chose.
    local upto = ({ safe = 1, suggestive = 2, erotica = 3, all = 4 })[level or ""] or 1
    local out = {}
    for i = 1, upto do out[i] = M.RATINGS[i] end
    return out
end

-- The manga lists a shelf can show, and how each asks for its titles.
-- `auth` lists need a signed-in personal API client.
M.LISTS = {
    popular  = { order = "followedCount" },
    -- "Popular this month": the most followed of the titles added in the
    -- last since_days, new series rather than the all-time favourites.
    trending = { order = "followedCount", since_days = 30 },
    latest   = { order = "latestUploadedChapter" },
    newest   = { order = "createdAt" },
    rated    = { order = "rating" },
    search   = { order = "relevance" },
    mdlist   = {},
    -- A title's related titles (source.related: { {id, rel} }, source.of:
    -- the title). Opened from a title's details.
    related  = {},
    -- A shelf of chosen genres (source.tags, source.exclude: tag ids).
    genre    = { order = "followedCount" },
    -- Titles sharing a title's main tags (source.tags; source.not_id is the
    -- title itself, left out). Opened from a title's details.
    similar  = { order = "followedCount" },
    -- An author's or artist's titles (source.author: their id).
    author   = { order = "followedCount" },
    follows  = { auth = true },
    -- Followed titles with chapters not read yet, newest first.
    updates  = { auth = true },
    status   = { auth = true },
    downloaded = { offline = true },
}

-- MangaDex's own public lists, the ones its home page shows: the season's
-- titles (the same list each season, retitled), staff picks and the
-- supporters' featured titles. Ids as special-eureka keeps them, checked
-- against the API (2026-11-30).
M.CURATED = {
    seasonal    = { id = "68ab4f4e-6f01-4898-9038-c5eee066be27" },
    recommended = { id = "805ba886-dd99-4aa4-b460-4bd7c7b71352" },
    featured    = { id = "5c5e6e39-0b4b-413e-be59-27b1ba03d1b9" },
}
M.CURATED_ORDER = { "seasonal", "recommended", "featured" }

M.STATUSES = { "reading", "plan_to_read", "completed", "on_hold", "re_reading", "dropped" }

local MANGA_INCLUDES = { "cover_art", "author", "artist" }

-- A catalogue shelf's own sort and filters (the shelf editor's Sort and
-- Filters), kept on its source:
--   source.sort        one of SORT_KEYS; nil: the list's own order
--   source.pub_status  { "ongoing", ... }   (MangaDex status[])
--   source.demographic { "seinen", "none", ... } (publicationDemographic[])
--   source.year        a year of first publication (MangaDex takes one year)
--   source.origin      { "ja", "ko", "zh" } (originalLanguage[])
--   source.exclude     genre and theme tag ids left out (excludedTags[])
-- Nothing set asks exactly what the list asked before they existed.
M.SORT_KEYS = { "followed", "rated", "latest", "newest", "title", "year" }
M.SORTS = {
    followed = { "followedCount", "desc" },
    rated    = { "rating", "desc" },
    latest   = { "latestUploadedChapter", "desc" },
    newest   = { "createdAt", "desc" },
    title    = { "title", "asc" },
    year     = { "year", "desc" },
}
M.PUB_STATUSES = { "ongoing", "completed", "hiatus", "cancelled" }
M.DEMOGRAPHICS = { "shounen", "shoujo", "seinen", "josei", "none" }
-- Manga, manhwa, manhua: the languages each was first published in.
M.ORIGIN_KEYS = { "ja", "ko", "zh" }
M.ORIGINS = { ja = { "ja" }, ko = { "ko" }, zh = { "zh", "zh-hk" } }

-- known(list, allowed) -> the entries of list that are in allowed, in
-- allowed's order (so the order picked never changes a URL or a key).
local function known(list, allowed)
    local want, out = {}, {}
    for _i, v in ipairs(type(list) == "table" and list or {}) do want[v] = true end
    for _i, v in ipairs(allowed) do if want[v] then out[#out + 1] = v end end
    return out
end

local function yearOf(v)
    v = tonumber(v)
    if v and v >= 1900 and v <= 2100 and v == math.floor(v) then return v end
    return nil
end
M.yearOf = yearOf

-- filters(source) -> the sort and filters a source holds, checked:
-- { sort, pub_status, demographic, year, origin }, the lists possibly empty.
function M.filters(source)
    source = source or {}
    return {
        sort = M.SORTS[source.sort or ""] and source.sort or nil,
        pub_status = known(source.pub_status, M.PUB_STATUSES),
        demographic = known(source.demographic, M.DEMOGRAPHICS),
        year = yearOf(source.year),
        origin = known(source.origin, M.ORIGIN_KEYS),
    }
end

-- filterKey(source) -> "" with no sort or filters, else a key naming them:
-- added to a list's cache key, so a change never shows a page of the old.
-- (Left-out genres are in the key already, as a genre shelf's.)
function M.filterKey(source)
    local f = M.filters(source)
    local parts = {}
    if f.sort then parts[#parts + 1] = "s=" .. f.sort end
    if #f.pub_status > 0 then parts[#parts + 1] = "st=" .. table.concat(f.pub_status, ",") end
    if #f.demographic > 0 then parts[#parts + 1] = "d=" .. table.concat(f.demographic, ",") end
    if f.year then parts[#parts + 1] = "y=" .. f.year end
    if #f.origin > 0 then parts[#parts + 1] = "o=" .. table.concat(f.origin, ",") end
    return table.concat(parts, ";")
end

-- mangaListUrl(source, opts, offset, limit) -> url for one page of a
-- catalogue list (popular / latest / newest / rated / search), or nil.
--   opts.lang       translated language the reader wants ("en")
--   opts.rating     content setting (see ratingsFor)
--   opts.no_long_strip  leave out long-strip (webtoon) titles
--   opts.ids        restrict to these manga ids (MDList, follows, statuses)
function M.mangaListUrl(source, opts, offset, limit)
    opts = opts or {}
    local list = M.LISTS[source and source.list or ""]
    if not list or list.offline then return nil end
    local q = {
        { "limit", limit or 30 },
        { "offset", offset or 0 },
        { "includes", MANGA_INCLUDES },
        { "contentRating", M.ratingsFor(opts.rating) },
    }
    if opts.ids then
        q[#q + 1] = { "ids", opts.ids }
    else
        -- A catalogue list only shows titles with chapters to read in the
        -- reader's language; a list of their own shows what they put there.
        q[#q + 1] = { "availableTranslatedLanguage", { opts.lang or "en" } }
        q[#q + 1] = { "hasAvailableChapters", "true" }
    end
    local excluded = {}
    -- Not when the shelf asks for long strips: both ways, MangaDex returns
    -- nothing.
    local wants_strips = false
    for _i, id in ipairs(type(source.tags) == "table" and source.tags or {}) do
        if id == M.TAG_LONG_STRIP then wants_strips = true end
    end
    if opts.no_long_strip and not wants_strips then excluded[#excluded + 1] = M.TAG_LONG_STRIP end
    for _i, id in ipairs(type(source.exclude) == "table" and source.exclude or {}) do
        if isId(id) then excluded[#excluded + 1] = id end
    end
    if #excluded > 0 then q[#q + 1] = { "excludedTags", excluded } end
    local included = {}
    for _i, id in ipairs(type(source.tags) == "table" and source.tags or {}) do
        if isId(id) then included[#included + 1] = id end
    end
    if #included > 0 then
        q[#q + 1] = { "includedTags", included }
        -- A genre shelf wants every genre ticked; "More like this" any two
        -- of the title's (asked as all of its first few, see Source).
        q[#q + 1] = { "includedTagsMode", "AND" }
    end
    if list.since_days then
        -- From the start of that day (UTC), so the URL -- and the cache keyed
        -- on it -- holds for the day.
        local t = (M._now or os.time)() - list.since_days * 86400
        q[#q + 1] = { "createdAtSince", os.date("!%Y-%m-%dT00:00:00", t) }
    end
    if source.list == "author" and isId(source.author) then
        q[#q + 1] = { "authorOrArtist", source.author }
    end
    if source.list == "search" then
        local text = str(source.query)
        if text then q[#q + 1] = { "title", text } end
    end
    local f = M.filters(source)
    if #f.pub_status > 0 then q[#q + 1] = { "status", f.pub_status } end
    if #f.demographic > 0 then q[#q + 1] = { "publicationDemographic", f.demographic } end
    if f.year then q[#q + 1] = { "year", f.year } end
    if #f.origin > 0 then
        local langs = {}
        for _i, k in ipairs(f.origin) do
            for _j, l in ipairs(M.ORIGINS[k]) do langs[#langs + 1] = l end
        end
        q[#q + 1] = { "originalLanguage", langs }
    end
    local order, dir = list.order, "desc"
    if order == "relevance" and not str(source.query) then order = "followedCount" end
    if f.sort and order then order, dir = M.SORTS[f.sort][1], M.SORTS[f.sort][2] end
    if order then q[#q + 1] = { "order[" .. order .. "]", dir } end
    return M.API .. "/manga?" .. M.query(q)
end

-- followsUrl(offset, limit) -> the signed-in reader's followed titles.
function M.followsUrl(offset, limit)
    return M.API .. "/user/follows/manga?" .. M.query{
        { "limit", limit or 100 }, { "offset", offset or 0 }, { "includes", MANGA_INCLUDES },
    }
end

-- tagsUrl() -> every tag MangaDex has (about eighty), for the genre picker.
function M.tagsUrl() return M.API .. "/manga/tag" end

-- The tag groups MangaDex filters by, in its site's order.
M.TAG_GROUPS = { "genre", "theme", "format", "content" }

-- tags(json) -> { { id, name, group } } for every tag, by group (genres,
-- themes, format, content, as MangaDex's own filter has them), then name.
function M.tags(data)
    local rank = {}
    for i, g in ipairs(M.TAG_GROUPS) do rank[g] = i end
    local out = {}
    for _i, t in ipairs(tbl(tbl(data) and data.data) or {}) do
        if type(t) == "table" and isId(t.id) then
            local a = tbl(t.attributes) or {}
            local name, group = M.localized(a.name, "en"), str(a.group)
            if name and group and rank[group] then
                out[#out + 1] = { id = t.id, name = name, group = group }
            end
        end
    end
    table.sort(out, function(a, b)
        if a.group ~= b.group then return rank[a.group] < rank[b.group] end
        return a.name:lower() < b.name:lower()
    end)
    return out
end

-- followsFeedUrl(lang, limit) -> the newest readable chapters of every
-- followed title, newest first.
function M.followsFeedUrl(lang, limit)
    return M.API .. "/user/follows/manga/feed?" .. M.query{
        { "limit", limit or 100 },
        { "translatedLanguage", { lang or "en" } },
        { "contentRating", M.ratingsFor("all") },
        { "includeExternalUrl", "0" },
        { "includeEmptyPages", "0" },
        { "includeFuturePublishAt", "0" },
        { "order[readableAt]", "desc" },
    }
end

-- readMarkersBatchUrl(ids) -> the chapters read, for several titles at once.
function M.readMarkersBatchUrl(ids)
    return M.API .. "/manga/read?" .. M.query{ { "ids", ids }, { "grouped", "true" } }
end

-- readGrouped(json) -> { [manga_id] = { [chapter_id] = true } }
function M.readGrouped(data)
    local out = {}
    local d = tbl(data) and data.data
    if type(d) ~= "table" then return out end
    for mid, list in pairs(d) do
        if isId(mid) and type(list) == "table" then
            local set = {}
            for _i, id in ipairs(list) do if isId(id) then set[id] = true end end
            out[mid] = set
        end
    end
    return out
end

-- allStatusesUrl() -> every title the reader gave a reading status.
function M.allStatusesUrl() return M.API .. "/manga/status" end

-- statusUrl(status) -> { mangaId = status } for one reading status.
function M.statusUrl(status)
    return M.API .. "/manga/status?" .. M.query{ { "status", status } }
end

-- listUrl(id) -> a custom list (MDList); public ones need no sign-in.
function M.listUrl(id) return M.API .. "/list/" .. encode(id) end

-- feedUrl(manga_id, opts, offset) -> a page of a manga's chapters in the
-- reader's language, readable ones only (no external links, no empty or
-- future uploads), oldest first.
-- opts.limit (default FEED_LIMIT) and opts.bare (no group or uploader
-- names: a probe only wants the chapters and the count).
M.FEED_LIMIT = 500
function M.feedUrl(manga_id, opts, offset)
    opts = opts or {}
    return M.API .. "/manga/" .. encode(manga_id) .. "/feed?" .. M.query{
        { "limit", opts.limit or M.FEED_LIMIT },
        { "offset", offset or 0 },
        { "translatedLanguage", { opts.lang or "en" } },
        { "contentRating", M.ratingsFor("all") },
        { "includes", (not opts.bare) and { "scanlation_group", "user" } or nil },
        { "includeExternalUrl", "0" },
        { "includeEmptyPages", "0" },
        { "includeFuturePublishAt", "0" },
        { "order[volume]", "asc" },
        { "order[chapter]", "asc" },
    }
end

-- coversUrl(manga_id) -> every volume cover a manga has.
function M.coversUrl(manga_id)
    return M.API .. "/cover?" .. M.query{
        { "manga", { manga_id } }, { "limit", 100 }, { "order[volume]", "asc" },
    }
end

-- readMarkersUrl(manga_id) -> chapter ids the signed-in reader has read.
function M.readMarkersUrl(manga_id)
    return M.API .. "/manga/" .. encode(manga_id) .. "/read"
end

-- atHomeUrl(chapter_id) -> the image server for one chapter (40/min).
function M.atHomeUrl(chapter_id)
    return M.API .. "/at-home/server/" .. encode(chapter_id)
end

-- coverUrl(manga_id, file_name, width) -> a cover image. MangaDex keeps
-- 256 and 512 pixel wide thumbnails beside every cover, named after the
-- FULL file name ("x.png.512.jpg"). nil width is the original.
-- statisticsUrl(ids) -> MangaDex's readers' rating and follows for up to
-- 100 titles at once.
function M.statisticsUrl(ids)
    return M.API .. "/statistics/manga?" .. M.query{ { "manga", ids } }
end

-- statistics(json) -> { [id] = { score = 0..10, follows = n } }. score is
-- the Bayesian rating MangaDex shows (pulled toward the mean while few have
-- rated), not the raw average.
function M.statistics(data)
    local out = {}
    local st = type(data) == "table" and data.statistics
    if type(st) ~= "table" then return out end
    for id, v in pairs(st) do
        if M.isId(id) and type(v) == "table" then
            local r = type(v.rating) == "table" and v.rating or {}
            local score = num(r.bayesian) or num(r.average)
            out[id] = { score = (score and score > 0) and score or nil, follows = num(v.follows) }
        end
    end
    return out
end

function M.coverUrl(manga_id, file_name, width)
    if not (str(manga_id) and str(file_name)) then return nil end
    local url = M.COVERS .. "/" .. manga_id .. "/" .. file_name
    if width == 256 or width == 512 then url = url .. "." .. width .. ".jpg" end
    return url
end

-- pageUrls(at_home, data_saver) -> { url, ... } for a chapter's pages, or
-- nil and a reason. An external chapter answers with an empty hash.
function M.pageUrls(at_home, data_saver)
    at_home = tbl(at_home)
    local base = at_home and str(at_home.baseUrl)
    -- An image server is used as given, so it must at least be one.
    if base and not base:match("^https://[%w%.%-]+[:%d]*$") then base = nil end
    local ch = at_home and tbl(at_home.chapter)
    local hash = ch and str(ch.hash)
    -- The quality asked for, else the other: a chapter can have one and not
    -- the other, and a download failed with "no pages" when the one asked
    -- for was empty.
    local function list(saver)
        local l = ch and tbl(saver and ch.dataSaver or ch.data)
        return (l and #l > 0) and l or nil
    end
    local files = list(data_saver)
    if not files then
        files = list(not data_saver)
        if files then data_saver = not data_saver end
    end
    if not (base and hash and files) then return nil, "no_pages" end
    local out = {}
    local dir = data_saver and "/data-saver/" or "/data/"
    for i, f in ipairs(files) do
        if not (str(f) and f:match("^[%w%-%._]+$")) then return nil, "no_pages" end
        out[i] = base .. dir .. hash .. "/" .. f
    end
    return out, base
end

-- needsReport(base_url) -> true for a MangaDex@Home node, whose fetches
-- MangaDex asks clients to report (success or not); its own servers no.
function M.needsReport(base_url)
    local host = type(base_url) == "string" and base_url:match("^%a+://([^/:]+)") or ""
    return not (host == "mangadex.org" or host:match("%.mangadex%.org$"))
end

-- errorOf(json) -> a short reason when the API answered with an error.
function M.errorOf(data)
    data = tbl(data)
    if not data then return "bad_response" end
    if data.result == "error" or data.result == "ko" then
        local e = tbl(data.errors) and tbl(data.errors[1]) or {}
        return str(e.detail) or str(e.title) or "error"
    end
    return nil
end

-- ── Records ───────────────────────────────────────────────────────────────

-- manga(m, lang) -> manga record or nil.
function M.manga(m, lang)
    m = tbl(m)
    if not (m and isId(m.id)) then return nil end
    local attr = tbl(m.attributes) or {}
    local authors, seen = {}, {}
    for _i, kind in ipairs({ "author", "artist" }) do
        for _j, r in ipairs(rels(m, kind)) do
            local name = tbl(r.attributes) and str(r.attributes.name)
            if name and not seen[name] then
                seen[name] = true
                authors[#authors + 1] = name
            end
        end
    end
    -- With their ids, for an author's shelf.
    local people, seen_p = {}, {}
    for _i, kind in ipairs({ "author", "artist" }) do
        for _j, r in ipairs(rels(m, kind)) do
            local name = tbl(r.attributes) and str(r.attributes.name)
            if name and isId(r.id) and not seen_p[r.id] then
                seen_p[r.id] = true
                people[#people + 1] = { id = r.id, name = name }
            end
        end
    end
    -- Related titles (sequels, side stories, other versions), with how.
    local related = {}
    for _i, r in ipairs(rels(m, "manga")) do
        if isId(r.id) and str(r.related) then related[#related + 1] = { id = r.id, rel = r.related } end
    end
    local cover = rels(m, "cover_art")[1]
    local tags, long_strip = {}, false
    -- Every tag with its id and group: a tag pill tapped on the book opens
    -- MangaDex's list of it ("Award Winning" is a format tag), and "More like
    -- this" takes the genres and themes among them.
    local tag_ids = {}
    for _i, tag in ipairs(tbl(attr.tags) or {}) do
        if type(tag) == "table" then
            if tag.id == M.TAG_LONG_STRIP then long_strip = true end
            local ta = tbl(tag.attributes) or {}
            local name = M.localized(ta.name, "en")
            if name then tags[#tags + 1] = name end
            local group = str(ta.group)
            if name and isId(tag.id) and group then
                tag_ids[#tag_ids + 1] = { id = tag.id, name = name, group = group }
            end
        end
    end
    table.sort(tags)
    return {
        id          = m.id,
        title       = M.titleOf(attr, lang) or m.id,
        description = M.plainText(M.localized(attr.description, lang)),
        authors     = authors,
        status      = str(attr.status),
        year        = num(attr.year),
        rating      = str(attr.contentRating),
        demographic = str(attr.publicationDemographic),
        tags        = tags,
        tag_ids     = tag_ids,
        people      = people,
        related     = #related > 0 and related or nil,
        long_strip  = long_strip,
        cover_file  = cover and tbl(cover.attributes) and str(cover.attributes.fileName) or nil,
        last_volume = str(attr.lastVolume),
        last_chapter = str(attr.lastChapter),
        updated_at  = str(attr.updatedAt),
        original_language = str(attr.originalLanguage),
    }
end

-- mangaList(json, lang) -> { manga record, ... }, total
function M.mangaList(data, lang)
    data = tbl(data) or {}
    local out = {}
    for _i, m in ipairs(tbl(data.data) or {}) do
        local rec = M.manga(m, lang)
        if rec then out[#out + 1] = rec end
    end
    return out, num(data.total) or #out
end

-- chapter(c) -> chapter record or nil. Only a chapter that can be read here:
-- pages on MangaDex, not a link to a publisher's own site.
function M.chapter(c)
    c = tbl(c)
    if not (c and isId(c.id)) then return nil end
    local attr = tbl(c.attributes) or {}
    local manga = rels(c, "manga")[1]
    local groups = {}
    for _i, g in ipairs(rels(c, "scanlation_group")) do
        local name = tbl(g.attributes) and str(g.attributes.name)
        if name then groups[#groups + 1] = name end
    end
    local uploader = rels(c, "user")[1]
    return {
        id        = c.id,
        manga_id  = manga and isId(manga.id) or nil,
        volume    = str(attr.volume),
        chapter   = str(attr.chapter),
        title     = str(attr.title),
        pages     = num(attr.pages) or 0,
        lang      = str(attr.translatedLanguage),
        groups    = groups,
        group_id  = isId((rels(c, "scanlation_group")[1] or {}).id),
        uploader  = uploader and tbl(uploader.attributes) and str(uploader.attributes.username) or nil,
        external  = str(attr.externalUrl) ~= nil,
        unavailable = attr.isUnavailable == true,
        readable_at = str(attr.readableAt) or str(attr.publishAt),
    }
end

-- numKey(s) -> a number to sort a chapter or volume label by. "12.5" sorts
-- between 12 and 13; an unnumbered one (nil, "none") sorts after them all.
local NONE = math.huge
function M.numKey(s)
    local n = tonumber(type(s) == "string" and s:match("^%s*(%-?[%d%.]+)") or nil)
    return n or NONE
end

-- chapterParts(s) -> the parts of a chapter number to compare by, or nil
-- for none. Most are one number ("10", "10.5"), but some have more: "10.5.1"
-- (which tonumber cannot read at all) and "5-2" (part 2 of chapter 5, which
-- the number alone read as 5). The leading number keeps its decimal, so 10.25
-- comes before 10.5; every number after it is a further part. Trailing zero
-- parts go, so "5-0" is chapter 5.
local _parts_cache, _parts_n = {}, 0
local function parseParts(s)
    local head = s:match("^%s*(%-?%d+%.?%d*)")
    local first = head and tonumber((head:gsub("%.$", "")))
    if not first then return nil end
    local parts = { first }
    for d in s:sub(#s:match("^%s*") + #head + 1):gmatch("%d+") do parts[#parts + 1] = tonumber(d) end
    while #parts > 1 and parts[#parts] == 0 do parts[#parts] = nil end
    return parts
end
-- Parsed once per string: a long series sorts thousands of comparisons over
-- a few hundred distinct numbers (Chiikawa's strips: 1,243 chapters).
function M.chapterParts(s)
    if type(s) ~= "string" then return nil end
    local hit = _parts_cache[s]
    if hit ~= nil then return hit or nil end
    local p = parseParts(s)
    if _parts_n > 5000 then _parts_cache, _parts_n = {}, 0 end
    _parts_cache[s] = p or false
    _parts_n = _parts_n + 1
    return p
end

-- chapterIdentity(s) -> one string per chapter number ("1.0" and "1" alike).
local _ident_cache = {}
local function chapterIdentity(s)
    local key = s or false
    local hit = _ident_cache[key]
    if hit then return hit end
    local p = M.chapterParts(s)
    local id
    if not p then id = tostring(NONE) else
        local out = {}
        for i, v in ipairs(p) do out[i] = string.format("%.10g", v) end
        id = table.concat(out, ":")
    end
    if _parts_n > 5000 then _ident_cache = {} end
    _ident_cache[key] = id
    return id
end

-- partsLess(a, b) -> a's number before b's (nil = no number, last).
local function partsLess(a, b)
    if not a then return false end
    if not b then return true end
    for i = 1, math.max(#a, #b) do
        local x, y = a[i], b[i]
        if x == nil then return true end    -- 5 before 5-2
        if y == nil then return false end
        if x ~= y then return x < y end
    end
    return false
end

local function chapterLess(a, b)
    local va, vb = M.numKey(a.volume), M.numKey(b.volume)
    -- Chapter number first: volumes are assigned late and sometimes wrongly
    -- (a stray chapter 232 filed in volume 1), and reading order is chapter
    -- order. The volume only orders chapters that have no number.
    if chapterIdentity(a.chapter) ~= chapterIdentity(b.chapter) then
        return partsLess(M.chapterParts(a.chapter), M.chapterParts(b.chapter))
    end
    if va ~= vb then return va < vb end
    if (a.title or "") ~= (b.title or "") then return (a.title or "") < (b.title or "") end
    return a.id < b.id
end
M.chapterLess = chapterLess

-- pickChapters(chapters) -> one upload per chapter number, in reading order.
--
-- A popular chapter is often uploaded by several scanlation groups. Reading
-- one group's run throughout reads better than hopping between them, so the
-- group with the most chapters wins a tie, then the earlier upload (the one
-- most readers have read). Unreadable uploads never win. A chapter with no
-- number (a oneshot, an extra) is never merged with another.
function M.pickChapters(chapters)
    local per_group = {}
    for _i, c in ipairs(chapters or {}) do
        local g = c.group_id or ""
        per_group[g] = (per_group[g] or 0) + 1
    end
    local function better(a, b)
        local ra = (a.pages or 0) > 0 and not a.external and not a.unavailable
        local rb = (b.pages or 0) > 0 and not b.external and not b.unavailable
        if ra ~= rb then return ra end
        local ga, gb = per_group[a.group_id or ""] or 0, per_group[b.group_id or ""] or 0
        if ga ~= gb then return ga > gb end
        if (a.readable_at or "") ~= (b.readable_at or "") then
            return (a.readable_at or "") < (b.readable_at or "")
        end
        return a.id < b.id
    end
    local by_num, out = {}, {}
    for _i, c in ipairs(chapters or {}) do
        if c.chapter then
            local key = chapterIdentity(c.chapter)
            local cur = by_num[key]
            if not cur then
                by_num[key] = c
                out[#out + 1] = key
            elseif better(c, cur) then
                by_num[key] = c
            end
        end
    end
    local picked = {}
    for _i, key in ipairs(out) do
        local c = by_num[key]
        if (c.pages or 0) > 0 and not c.external and not c.unavailable then
            picked[#picked + 1] = c
        end
    end
    for _i, c in ipairs(chapters or {}) do
        if not c.chapter and (c.pages or 0) > 0 and not c.external and not c.unavailable then
            picked[#picked + 1] = c
        end
    end
    table.sort(picked, chapterLess)
    return picked
end

-- byVolume(chapters) -> { { volume = "1", chapters = {...} }, ... }, loose
-- Volumes in order; `loose` holds chapters not yet in a volume (usually the
-- newest ones), in reading order.
function M.byVolume(chapters)
    local vols, index, loose = {}, {}, {}
    for _i, c in ipairs(chapters or {}) do
        local v = c.volume
        if v and v ~= "none" then
            local key = tostring(M.numKey(v)) .. "\0" .. v
            local vol = index[key]
            if not vol then
                vol = { volume = v, chapters = {} }
                index[key] = vol
                vols[#vols + 1] = vol
            end
            vol.chapters[#vol.chapters + 1] = c
        else
            loose[#loose + 1] = c
        end
    end
    table.sort(vols, function(a, b)
        local ka, kb = M.numKey(a.volume), M.numKey(b.volume)
        if ka ~= kb then return ka < kb end
        return a.volume < b.volume
    end)
    return vols, loose
end

-- volumeCovers(json, lang) -> { ["3"] = fileName, ... }. A volume often has
-- covers from several editions (ja, en, fr...): the reader's language's
-- edition, else the original Japanese one, else whichever came first.
function M.volumeCovers(data, lang)
    local best, rank = {}, {}
    local function score(locale)
        if locale == lang then return 3 end
        if locale == "ja" then return 2 end
        return 1
    end
    for _i, c in ipairs(tbl(tbl(data) and data.data) or {}) do
        local attr = type(c) == "table" and tbl(c.attributes)
        local v = attr and str(attr.volume)
        local f = attr and str(attr.fileName)
        if v and f then
            local s = score(str(attr.locale))
            if not rank[v] or s > rank[v] then best[v], rank[v] = f, s end
        end
    end
    return best
end

-- readMarkers(json) -> { [chapter_id] = true }
function M.readMarkers(data)
    local out = {}
    for _i, id in ipairs(tbl(tbl(data) and data.data) or {}) do
        if isId(id) then out[id] = true end
    end
    return out
end

-- statuses(json) -> { [manga_id] = status }
function M.statuses(data)
    local out = {}
    for id, st in pairs(tbl(tbl(data) and data.statuses) or {}) do
        if isId(id) and str(st) then out[id] = st end
    end
    return out
end

-- listMangaIds(json) -> manga ids in a custom list, and its name.
function M.listMangaIds(data)
    local d = tbl(tbl(data) and data.data) or {}
    local ids = {}
    for _i, r in ipairs(rels(d, "manga")) do
        if isId(r.id) then ids[#ids + 1] = r.id end
    end
    local name = tbl(d.attributes) and str(d.attributes.name) or nil
    return ids, name
end

-- uuidIn(text) -> the first MangaDex id in a pasted link or id, or nil.
function M.uuidIn(text)
    if type(text) ~= "string" then return nil end
    local h = "%x%x%x%x"
    local pat = "(" .. h .. h .. "%-" .. h .. "%-" .. h .. "%-" .. h .. "%-" .. h .. h .. h .. ")"
    local id = text:match(pat)
    return id and id:lower() or nil
end

-- ── Names on the device ───────────────────────────────────────────────────

-- safeName(s) -> s fit for a file or folder name on any reader's storage
-- (FAT32 on many: no \ / : * ? " < > |, no trailing dot or space).
function M.safeName(s, max)
    s = tostring(s or "")
    s = s:gsub("[%c\\/:%*%?\"<>|]", " ")
    s = s:gsub("%s+", " ")
    s = s:match("^%s*(.-)[%s%.]*$") or ""
    max = max or 80
    if #s > max then
        -- Cut on a UTF-8 character boundary, never inside one.
        local cut = max
        while cut > 0 do
            local b = s:byte(cut + 1)
            if not b or b < 0x80 or b >= 0xC0 then break end
            cut = cut - 1
        end
        local whole_word = s:sub(cut + 1, cut + 1):match("^%s") ~= nil
        s = s:sub(1, cut)
        -- At a word boundary where one is near, not inside a word.
        if not whole_word then
            local at = s:match("^.*()%s")
            if at and at > cut - 16 then s = s:sub(1, at - 1) end
        end
        -- An opening bracket the cut left unclosed goes with its group: a
        -- folder named "... Lower Slums [" (maintainer, PW5).
        local open = s:match("^.*()[%[%(]")
        if open and not s:sub(open):find("[%]%)]") then s = s:sub(1, open - 1) end
        s = s:match("^(.-)[%s%.,;:%-]*$")
    end
    if s == "" then s = "Untitled" end
    return s
end

-- pad(label, width) -> "003" / "012.5" for a sortable file name.
local function pad(label, width)
    local int, frac = tostring(label):match("^(%d+)(.*)$")
    if not int then return tostring(label) end
    return string.rep("0", math.max(0, width - #int)) .. int .. frac
end

-- chapterFileName(manga_title, chapter) -> "Title Vol.03 Ch.012.cbz".
-- Zero-padded so a folder sorted by name is in reading order, and KOReader's
-- "open next file" at a chapter's end moves on to the next one. The chapter
-- id's head breaks the tie between two uploads with no number.
function M.chapterFileName(manga_title, ch)
    local parts = { M.safeName(manga_title, 60) }
    if ch.volume then parts[#parts + 1] = "Vol." .. pad(ch.volume, 2) end
    if ch.chapter then
        parts[#parts + 1] = "Ch." .. pad(ch.chapter, 3)
    else
        parts[#parts + 1] = M.safeName(ch.title or "Extra", 40) .. " " .. tostring(ch.id):sub(1, 8)
    end
    return M.safeName(table.concat(parts, " "), 120) .. ".cbz"
end

-- firstChapter(chapters) -> the lowest chapter number there, or nil (none
-- numbered: oneshots, extras). A licensed series often has its early
-- chapters taken down, and what is left starts part-way.
function M.firstChapter(chapters)
    local low
    for _i, ch in ipairs(chapters or {}) do
        local n = tonumber(ch.chapter or "")
        if n and (not low or n < low) then low = n end
    end
    return low
end

-- PARTWAY_FROM: a title whose first chapter here is this or later starts
-- part-way (chapter 0, 0.5, 1 and 1.x are all a beginning).
M.PARTWAY_FROM = 2

-- volumeFileName(manga_title, volume) -> "Title Vol.03.cbz": a whole
-- volume downloaded as one book.
function M.volumeFileName(manga_title, volume)
    return M.safeName(M.safeName(manga_title, 60) .. " Vol." .. pad(volume, 2), 120) .. ".cbz"
end

local function xmlEscape(s)
    return (tostring(s):gsub("[&<>\"']", {
        ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&apos;",
    }):gsub("[%z\1-\8\11\12\14-\31]", ""))
end

-- readsRtl(manga) -> true when a title reads right to left: Japanese manga
-- do; manhwa and manhua read left to right. One rule for the ComicInfo a
-- download carries and the shelf's records (reads_rtl).
function M.readsRtl(manga)
    return type(manga) == "table" and manga.original_language == "ja"
end

-- comicInfo(manga, chapter) -> ComicInfo.xml for the CBZ, the metadata file
-- comic readers look for. Credits the scanlation group, as MangaDex asks.
function M.comicInfo(manga, ch)
    local lines = { '<?xml version="1.0" encoding="utf-8"?>',
                    '<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">' }
    local function add(tag, v)
        if v ~= nil and v ~= "" then
            lines[#lines + 1] = "  <" .. tag .. ">" .. xmlEscape(v) .. "</" .. tag .. ">"
        end
    end
    add("Title", ch.title)
    add("Series", manga.title)
    add("Number", ch.chapter)
    add("Volume", ch.volume and tonumber(ch.volume) and ch.volume or nil)
    add("Summary", manga.description)
    add("Writer", table.concat(manga.authors or {}, ", "))
    add("Genre", table.concat(manga.tags or {}, ", "))
    add("Translator", table.concat(ch.groups or {}, ", "))
    add("LanguageISO", ch.lang)
    add("PageCount", ch.pages)
    -- Japanese manga read right to left; manhwa and manhua left to right.
    add("Manga", M.readsRtl(manga) and "YesAndRightToLeft" or "Yes")
    -- A whole volume has no one chapter to point at: its title's page.
    add("Web", ch.id and (M.SITE .. "/chapter/" .. tostring(ch.id))
        or (manga.id and (M.SITE .. "/title/" .. tostring(manga.id))) or nil)
    -- The title's page too, so a chapter's file says which title it is
    -- (Bookshelf finds a download its index lost by it).
    add("Notes", "Downloaded from MangaDex."
        .. (manga.id and (" " .. M.SITE .. "/title/" .. tostring(manga.id)) or ""))
    lines[#lines + 1] = "</ComicInfo>"
    return table.concat(lines, "\n") .. "\n"
end


-- joinTitle(series, label) returns a downloaded book's title: the manga's name,
-- ", ", then the chapter's or volume's label ("Solo Leveling, Volume 1").
-- splitTitle(title, series) returns the label again, or nil when the title does
-- not start with that series name and ", " (or nothing follows it). One
-- place owns the shape both ways, and the separator is not translated, so
-- what one side writes the other can always take apart.
M.TITLE_SEP = ", "
function M.joinTitle(series, label)
    if type(label) ~= "string" then return label end
    if type(series) ~= "string" or series == "" then return label end
    return series .. M.TITLE_SEP .. label
end
function M.splitTitle(title, series)
    if type(title) ~= "string" or type(series) ~= "string" or series == "" then return nil end
    local prefix = series .. M.TITLE_SEP
    if #title <= #prefix or title:sub(1, #prefix) ~= prefix then return nil end
    local rest = title:sub(#prefix + 1)
    if not rest:find("%S") then return nil end
    return rest
end

return M
