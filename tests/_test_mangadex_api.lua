-- Headless tests for lib/bookshelf_mangadex_api.lua: URLs and the meaning of
-- MangaDex's answers, checked against real responses captured 2026-11-28
-- (tests/fixtures/mangadex). A JSON null arrives as a sentinel, not nil, as
-- it does from KOReader's decoders.
package.path = "./?.lua;./?/init.lua;" .. package.path

local A = dofile("lib/bookshelf_mangadex_api.lua")
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()

local NULL = function() end   -- what a decoder gives for JSON null
local function fixture(name)
    return assert(loadfile("tests/fixtures/mangadex/" .. name .. ".lua"))(NULL)
end

local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
end

t.test("query: arrays repeat key[] and brackets are always encoded", function()
    local q = A.query{ { "limit", 5 }, { "includes", { "cover_art", "author" } },
                       { "order[rating]", "desc" }, { "skip", nil }, { "off", false } }
    eq(q, "limit=5&includes%5B%5D=cover_art&includes%5B%5D=author&order%5Brating%5D=desc", "query")
end)

t.test("ratingsFor: levels are cumulative, anything unknown safe only", function()
    eq(table.concat(A.ratingsFor("safe"), ","), "safe")
    eq(table.concat(A.ratingsFor(nil), ","), "safe")
    eq(table.concat(A.ratingsFor("bogus"), ","), "safe")
    eq(table.concat(A.ratingsFor("all"), ","), "safe,suggestive,erotica,pornographic")
end)

t.test("mangaListUrl: popular asks by follows, in the reader's language", function()
    local url = A.mangaListUrl({ list = "popular" }, { lang = "es-la", rating = "safe", no_long_strip = true }, 30, 30)
    assert(url:find("^https://api%.mangadex%.org/manga%?"), url)
    assert(url:find("order%5BfollowedCount%5D=desc", 1, true), "order")
    assert(url:find("availableTranslatedLanguage%5B%5D=es-la", 1, true), "language")
    assert(url:find("contentRating%5B%5D=safe", 1, true), "rating")
    assert(not url:find("suggestive", 1, true), "only safe")
    assert(url:find("excludedTags%5B%5D=" .. A.TAG_LONG_STRIP, 1, true), "long strip excluded")
    assert(url:find("offset=30", 1, true) and url:find("limit=30", 1, true), "paging")
end)

t.test("mangaListUrl: search without text falls back to popularity", function()
    local url = A.mangaListUrl({ list = "search" }, {}, 0, 10)
    assert(url:find("order%5BfollowedCount%5D", 1, true), url)
    url = A.mangaListUrl({ list = "search", query = "frieren & co" }, {}, 0, 10)
    assert(url:find("title=frieren%20%26%20co", 1, true), url)
    assert(url:find("order%5Brelevance%5D", 1, true), url)
end)

t.test("mangaListUrl: ids lists skip the language filter; downloaded has none", function()
    local url = A.mangaListUrl({ list = "follows" }, { ids = { "a", "b" } }, 0, 2)
    assert(url:find("ids%5B%5D=a&ids%5B%5D=b", 1, true), url)
    assert(not url:find("availableTranslatedLanguage", 1, true), "own lists show what is there")
    eq(A.mangaListUrl({ list = "downloaded" }, {}, 0, 10), nil, "offline list")
end)

