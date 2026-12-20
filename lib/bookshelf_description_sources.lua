-- bookshelf_description_sources.lua
-- Issue 623: find a book's description online. Asks Apple Books (the iTunes
-- Search API), Google Books and Open Library -- all three the Cover tab's
-- search already uses, none needing a key -- ISBN first (the exact edition), then title
-- and author, and returns every distinct description found, for the
-- Description tab to step through. Only on the reader's request (the tab's
-- Search online button), behind CoverFetch.runWhenOnline; call inside
-- Trapper:wrap so the per-source progress shows and the search can be
-- cancelled. Every source is pcall-guarded: one failing never sinks the rest.

local CoverFetch   = require("lib/bookshelf_cover_fetch")
local CoverSources = require("lib/bookshelf_cover_sources")
local _            = require("lib/bookshelf_i18n").gettext

local DescriptionSources = {}

local MAX_PER_SOURCE = 4
local MIN_CHARS = 40   -- shorter is a tagline or a stub, not a description

-- The text with its markup and spacing gone, lower-cased: two sources (or two
-- editions) carrying the same blurb, one as HTML, show once.
local function _key(text)
    local plain = text:gsub("<[^>]*>", " "):gsub("&%a+;", " "):gsub("&#%d+;", " ")
    plain = plain:gsub("[%s%p]+", " "):lower():gsub("^ ", "")
    return plain:sub(1, 200)
end

local function _usable(text)
    if type(text) ~= "string" then return false end
    local plain = text:gsub("<[^>]*>", ""):gsub("%s+", " ")
    return #plain >= MIN_CHARS
end

