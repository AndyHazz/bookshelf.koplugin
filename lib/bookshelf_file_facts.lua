-- lib/bookshelf_file_facts.lua
-- What the background read takes out of a book file in one open: its
-- publication date (lib/bookshelf_pubdate's parsers, vendored with bookends
-- and kept byte-identical, so nothing Bookshelf-only goes in there) and
-- whether it reads right to left (manga, lib/bookshelf_manga):
--
--   CBZ/CBR/CB7/CBT  ComicInfo.xml's <Manga>YesAndRightToLeft</Manga>
--   EPUB             the spine's page-progression-direction="rtl"
--
-- Every other format reads left to right, and its date comes from
-- Pubdate.read as before. A comic archive's ComicInfo.xml also gives its
-- title, writers, series and summary (comicInfo). Runs in a forked child
-- (lib/bookshelf_published).

local M = {}

local function Pubdate() return require("lib/bookshelf_pubdate") end

local function lowerExt(fp)
    local l = fp:lower()
    if l:match("%.fb2%.zip$") then return "fb2.zip" end
    return l:match("%.([%w]+)$")
end

local function attr(attrs, name)
    return attrs:match(name .. '%s*=%s*"([^"]*)"')
        or attrs:match(name .. "%s*=%s*'([^']*)'")
end

-- rtlFromOpf(opf) -> true when the EPUB's spine runs right to left: the
-- page-progression-direction attribute (EPUB 3, and the EPUB 2 files
-- Japanese stores ship), the way publishers mark manga and vertical text.
function M.rtlFromOpf(opf)
    if type(opf) ~= "string" then return false end
    local attrs = opf:match("<%s*[%w]*:?spine([%s/][^>]*)>")
    -- Escaped: "-" is a quantifier in a Lua pattern.
    local dir = attrs and attr(attrs, "page%-progression%-direction")
    return dir ~= nil and dir:lower() == "rtl"
end

-- rtlFromComicInfo(xml) -> true for <Manga>YesAndRightToLeft</Manga>, what
-- ComicRack's schema calls a manga read right to left. Plain "Yes" is a
-- manga read left to right (a flipped edition), so it does not count.
function M.rtlFromComicInfo(xml)
    if type(xml) ~= "string" then return false end
    local v = xml:match("<%s*Manga%s*>%s*([%a]+)%s*</%s*Manga%s*>")
    return v ~= nil and v:lower() == "yesandrighttoleft"
end

local COMIC = { cbz = true, cbr = true, cb7 = true, cbt = true }

-- ── ComicInfo.xml (issue 482) ───────────────────────────────────────────────
-- A comic archive's own metadata, in ComicRack's schema: what KOReader shows
-- for a CBZ is its file name, so these fields are the book's title, writers,
-- series and blurb on the shelf (lib/bookshelf_book_repository).

-- The fields kept, in the order they are packed (encodeComic).
M.COMIC_FIELDS = { "title", "series", "number", "volume", "summary", "writer",
                   "penciller", "genre", "tags", "language", "publisher" }
local TAGS = { title = "Title", series = "Series", number = "Number", volume = "Volume",
               summary = "Summary", writer = "Writer", penciller = "Penciller",
               genre = "Genre", tags = "Tags", language = "LanguageISO",
               publisher = "Publisher" }

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'" }
local function utf8char(n)
    if n < 0x80 then return string.char(n) end
    if n < 0x800 then return string.char(0xC0 + math.floor(n / 0x40), 0x80 + n % 0x40) end
    if n < 0x10000 then
        return string.char(0xE0 + math.floor(n / 0x1000), 0x80 + math.floor(n / 0x40) % 0x40, 0x80 + n % 0x40)
    end
    return string.char(0xF0 + math.floor(n / 0x40000), 0x80 + math.floor(n / 0x1000) % 0x40,
                       0x80 + math.floor(n / 0x40) % 0x40, 0x80 + n % 0x40)
end
local function unescape(v)
    v = v:gsub("<!%[CDATA%[(.-)%]%]>", function(c) return c:gsub("&", "&amp;") end)
    return (v:gsub("&(#?x?)(%w+);", function(kind, body)
        if kind == "#x" then return utf8char(tonumber(body, 16) or 63) end
        if kind == "#" then return utf8char(tonumber(body) or 63) end
        return ENTITIES[body] or ("&" .. body .. ";")
    end))
end