t.test("mangaList: real popular page", function()
    local list, total = A.mangaList(fixture("manga_list_popular"), "en")
    eq(#list, 3, "count")
    assert(total > 1000, "total")
    local m = list[1]
    eq(m.id, "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0")
    eq(m.title, "Solo Leveling", "English title from altTitles over ko-ro")
    assert(#m.authors >= 1, "authors")
    assert(m.cover_file and m.cover_file:find("%.%a+$"), "cover file")
    eq(m.long_strip, true, "Solo Leveling is a long strip")
    eq(m.rating, "safe")
    eq(m.original_language, "ko")
end)

t.test("chapter numbers with several parts keep their place and their own identity", function()
    -- tonumber("10.5.1") is nil, and "5-2" read as 5: the first collapsed
    -- every such chapter into one "no number", the second made part 2 an
    -- upload of chapter 5. Either way pickChapters dropped one.
    local function ch(id, num) return { id = id, chapter = num, pages = 3, group_id = "g", readable_at = id } end
    local picked = A.pickChapters({ ch("a", "5"), ch("b", "5-2"), ch("c", "10.5.1"), ch("d", "10.5.2"),
                                    ch("e", "10.5"), ch("f", "6"), ch("g", "1.0"), ch("h", "1") })
    local order = {}
    for _i, c in ipairs(picked) do order[#order + 1] = c.chapter end
    eq(table.concat(order, " "), "1.0 5 5-2 6 10.5 10.5.1 10.5.2")   -- 1.0 and 1 are one chapter
    -- the plain cases still compare as numbers
    assert(A.chapterLess({ id = "x", chapter = "10.25" }, { id = "y", chapter = "10.5" }), "10.25 before 10.5")
    assert(A.chapterLess({ id = "x", chapter = "9" }, { id = "y", chapter = "10" }), "9 before 10")
end)

t.test("titleOf: the main title's qualifier comes along with an alt name", function()
    -- MangaDex's English name for Chiikawa's strip entry drops what tells it
    -- from the collected one: "(Webcomic Pages)" is only on the main title.
    local strips = { title = { ["ja-ro"] = "Chiikawa: Nanka Chiisakute Kawaii Yatsu (Webcomic Pages)" },
                     altTitles = { { en = "Something small and cute" } } }
    eq(A.titleOf(strips, "en"), "Something small and cute (Webcomic Pages)")
    -- already there (any case): not twice
    local has = { title = { ["ja-ro"] = "Foo (Official Colored)" },
                  altTitles = { { en = "Foo (official colored)" } } }
    eq(A.titleOf(has, "en"), "Foo (official colored)")
    -- no qualifier: as before
    local plain = { title = { ["ja-ro"] = "Sousou no Frieren" }, altTitles = { { en = "Frieren" } } }
    eq(A.titleOf(plain, "en"), "Frieren")
    -- the main title itself in the reader's language: left alone
    local own = { title = { en = "Bar (Doujinshi)" }, altTitles = {} }
    eq(A.titleOf(own, "en"), "Bar (Doujinshi)")
    -- only a qualifier at the END of the main title
    local mid = { title = { ["ja-ro"] = "Baz (Remake) Returns" }, altTitles = { { en = "Baz Returns" } } }
    eq(A.titleOf(mid, "en"), "Baz Returns")
end)

t.test("titleOf: own language, then English, then any (sorted)", function()
    local attr = { title = { ["ja-ro"] = "Sousou no Frieren" },
                   altTitles = { { ja = "葬送のフリーレン" }, { en = "Frieren" }, { ["es-la"] = "Frieren: Más allá" } } }
    eq(A.titleOf(attr, "en"), "Frieren")
    eq(A.titleOf(attr, "es-la"), "Frieren: Más allá")
    eq(A.titleOf(attr, "fr"), "Frieren")
    eq(A.titleOf({ title = { ["ja-ro"] = "X" }, altTitles = NULL }, "en"), "X", "null altTitles")
    eq(A.titleOf({ title = {} }, "en"), nil, "empty array title")
end)

t.test("feed: chapters parse, and externals never win", function()
    local raw = fixture("manga_feed")
    local chapters = {}
    for _i, c in ipairs(raw.data) do chapters[#chapters + 1] = A.chapter(c) end
    assert(#chapters > 3, "parsed")
    local ext = 0
    for _i, c in ipairs(chapters) do if c.external then ext = ext + 1 end end
    assert(ext > 0, "fixture has external chapters")
    local picked = A.pickChapters(chapters)
    local seen = {}
    for _i, c in ipairs(picked) do
        assert(not c.external and c.pages > 0, "readable only")
        local k = c.chapter or c.id
        assert(not seen[k], "one upload per chapter: " .. tostring(k))
        seen[k] = true
    end
    for i = 2, #picked do
        assert(A.numKey(picked[i - 1].chapter) <= A.numKey(picked[i].chapter), "reading order")
    end
end)

t.test("pickChapters: the bigger group's run wins a duplicate", function()
    local function ch(id, n, g, pages, ext) return { id = id, chapter = n, group_id = g, pages = pages or 10, external = ext } end
    local picked = A.pickChapters{
        ch("a1", "1", "A"), ch("a2", "2", "A"), ch("a3", "3", "A"),
        ch("b2", "2", "B"),
        ch("x3", "3", "X", 0, true),
        { id = "extra", chapter = nil, pages = 5, title = "Extra" },
        ch("dead", "4", "B", 0),
    }
    local ids = {}
    for _i, c in ipairs(picked) do ids[#ids + 1] = c.id end
    eq(table.concat(ids, ","), "a1,a2,a3,extra", "picked")
end)

t.test("numKey: decimals between, unnumbered last", function()
    assert(A.numKey("12") < A.numKey("12.5") and A.numKey("12.5") < A.numKey("13"))
    eq(A.numKey(nil), math.huge)
    eq(A.numKey("none"), math.huge)
end)

t.test("byVolume: volumes in number order, no-volume chapters loose", function()
    local vols, loose = A.byVolume{
        { id = "1", volume = "2", chapter = "5" }, { id = "2", volume = "10", chapter = "40" },
        { id = "3", volume = "2", chapter = "6" }, { id = "4", chapter = "41" },
        { id = "5", volume = "none", chapter = "42" },
    }
    eq(#vols, 2); eq(vols[1].volume, "2"); eq(vols[2].volume, "10")
    eq(#vols[1].chapters, 2)
    eq(#loose, 2)
end)

t.test("feedUrl: a bare probe leaves out names, keeps links out", function()
    local url = A.feedUrl("m1", { lang = "fr", limit = 1, bare = true }, 0)
    assert(url:find("limit=1&", 1, true), url)
    assert(not url:find("includes", 1, true), "bare")
    assert(url:find("includeExternalUrl=0", 1, true), "no publisher links")
    assert(url:find("translatedLanguage%5B%5D=fr", 1, true), "language")
    local full = A.feedUrl("m1", {}, 500)
    assert(full:find("includes%5B%5D=scanlation_group", 1, true), "full feed names groups")
    assert(full:find("offset=500", 1, true))
end)

t.test("volumeCovers: reader's language, else Japanese edition", function()
    local covers = A.volumeCovers(fixture("cover_list_volumes"), "en")
    assert(covers["1"], "volume 1 cover")
    local data = { data = {
        { attributes = { volume = "1", fileName = "fr.jpg", locale = "fr" } },
        { attributes = { volume = "1", fileName = "ja.jpg", locale = "ja" } },
        { attributes = { volume = "2", fileName = "en.jpg", locale = "en" } },
        { attributes = { volume = "2", fileName = "ja2.jpg", locale = "ja" } },
    } }
    local c = A.volumeCovers(data, "en")
    eq(c["1"], "ja.jpg"); eq(c["2"], "en.jpg")
end)

t.test("pageUrls: real at-home answer; external chapter has none", function()
    local urls, base = A.pageUrls(fixture("at_home_server"), false)
    assert(urls and #urls > 3, "pages")
    assert(urls[1]:find("^https://[^/]+/data/%x+/A1%-"), urls[1])
    local saver = A.pageUrls(fixture("at_home_server"), true)
    assert(saver[1]:find("/data%-saver/"), "data saver")
    eq(A.needsReport(base), true, "@Home node is reported")
    eq(A.needsReport("https://uploads.mangadex.org"), false)
    local none, why = A.pageUrls(fixture("external_chapter_athome"), false)
    eq(none, nil); eq(why, "no_pages")
end)

t.test("errorOf: the offset cap answer", function()
    local why = A.errorOf(fixture("error_offset_cap"))
    assert(why and why:find("too large"), tostring(why))
    eq(A.errorOf({ result = "ok" }), nil)
end)

t.test("coverUrl: thumbnails hang off the full file name", function()
    eq(A.coverUrl("m", "c.png", 512), "https://uploads.mangadex.org/covers/m/c.png.512.jpg")
    eq(A.coverUrl("m", "c.png"), "https://uploads.mangadex.org/covers/m/c.png")
    eq(A.coverUrl("m", NULL, 512), nil)
end)

t.test("uuidIn: a pasted link or a bare id", function()
    eq(A.uuidIn("https://mangadex.org/list/0F2A6D6E-1111-2222-3333-444455556666/my-list"),
       "0f2a6d6e-1111-2222-3333-444455556666")
    eq(A.uuidIn("nothing here"), nil)
end)

t.test("chapterFileName: sortable and safe on FAT32", function()
    eq(A.chapterFileName("Frieren: Beyond?", { volume = "3", chapter = "12.5", id = "x" }),
       "Frieren Beyond Vol.03 Ch.012.5.cbz")
    eq(A.chapterFileName("A/B", { chapter = "1", id = "x" }), "A B Ch.001.cbz")
    local f = A.chapterFileName("T", { title = "Oneshot", id = "abcdef1234" })
    eq(f, "T Oneshot abcdef12.cbz")
end)

t.test("safeName: a cut name ends on a word, with no unclosed bracket", function()
    local title = "The Reincarnator Who Was Repairing Junk in the Lower Slums [Isekai Edition]"
    eq(A.safeName(title, 60), "The Reincarnator Who Was Repairing Junk in the Lower Slums")
    eq(A.safeName("Alpha Beta Gamma Delta", 13), "Alpha Beta")
    eq(A.safeName("Short (one)", 60), "Short (one)")         -- not cut: untouched
    eq(A.safeName("Name: subtitle here", 6), "Name")
end)

t.test("safeName: cuts on a UTF-8 boundary", function()
    local s = A.safeName(string.rep("é", 50), 9)   -- 2 bytes each
    eq(#s, 8)
    eq(A.safeName("  ...  "), "Untitled")
end)

t.test("comicInfo: escapes and credits the group", function()
    local xml = A.comicInfo({ title = "A & B", authors = { "X" }, original_language = "ja" },
                            { id = "c1", chapter = "2", title = "<Hi>", groups = { "G" }, pages = 20, lang = "en" })
    assert(xml:find("<Series>A &amp; B</Series>", 1, true), "series")
    assert(xml:find("<Title>&lt;Hi&gt;</Title>", 1, true), "title")
    assert(xml:find("<Translator>G</Translator>", 1, true), "group credit")
    assert(xml:find("YesAndRightToLeft", 1, true), "manga direction")
end)

t.test("comicInfo: a chapter's notes link its title", function()
    local xml = A.comicInfo({ id = "m-1", title = "T", authors = {} }, { id = "c1", chapter = "2" })
    assert(xml:find("<Web>" .. A.SITE .. "/chapter/c1</Web>", 1, true), "chapter link")
    assert(xml:find("<Notes>Downloaded from MangaDex. " .. A.SITE .. "/title/m-1</Notes>", 1, true), "title link")
end)

t.test("plainText: links footer and markdown links go", function()
    eq(A.plainText("A **bold** [site](http://x).\n\n---\n[Links](y)"), "A bold site.")
    eq(A.plainText("One.  \nTwo."), "One.\nTwo.", "line-break spaces")
end)

t.test("listMangaIds / statuses / readMarkers", function()
    local M1, M2 = "11111111-2222-3333-4444-555555555555", "66666666-7777-8888-9999-aaaaaaaaaaaa"
    local ids, name = A.listMangaIds{ data = { attributes = { name = "Mine" },
        relationships = { { type = "manga", id = M1 }, { type = "user", id = "u" }, { type = "manga", id = M2 },
                          { type = "manga", id = "../../etc" } } } }
    eq(table.concat(ids, ","), M1 .. "," .. M2); eq(name, "Mine")
    local st = A.statuses{ statuses = { [M1] = "reading", [M2] = NULL, ["x/../y"] = "reading" } }
    eq(st[M1], "reading"); eq(st[M2], nil); eq(st["x/../y"], nil)
    local rm = A.readMarkers{ data = { M1, "nope" } }
    assert(rm[M1] and not rm.nope)
end)

t.test("ids that are not UUIDs are refused before they reach a path", function()
    eq(A.chapter({ id = "x/../../../foo", attributes = { pages = 3 } }), nil, "chapter")
    eq(A.manga({ id = "../covers", attributes = {} }), nil, "manga")
    assert(A.isId("3c652754-fbf7-4465-be54-f61e50eadc5a"))
    eq(A.isId("3c652754-fbf7-4465-be54-f61e50eadc5a/.."), nil)
end)

t.test("manga: every tag keeps its id, not just genres and themes", function()
    local m = A.manga({ id = "b129c748-5fb9-4fce-aa3d-f6a016a4fe6b", attributes = { tags = {
        { id = "0234a31e-a729-4e28-9d6a-3f87c4966b9e", attributes = { name = { en = "Award Winning" }, group = "format" } },
        { id = "391b0423-d847-456f-aff0-8b0cfc03066b", attributes = { name = { en = "Action" }, group = "genre" } },
    } } }, "en")
    local groups = {}
    for _i, t in ipairs(m.tag_ids) do groups[#groups + 1] = t.group .. ":" .. t.name end
    eq(table.concat(groups, " "), "format:Award Winning genre:Action")
end)

t.test("tags: every group MangaDex filters by, grouped as its site does", function()
    local function tag(id, name, group)
        return { id = id, type = "tag", attributes = { name = { en = name }, group = group } }
    end
    local list = A.tags({ result = "ok", data = {
        tag("11111111-1111-4111-8111-000000000001", "Romance", "genre"),
        tag("11111111-1111-4111-8111-000000000002", "Long Strip", "format"),
        tag("11111111-1111-4111-8111-000000000003", "School Life", "theme"),
        tag("11111111-1111-4111-8111-000000000004", "Gore", "content"),
        tag("11111111-1111-4111-8111-000000000005", "Action", "genre"),
    } })
    local out = {}
    for _i, t in ipairs(list) do out[#out + 1] = t.group .. ":" .. t.name end
    eq(table.concat(out, " "), "genre:Action genre:Romance theme:School Life format:Long Strip content:Gore")
end)

t.test("a shelf that asks for long strips gets them, whatever the setting", function()
    -- Hiding long strips adds the tag to excludedTags; included as well,
    -- MangaDex returns nothing.
    local url = A.mangaListUrl({ list = "genre", tags = { A.TAG_LONG_STRIP } }, { no_long_strip = true }, 0, 30)
    assert(not url:find("excludedTags", 1, true), url)
end)

t.test("manga: related titles come with their relation", function()
    local m = A.manga({ id = "b129c748-5fb9-4fce-aa3d-f6a016a4fe6b", attributes = { title = { en = "C" } },
        relationships = {
            { id = "d104c1c3-5d20-484d-9f36-24f149a6c889", type = "manga", related = "preserialization" },
            { id = "not-an-id", type = "manga", related = "sequel" },
            { id = "11111111-1111-4111-8111-111111111111", type = "author", attributes = { name = "N" } },
        } }, "en")
    eq(#m.related, 1)
    eq(m.related[1].id, "d104c1c3-5d20-484d-9f36-24f149a6c889")
    eq(m.related[1].rel, "preserialization")
    eq(A.manga({ id = "b129c748-5fb9-4fce-aa3d-f6a016a4fe6b", attributes = {} }, "en").related, nil, "none: nil")
end)

t.test("Popular this month: most followed of the titles added in 30 days", function()
    local real = A._now
    A._now = function() return os.time({ year = 2026, month = 11, day = 30, hour = 15 }) end
    local url = A.mangaListUrl({ list = "trending" }, { lang = "en" }, 0, 30)
    A._now = real
    assert(url, "a catalogue list")
    assert(url:find("order%5BfollowedCount%5D=desc", 1, true), url)
    -- a day's cutoff, so the URL (and its cache) holds for the day
    assert(url:find("createdAtSince=2026-10-31T00%3A00%3A00", 1, true)
        or url:find("createdAtSince=2026-10-31T00:00:00", 1, true), url)
    assert(not A.mangaListUrl({ list = "popular" }, { lang = "en" }, 0, 30):find("createdAtSince", 1, true),
        "Popular is all-time")
end)

t.test("pageUrls: a quality with no files falls back to the other", function()
    -- A chapter can have data-saver pages and no originals, or the reverse;
    -- the download failed with "no pages" when the one asked for was empty.
    local function ah(data, saver)
        return { result = "ok", baseUrl = "https://x.mangadex.network",
                 chapter = { hash = "h", data = data, dataSaver = saver } }
    end
    local urls = A.pageUrls(ah({}, { "s1.jpg" }), false)
    eq(urls and urls[1], "https://x.mangadex.network/data-saver/h/s1.jpg")
    urls = A.pageUrls(ah({ "d1.png" }, {}), true)
    eq(urls and urls[1], "https://x.mangadex.network/data/h/d1.png")
    eq((A.pageUrls(ah({}, {}), true)), nil, "neither: still no pages")
end)

t.test("pageUrls: an image server must be https, page names plain", function()
    local function ah(base, files)
        return { baseUrl = base, chapter = { hash = "abc", data = files } }
    end
    eq((A.pageUrls(ah("-o/tmp/x", { "1.jpg" }))), nil, "option-looking base")
    eq((A.pageUrls(ah("file:///etc", { "1.jpg" }))), nil, "file url")
    eq((A.pageUrls(ah("https://node.mangadex.network", { "../1.jpg" }))), nil, "page name with a path")
    assert(A.pageUrls(ah("https://node.mangadex.network:443", { "A1-x.jpg" })), "a real one")
end)

t.test("statistics: the Bayesian score and follows, by title", function()
    local id = "77bee52c-d2d6-44ad-a33a-1734c1fe696a"
    local st = A.statistics({ result = "ok", statistics = {
        [id] = { rating = { average = 9.19, bayesian = 9.18 }, follows = 240774 },
        ["not-an-id"] = { rating = { bayesian = 5 } },
        ["6e44705b-9f80-42f6-9ebb-1141fbe8320e"] = { rating = { average = function() end, bayesian = 0 }, follows = 3 },
    } })
    assert(st[id].score == 9.18 and st[id].follows == 240774)
    assert(st["not-an-id"] == nil, "ids only")
    assert(st["6e44705b-9f80-42f6-9ebb-1141fbe8320e"].score == nil, "no rating yet: no score")
    assert(A.statisticsUrl({ id }):find("statistics/manga?manga%5B%5D=" .. id, 1, true))
end)

t.test("genre, similar and author lists: tags in and out, the person", function()
    local g1, g2 = "391b0423-d847-456f-aff0-8b0cfc03066b", "423e2eae-a7a2-4a8b-ac03-a8351462d71d"
    local u = A.mangaListUrl({ list = "genre", tags = { g1 }, exclude = { g2 } }, { lang = "en", no_long_strip = true }, 0, 30)
    assert(u:find("includedTags%5B%5D=" .. g1, 1, true) and u:find("includedTagsMode=AND", 1, true), u)
    assert(u:find("excludedTags%5B%5D=" .. A.TAG_LONG_STRIP, 1, true) and u:find("excludedTags%5B%5D=" .. g2, 1, true), u)
    assert(u:find("order%5BfollowedCount%5D=desc", 1, true), u)
    local a = A.mangaListUrl({ list = "author", author = g1 }, {}, 0, 30)
    assert(a:find("authorOrArtist=" .. g1, 1, true), a)
    assert(A.mangaListUrl({ list = "genre", tags = { "not-an-id" } }, {}, 0, 30):find("includedTags", 1, true) == nil,
        "ids only")
end)

t.test("tags, grouped read markers, the follows feed", function()
    local tags = A.tags({ data = {
        { id = "391b0423-d847-456f-aff0-8b0cfc03066b", attributes = { name = { en = "Romance" }, group = "genre" } },
        { id = "423e2eae-a7a2-4a8b-ac03-a8351462d71d", attributes = { name = { en = "Action" }, group = "genre" } },
        { id = "5920b825-4181-4a17-beeb-9918b0ff7a30", attributes = { name = { en = "Gore" }, group = "content" } },
    } })
    -- every group now (the content warnings too), genres first, by name
    assert(#tags == 3 and tags[1].name == "Action" and tags[3].name == "Gore", "all groups, genres first")
    local m1 = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    local c1 = "3c652754-fbf7-4465-be54-f61e50eadc5a"
    local r = A.readGrouped({ result = "ok", data = { [m1] = { c1 } } })
    assert(r[m1][c1])
    assert(A.followsFeedUrl("en", 100):find("order%5BreadableAt%5D=desc", 1, true))
    assert(A.readMarkersBatchUrl({ m1 }):find("grouped=true", 1, true))
end)

t.test("joinTitle and splitTitle are one shape, both ways", function()
    eq(A.joinTitle("Berserk", "Volume 1"), "Berserk, Volume 1")
    eq(A.joinTitle(nil, "Volume 1"), "Volume 1")
    eq(A.joinTitle("", "Volume 1"), "Volume 1")
    eq(A.splitTitle(A.joinTitle("Hello, World", "Chapter 3: Name"), "Hello, World"), "Chapter 3: Name")
    eq(A.splitTitle("Berserk, ", "Berserk"), nil)
    eq(A.splitTitle("Berserk Deluxe, Volume 1", "Berserk"), nil)
    eq(A.splitTitle("Volume 1", nil), nil)
end)

-- ── Sort and filters ─────────────────────────────────────────────────────
local G1, G2 = "391b0423-d847-456f-aff0-8b0cfc03066b", "423e2eae-a7a2-4a8b-ac03-a8351462d71d"

t.test("mangaListUrl: a shelf with no sort or filters asks exactly what it did before", function()
    local cases = {
        { { list = "popular" }, { lang = "en", rating = "safe", no_long_strip = true }, 0, 30 },
        { { list = "latest" }, { lang = "fr", rating = "suggestive" }, 30, 30 },
        { { list = "newest" }, {}, 0, 30 },
        { { list = "rated" }, { rating = "all" }, 0, 30 },
        { { list = "search", query = "frieren" }, {}, 0, 30 },
        { { list = "search" }, {}, 0, 30 },
        { { list = "genre", tags = { G1 }, exclude = { G2 } }, { lang = "en", no_long_strip = true }, 0, 30 },
        { { list = "similar", tags = { G1, G2 }, not_id = G1 }, {}, 0, 30 },
        { { list = "author", author = G1 }, {}, 0, 30 },
        { { list = "popular" }, { ids = { G1, G2 } }, 0, 2 },
    }
    -- Captured from the code before sort and filters existed.
    local want = {
        "https://api.mangadex.org/manga?limit=30&offset=0&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&availableTranslatedLanguage%5B%5D=en&hasAvailableChapters=true&excludedTags%5B%5D=3e2b8dae-350e-4ab8-a8ce-016e844b9f0d&order%5BfollowedCount%5D=desc",
        "https://api.mangadex.org/manga?limit=30&offset=30&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&contentRating%5B%5D=suggestive&availableTranslatedLanguage%5B%5D=fr&hasAvailableChapters=true&order%5BlatestUploadedChapter%5D=desc",
        "https://api.mangadex.org/manga?limit=30&offset=0&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&availableTranslatedLanguage%5B%5D=en&hasAvailableChapters=true&order%5BcreatedAt%5D=desc",
        "https://api.mangadex.org/manga?limit=30&offset=0&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&contentRating%5B%5D=suggestive&contentRating%5B%5D=erotica&contentRating%5B%5D=pornographic&availableTranslatedLanguage%5B%5D=en&hasAvailableChapters=true&order%5Brating%5D=desc",
        "https://api.mangadex.org/manga?limit=30&offset=0&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&availableTranslatedLanguage%5B%5D=en&hasAvailableChapters=true&title=frieren&order%5Brelevance%5D=desc",
        "https://api.mangadex.org/manga?limit=30&offset=0&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&availableTranslatedLanguage%5B%5D=en&hasAvailableChapters=true&order%5BfollowedCount%5D=desc",
        "https://api.mangadex.org/manga?limit=30&offset=0&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&availableTranslatedLanguage%5B%5D=en&hasAvailableChapters=true&excludedTags%5B%5D=3e2b8dae-350e-4ab8-a8ce-016e844b9f0d&excludedTags%5B%5D=423e2eae-a7a2-4a8b-ac03-a8351462d71d&includedTags%5B%5D=391b0423-d847-456f-aff0-8b0cfc03066b&includedTagsMode=AND&order%5BfollowedCount%5D=desc",
        "https://api.mangadex.org/manga?limit=30&offset=0&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&availableTranslatedLanguage%5B%5D=en&hasAvailableChapters=true&includedTags%5B%5D=391b0423-d847-456f-aff0-8b0cfc03066b&includedTags%5B%5D=423e2eae-a7a2-4a8b-ac03-a8351462d71d&includedTagsMode=AND&order%5BfollowedCount%5D=desc",
        "https://api.mangadex.org/manga?limit=30&offset=0&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&availableTranslatedLanguage%5B%5D=en&hasAvailableChapters=true&authorOrArtist=391b0423-d847-456f-aff0-8b0cfc03066b&order%5BfollowedCount%5D=desc",
        "https://api.mangadex.org/manga?limit=2&offset=0&includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist&contentRating%5B%5D=safe&ids%5B%5D=391b0423-d847-456f-aff0-8b0cfc03066b&ids%5B%5D=423e2eae-a7a2-4a8b-ac03-a8351462d71d&order%5BfollowedCount%5D=desc",
    }
    for i, c in ipairs(cases) do
        eq(A.mangaListUrl(c[1], c[2], c[3], c[4]), want[i], "case " .. i)
    end
    eq(A.filterKey({ list = "popular" }), "", "no key of its own")
end)

t.test("mangaListUrl: each sort asks MangaDex's own order, title upward", function()
    local want = {
        followed = "order%5BfollowedCount%5D=desc", rated = "order%5Brating%5D=desc",
        latest = "order%5BlatestUploadedChapter%5D=desc", newest = "order%5BcreatedAt%5D=desc",
        title = "order%5Btitle%5D=asc", year = "order%5Byear%5D=desc",
    }
    for _i, key in ipairs(A.SORT_KEYS) do
        local u = A.mangaListUrl({ list = "popular", sort = key }, {}, 0, 30)
        assert(u:find(want[key], 1, true), key .. ": " .. u)
        local _n, orders = u:gsub("order%%5B", "")
        eq(orders, 1, key .. ": one order")
    end
    -- A search with words keeps relevance unless a sort is picked.
    local s = A.mangaListUrl({ list = "search", query = "x" }, {}, 0, 30)
    assert(s:find("order%5Brelevance%5D=desc", 1, true), s)
    s = A.mangaListUrl({ list = "search", query = "x", sort = "title" }, {}, 0, 30)
    assert(s:find("order%5Btitle%5D=asc", 1, true) and not s:find("relevance", 1, true), s)
    -- More like this and an author's titles keep theirs unless one is picked.
    local m = A.mangaListUrl({ list = "similar", tags = { G1 } }, {}, 0, 30)
    assert(m:find("order%5BfollowedCount%5D=desc", 1, true), m)
    m = A.mangaListUrl({ list = "author", author = G1, sort = "year" }, {}, 0, 30)
    assert(m:find("order%5Byear%5D=desc", 1, true), m)
    -- Anything unknown is the list's own order.
    local b = A.mangaListUrl({ list = "rated", sort = "bogus" }, {}, 0, 30)
    eq(b, A.mangaListUrl({ list = "rated" }, {}, 0, 30), "unknown sort")
end)

t.test("mangaListUrl: filters go to MangaDex as its own parameters", function()
    local u = A.mangaListUrl({ list = "popular", pub_status = { "ongoing", "hiatus", "nope" },
        demographic = { "seinen", "none" }, year = 2019, origin = { "ko", "zh" } }, {}, 0, 30)
    assert(u:find("status%5B%5D=ongoing&status%5B%5D=hiatus", 1, true), u)
    assert(not u:find("nope", 1, true), "known statuses only")
    assert(u:find("publicationDemographic%5B%5D=seinen&publicationDemographic%5B%5D=none", 1, true), u)
    assert(u:find("year=2019", 1, true), u)
    assert(u:find("originalLanguage%5B%5D=ko&originalLanguage%5B%5D=zh&originalLanguage%5B%5D=zh-hk", 1, true), u)
    local y = A.mangaListUrl({ list = "popular", year = "soon" }, {}, 0, 30)
    assert(not y:find("year=", 1, true), "a year is a number")
    -- Left out genres join the long-strip exclusion, as on a genre shelf.
    local e = A.mangaListUrl({ list = "latest", exclude = { G2 } }, { no_long_strip = true }, 0, 30)
    assert(e:find("excludedTags%5B%5D=" .. A.TAG_LONG_STRIP .. "&excludedTags%5B%5D=" .. G2, 1, true), e)
end)

t.test("filterKey: differs with each sort and filter, in any order picked", function()
    local base = { list = "popular" }
    local seen = { [A.filterKey(base)] = true }
    for _i, s in ipairs({
        { sort = "title" }, { sort = "year" }, { pub_status = { "ongoing" } }, { demographic = { "josei" } },
        { year = 2020 }, { origin = { "ja" } },
    }) do
        s.list = "popular"
        local k = A.filterKey(s)
        assert(not seen[k], "distinct: " .. k)
        seen[k] = true
    end
    eq(A.filterKey({ pub_status = { "hiatus", "ongoing" } }), A.filterKey({ pub_status = { "ongoing", "hiatus" } }),
        "order picked does not matter")
end)

t.done()