-- The first few names of a list of authors: Open Library lists everyone any
-- edition of a work was ever credited to, sixty and more for a classic.
local MAX_AUTHORS = 3
function DescriptionSources._authorLine(names)
    if type(names) ~= "table" then return nil end
    local line = table.concat(names, ", ", 1, math.min(#names, MAX_AUTHORS))
    if #names > MAX_AUTHORS then line = line .. "\xE2\x80\xA6" end
    return line ~= "" and line or nil
end

local function _add(out, seen, text, label, title, author)
    if not _usable(text) then return false end
    local k = _key(text)
    if seen[k] then return false end
    seen[k] = true
    out[#out + 1] = { text = text, source_label = label,
        title = type(title) == "string" and title or nil,
        author = type(author) == "string" and author or nil }
    return true
end

-- Apple Books: an ebook result's description is HTML.
local function _apple(book, out, seen)
    local terms = {}
    local isbn = CoverSources.isbnOf(book)
    if isbn then terms[#terms + 1] = isbn end
    local q = CoverSources.queryOf(book)
    if q ~= "" then terms[#terms + 1] = q end
    local n = 0
    for _u, term in ipairs(terms) do
        if n >= MAX_PER_SOURCE then break end
        local data = CoverFetch.getJson("https://itunes.apple.com/search?media=ebook&term="
            .. CoverSources.enc(term) .. "&limit=8")
        if data and type(data.results) == "table" then
            for _i, r in ipairs(data.results) do
                if n >= MAX_PER_SOURCE then break end
                if _add(out, seen, r.description, _("Apple Books"), r.trackName, r.artistName) then
                    n = n + 1
                end
            end
        end
    end
end

-- Google Books: volumeInfo.description, sometimes with simple markup.
local function _google(book, out, seen)
    local urls = {}
    local isbn = CoverSources.isbnOf(book)
    if isbn then
        urls[#urls + 1] = "https://www.googleapis.com/books/v1/volumes?q=isbn:"
            .. CoverSources.enc(isbn) .. "&country=US"
    end
    local q = CoverSources.queryOf(book)
    if q ~= "" then
        urls[#urls + 1] = "https://www.googleapis.com/books/v1/volumes?q="
            .. CoverSources.enc(q) .. "&maxResults=8&country=US"
    end
    local n = 0
    for _u, url in ipairs(urls) do
        if n >= MAX_PER_SOURCE then break end
        local data = CoverFetch.getJson(url)
        if data and type(data.items) == "table" then
            for _i, item in ipairs(data.items) do
                if n >= MAX_PER_SOURCE then break end
                local vi = type(item.volumeInfo) == "table" and item.volumeInfo or {}
                local author = DescriptionSources._authorLine(vi.authors)
                if _add(out, seen, vi.description, _("Google Books"), vi.title, author) then
                    n = n + 1
                end
            end
        end
    end
end

-- Open Library's descriptions are a little Markdown: "[text][1]" and
-- "[text](url)" links, the references listed at the end ("  [1]: url"),
-- rules of dashes. Plain text, its paragraphs kept.
function DescriptionSources._plainOpenLibrary(text)
    if type(text) == "table" then text = text.value end
    if type(text) ~= "string" then return nil end
    local lines = {}
    for line in (text:gsub("\r\n", "\n") .. "\n"):gmatch("(.-)\n") do
        if not line:match("^%s*%[[^%]]+%]:%s*%S+%s*$") and not line:match("^%s*%-%-%-+%s*$") then
            lines[#lines + 1] = line
        end
    end
    text = table.concat(lines, "\n")
    text = text:gsub("%[([^%]]+)%]%[[^%]]*%]", "%1"):gsub("%[([^%]]+)%]%(https?://[^%)]*%)", "%1")
    text = text:gsub("\n%s*\n[%s\n]*", "\n\n"):gsub("^%s+", ""):gsub("%s+$", "")
    return text
end

-- Open Library: a search (ISBN first, then title and author) finds works,
-- and each work's own record carries its description, so one request more
-- per work; only the first few.
local function _openLibrary(book, out, seen)
    local urls = {}
    local isbn = CoverSources.isbnOf(book)
    if isbn then
        urls[#urls + 1] = "https://openlibrary.org/search.json?isbn=" .. CoverSources.enc(isbn)
            .. "&limit=2&fields=key,title,author_name"
    end
    local q = CoverSources.queryOf(book)
    if q ~= "" then
        urls[#urls + 1] = "https://openlibrary.org/search.json?q=" .. CoverSources.enc(q)
            .. "&limit=4&fields=key,title,author_name"
    end
    local n, works, asked = 0, 0, {}
    for _u, url in ipairs(urls) do
        if n >= MAX_PER_SOURCE then break end
        local data = CoverFetch.getJson(url)
        if data and type(data.docs) == "table" then
            for _i, doc in ipairs(data.docs) do
                if n >= MAX_PER_SOURCE or works >= MAX_PER_SOURCE then break end
                local key = type(doc.key) == "string" and doc.key:match("^/works/OL%d+W$")
                if key and not asked[key] then
                    asked[key] = true
                    works = works + 1
                    local work = CoverFetch.getJson("https://openlibrary.org" .. key .. ".json")
                    local text = work and DescriptionSources._plainOpenLibrary(work.description)
                    local author = DescriptionSources._authorLine(doc.author_name)
                    if _add(out, seen, text, _("Open Library"), doc.title, author) then
                        n = n + 1
                    end
                end
            end
        end
    end
end

-- searchOnline(book) -> { { text, source_label, title, author }, ... }:
-- Apple's first, then Google's, then Open Library's, each source's ISBN
-- matches before its title ones. Empty when nothing was found (or the book has no title).
function DescriptionSources.searchOnline(book)
    local out, seen = {}, {}
    if type(book) ~= "table" then return out end
    local Trapper
    local ok_t, T = pcall(require, "ui/trapper")
    if ok_t then Trapper = T end
    local function info(msg)
        if Trapper and Trapper.info then pcall(function() Trapper:info(msg) end) end
    end
    -- Only the sources left on under Online tools > Description search sources.
    local Sources = require("lib/bookshelf_search_sources")
    local function ask(id, msg, fn)
        if not Sources.isOn("description", id) then return end
        info(msg); pcall(fn, book, out, seen)
    end
    ask("apple",        _("Searching Apple Books\xE2\x80\xA6"),  _apple)
    ask("google",       _("Searching Google Books\xE2\x80\xA6"), _google)
    ask("open_library", _("Searching Open Library\xE2\x80\xA6"), _openLibrary)
    if Trapper and Trapper.clear then pcall(function() Trapper:clear() end) end
    return out
end

return DescriptionSources
