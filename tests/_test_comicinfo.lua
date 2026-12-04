-- tests/_test_comicinfo.lua
-- A comic archive's ComicInfo.xml (issue 482): what is read out of it
-- (lib/bookshelf_file_facts), the background read storing it with the date
-- and direction (lib/bookshelf_published), and the shelf's records taking
-- the comic's title, writers, series and blurb where KOReader has only the
-- file name (lib/bookshelf_book_repository).
-- Usage (from plugin root): lua tests/_test_comicinfo.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

-- Facts: an in-memory stand-in with put's merge rule (false clears).
local rows = {}
package.loaded["lib/bookshelf_book_facts_db"] = {
    get = function(fp) return rows[fp] end,
    put = function(fp, f)
        local e = rows[fp] or {}
        for k, v in pairs(f) do if v == false then e[k] = nil else e[k] = v end end
        rows[fp] = e
    end,
    flushSoon = function() end,
    prefetch = function() end,
    publishedMap = function()
        local m = {}
        for fp, e in pairs(rows) do
            if e.pd ~= nil or e.rtl ~= nil then m[fp] = { pd = e.pd, pdm = e.pdm, rtl = e.rtl } end
        end
        return m
    end,
    comicMap = function()
        local m = {}
        for fp, e in pairs(rows) do if e.ci ~= nil then m[fp] = e.ci end end
        return m
    end,
}
local scheduled = {}
package.loaded["ui/uimanager"] = { scheduleIn = function(_s, _d, fn) scheduled[#scheduled + 1] = fn end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return 7 end }
local store = {}
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(k) return store[k] end,
    save = function(k, v) store[k] = v end,
    nilOrTrue = function(k) return store[k] ~= false end,
}
package.loaded["lib/bookshelf_pubdate"] = dofile("lib/bookshelf_pubdate.lua")
local FileFacts = dofile("lib/bookshelf_file_facts.lua")
package.loaded["lib/bookshelf_file_facts"] = FileFacts
local Published = dofile("lib/bookshelf_published.lua")
package.loaded["lib/bookshelf_published"] = Published

local spawned
local function reset()
    rows, scheduled, spawned = {}, {}, {}
    store = { pubdate_reader_version = Published.READER_VERSION }
    Published._reset()
    Published._spawn = function(batch, done) spawned[#spawned + 1] = { batch = batch, done = done } end
end
local function tick()
    local s = scheduled; scheduled = {}
    for _i, fn in ipairs(s) do fn() end
end

local SAGA = [==[<?xml version="1.0" encoding="utf-8"?>
<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <Title>Chapter One &amp; Two</Title>
  <Series>Saga</Series>
  <Number>3</Number>
  <Volume></Volume>
  <Summary><![CDATA[Alana & Marko run.]]>
Line two &#8212; &#x263A;</Summary>
  <Writer>Brian K. Vaughan</Writer>
  <Penciller>Fiona Staples</Penciller>
  <Genre>Sci-Fi, Fantasy</Genre>
  <LanguageISO>en</LanguageISO>
  <Manga>No</Manga>
</ComicInfo>]==]

-- ── What the file says ──────────────────────────────────────────────────────

t.test("ComicInfo: the fields a comic fills, entities and CDATA decoded", function()
    local c = FileFacts.comicInfo(SAGA)
    eq(c.title, "Chapter One & Two")
    eq(c.series, "Saga")
    eq(c.number, "3")
    eq(c.volume, nil, "an empty element is not a value")
    eq(c.summary, "Alana & Marko run.\nLine two \226\128\148 \226\152\186")
    eq(c.writer, "Brian K. Vaughan")
    eq(c.penciller, "Fiona Staples")
    eq(c.genre, "Sci-Fi, Fantasy")
    eq(c.language, "en")
end)

t.test("ComicInfo with none of the fields, or no file, is nil", function()
    eq(FileFacts.comicInfo("<ComicInfo><Manga>YesAndRightToLeft</Manga><PageCount>20</PageCount></ComicInfo>"), nil)
    eq(FileFacts.comicInfo("<ComicInfo><Title>  </Title></ComicInfo>"), nil)
    eq(FileFacts.comicInfo(nil), nil)
end)

t.test("packed fields carry no tab or newline, and come back as they were", function()
    local c = { title = "A\tB", summary = "one\ntwo \\ three\31", writer = "W" }
    local s = FileFacts.encodeComic(c)
    assert(not s:find("[\t\n]"), "a tab or newline would break the child's line")
    local back = FileFacts.decodeComic(s)
    eq(back.title, "A\tB")
    eq(back.summary, "one\ntwo \\ three", "the separator is dropped, the rest kept")
    eq(back.writer, "W")
    eq(back.series, nil)
    eq(FileFacts.encodeComic(nil), "")
    eq(FileFacts.decodeComic(""), nil)
end)

t.test("wiring: the archive read hands back all three answers", function()
    -- withArchive returned two values, and the comic's fields were lost on the
    -- way out of the background read (every comic stored as "none found").
    local ff = io.open("lib/bookshelf_file_facts.lua"):read("*a")
    assert(ff:find("local ok, a, b, c = pcall(fn, rd)", 1, true) and ff:find("return a, b, c", 1, true))
end)

t.test("only comic archives carry it", function()
    for _i, fp in ipairs({ "/a.cbz", "/a.CBR", "/a.cb7", "/a.cbt" }) do assert(FileFacts.isComic(fp), fp) end
    for _i, fp in ipairs({ "/a.epub", "/a.pdf", "/a.zip", "OPDS" }) do assert(not FileFacts.isComic(fp), fp) end
end)

-- ── The background read ─────────────────────────────────────────────────────

t.test("not read yet: nil for now, queued once, stored and announced", function()
    reset()
    local heard
    Published.on_comic = function(fps) heard = fps end
    eq(Published.comic("/c/saga3.cbz"), nil)
    eq(Published.comic("/c/saga3.cbz"), nil)
    tick()
    eq(#spawned, 1)
    eq(#spawned[1].batch, 1, "queued once")
    local packed = FileFacts.encodeComic(FileFacts.comicInfo(SAGA))
    spawned[1].done({ ["/c/saga3.cbz"] = { date = "2012", rtl = 0, mtime = 7, ci = packed } })
    eq(rows["/c/saga3.cbz"].ci, packed)
    eq(heard and heard[1], "/c/saga3.cbz", "the shelf hears")
    eq(Published.comic("/c/saga3.cbz").series, "Saga")
    eq(Published.info({ filepath = "/c/saga3.cbz" }), "2012", "the date came in the same read")
end)

t.test("a comic with no ComicInfo is read once and stays quiet", function()
    reset()
    local heard
    Published.on_comic = function(fps) heard = fps end
    Published.comic("/c/bare.cbz")
    tick()
    spawned[1].done({ ["/c/bare.cbz"] = { date = "", rtl = 0, mtime = 7, ci = "" } })
    eq(rows["/c/bare.cbz"].ci, "", "read, none found")
    eq(heard, nil)
    eq(Published.comic("/c/bare.cbz"), nil)
    Published._reset()
    Published._spawn = function(batch, done) spawned[#spawned + 1] = { batch = batch, done = done } end
    Published.comic("/c/bare.cbz")
    tick()
    eq(#spawned, 1, "not read again next session")
end)

t.test("a comic read before for its direction is read once more for its fields", function()
    reset()
    rows["/c/old.cbz"] = { pd = "", pdm = 7, rtl = 1 }
    eq(Published.comic("/c/old.cbz"), nil)
    tick()
    eq(#spawned, 1)
end)

t.test("other formats are never read for it", function()
    reset()
    eq(Published.comic("/b/a.epub"), nil)
    eq(Published.comic("/b/a.pdf"), nil)
    tick()
    eq(#spawned, 0)
end)

t.test("the reader's date stays when the fields are read; forget reads them again", function()
    reset()
    rows["/c/u.cbz"] = { pd = "1990", pdm = Published.USER_MTIME }
    Published.comic("/c/u.cbz")
    tick()
    spawned[1].done({ ["/c/u.cbz"] = { date = "2001", rtl = 0, mtime = 7, ci = FileFacts.encodeComic({ title = "T" }) } })
    eq(rows["/c/u.cbz"].pd, "1990")
    eq(Published.comic("/c/u.cbz").title, "T")
    Published.forget("/c/u.cbz", 99)
    eq(rows["/c/u.cbz"].ci, nil, "Refresh metadata clears the fields")
    eq(rows["/c/u.cbz"].pd, "1990", "and keeps the reader's date")
end)

-- ── The shelf's records ─────────────────────────────────────────────────────

local src = io.open("lib/bookshelf_book_repository.lua"):read("*a")
local function grab(pattern, what)
    local s = src:match(pattern)
    assert(s, what .. " moved")
    return s
end
local chunk = grab("\n(local function splitAuthors%(s, fp%)\n.-\nend)\n", "splitAuthors") .. "\n"
    .. grab("\n(local function _cpText%(cp, key%)\n.-\nend)\n", "_cpText") .. "\n"
    .. grab("\n(function Repo%._withComicInfo%(fp, info%)\n.-\nend)\n", "_withComicInfo") .. "\n"
    .. grab("\n(local function _resolveTextMeta%(filepath, cb, info, cp%)\n.-\nend)\n", "_resolveTextMeta")
    .. "\nreturn Repo, _resolveTextMeta"
local comics = {}
local env = setmetatable({
    Repo = {},
    _isFb2 = function() return false end,
    require = function(m)
        if m == "lib/bookshelf_published" then return { comic = function(fp) return comics[fp] end } end
        return require(m)
    end,
}, { __index = _G })
local f = assert((loadstring or load)(chunk, "repo", "t", env))
if setfenv then setfenv(f, env) end
local Repo, resolve = f()

local function text(fp, info, cb, cp)
    return resolve(fp, cb, Repo._withComicInfo(fp, info), cp)
end

t.test("records: the comic's title, writer and series over the file name", function()
    comics["/c/saga3.cbz"] = FileFacts.comicInfo(SAGA)
    local out = text("/c/saga3.cbz", { title = "saga_003" })
    eq(out.title, "Chapter One & Two")
    eq(out.authors and out.authors[1], "Brian K. Vaughan")
    eq(out.series_name, "Saga")
    eq(out.series_num, "3")
    eq(out.lang, "en")
    local info = Repo._withComicInfo("/c/saga3.cbz", { title = "saga_003" })
    eq(info.description, "Alana & Marko run.\nLine two \226\128\148 \226\152\186")
    eq(info.keywords, "Sci-Fi, Fantasy", "genres come through the keywords")
end)

t.test("records: no title names the issue by series and number; several writers", function()
    comics["/c/x.cbz"] = { series = "Hellboy", number = "1.5", writer = "Mike Mignola, John Byrne" }
    local out = text("/c/x.cbz", {})
    eq(out.title, "Hellboy #1.5")
    eq(out.series_num, "1.5")
    eq(#out.authors, 2)
    eq(out.authors[2], "John Byrne")
    comics["/c/v.cbz"] = { series = "Akira", volume = "2", penciller = "Katsuhiro Otomo" }
    out = text("/c/v.cbz", {})
    eq(out.title, "Akira, Vol. 2")
    eq(out.series_num, "2")
    eq(out.authors[1], "Katsuhiro Otomo", "the artist when no writer is named")
end)

t.test("records: custom metadata and calibre still win; no ComicInfo leaves KOReader's", function()
    comics["/c/saga3.cbz"] = FileFacts.comicInfo(SAGA)
    local out = text("/c/saga3.cbz", {}, nil, { title = "My title", authors = "Me" })
    eq(out.title, "My title")
    eq(out.authors[1], "Me")
    out = text("/c/saga3.cbz", {}, { title = "Cal", authors = { "C" }, series = "S", series_index = 9 })
    eq(out.title, "Cal")
    eq(out.series_name, "S")
    eq(out.series_num, "9")
    local info = { title = "plain" }
    eq(Repo._withComicInfo("/c/none.cbz", info), info, "untouched, not copied")
end)

t.test("wiring: both record builders take the comic's fields; the shelf rebuilds", function()
    assert(src:find("info = Repo._withComicInfo(filepath, info)", 1, true), "buildBookMeta")
    assert(src:find("info = Repo._withComicInfo(fp, info or {})", 1, true), "light records")
    local w = io.open("lib/bookshelf_widget.lua"):read("*a")
    assert(w:find('require("lib/bookshelf_published").on_comic = self._on_comic_found', 1, true))
    assert(w:find("comicInfoReady(fps)", 1, true))
end)

t.done()