-- comicInfo(xml) -> { title=, series=, ... } (only the fields the file
-- fills), or nil when it fills none.
function M.comicInfo(xml)
    if type(xml) ~= "string" then return nil end
    local out, any = {}, false
    for _i, k in ipairs(M.COMIC_FIELDS) do
        local tag = TAGS[k]
        local v = xml:match("<%s*" .. tag .. "%s*>(.-)</%s*" .. tag .. "%s*>")
        if v then
            v = unescape(v):gsub("\r\n", "\n"):match("^%s*(.-)%s*$")
            if v ~= "" then out[k] = v; any = true end
        end
    end
    return any and out or nil
end

-- encodeComic(t) -> one line of text (no newline or tab: it travels on the
-- background read's output line and is stored as it is); "" for nil.
-- decodeComic(s) -> the table again, or nil for "" or nil.
local SEP = "\31"
function M.encodeComic(t)
    if type(t) ~= "table" then return "" end
    local parts = {}
    for i, k in ipairs(M.COMIC_FIELDS) do
        local v = t[k]
        v = type(v) == "string" and v or ""
        parts[i] = v:gsub("\\", "\\\\"):gsub("\n", "\\n"):gsub("\t", "\\t"):gsub(SEP, "")
    end
    local s = table.concat(parts, SEP)
    return (s:gsub(SEP .. "+$", ""))
end
function M.decodeComic(s)
    if type(s) ~= "string" or s == "" then return nil end
    local out, any, i = {}, false, 0
    for v in (s .. SEP):gmatch("(.-)" .. SEP) do
        i = i + 1
        local k = M.COMIC_FIELDS[i]
        if not k then break end
        if v ~= "" then
            out[k] = v:gsub("\\(.)", { n = "\n", t = "\t", ["\\"] = "\\" })
            any = true
        end
    end
    return any and out or nil
end

-- isComic(fp) -> true for the archive formats a ComicInfo.xml is read from.
function M.isComic(fp)
    return type(fp) == "string" and COMIC[lowerExt(fp) or ""] == true
end

-- tellsDirection(fp) -> true for the formats a reading direction can be
-- found in.
function M.tellsDirection(fp)
    if type(fp) ~= "string" then return false end
    local ext = lowerExt(fp) or ""
    return ext == "epub" or COMIC[ext] == true
end

-- withArchive(fp, fn) -> fn(rd)'s results (up to three); the reader is
-- closed on every path.
local function withArchive(fp, fn)
    local Archiver = require("ffi/archiver")
    local rd = Archiver.Reader:new()
    if not rd:open(fp) then return nil end
    for _ in rd:iterate() do end -- luacheck: ignore
    local ok, a, b, c = pcall(fn, rd)
    pcall(function() rd:close() end)
    if not ok then return nil end
    return a, b, c
end

local function findEntry(rd, pred)
    for _i, e in ipairs(rd.entries) do
        if type(e) == "table" and type(e.path) == "string" and pred(e.path) then
            return e.path
        end
    end
    return nil
end

local function epub(fp)
    return withArchive(fp, function(rd)
        local container = rd.entries["META-INF/container.xml"]
                          and rd:extractToMemory("META-INF/container.xml")
        local opf_path = container and container:match('full%-path%s*=%s*"([^"]+)"')
        if opf_path then
            opf_path = opf_path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
        end
        if not (opf_path and rd.entries[opf_path]) then
            opf_path = findEntry(rd, function(p) return p:lower():match("%.opf$") end)
        end
        if not opf_path then return nil, false end
        local opf = rd:extractToMemory(opf_path)
        return Pubdate().fromOpf(opf), M.rtlFromOpf(opf)
    end)
end

local function comic(fp)
    return withArchive(fp, function(rd)
        local key = findEntry(rd, function(p)
            return p:lower():match("^comicinfo%.xml$") or p:lower():match("/comicinfo%.xml$")
        end)
        if not key then return nil, false, "" end
        local xml = rd:extractToMemory(key)
        return Pubdate().fromComicInfo(xml), M.rtlFromComicInfo(xml), M.encodeComic(M.comicInfo(xml))
    end)
end

-- read(fp) -> date | nil, rtl (true / false), comic
-- comic: a comic archive's ComicInfo fields, packed (encodeComic; "" when it
-- has none), or nil for every other format.
function M.read(fp)
    if type(fp) ~= "string" then return nil, false, nil end
    local ext = lowerExt(fp) or ""
    local reader = (ext == "epub" and epub) or (COMIC[ext] and comic) or nil
    if not reader then return Pubdate().read(fp), false, nil end
    local ok, date, rtl, ci = pcall(reader, fp)
    if not ok then return nil, false, COMIC[ext] and "" or nil end
    if COMIC[ext] and type(ci) ~= "string" then ci = "" end
    return date, rtl == true, ci
end

return M
