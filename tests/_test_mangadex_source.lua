-- Headless tests for the MangaDex shelves (lib/bookshelf_mangadex_source and
-- the store, jobs and workers behind it). The network is stubbed at
-- Net.api / Net.fetchFile with real responses (tests/fixtures/mangadex); jobs
-- run inline, so every result still goes through the serializer the forked
-- child uses.
package.path = "./?.lua;./?/init.lua;" .. package.path

local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq
local A = require("lib/bookshelf_mangadex_api")

-- ── KOReader stand-ins ────────────────────────────────────────────────────
local TMP = os.tmpname()
os.remove(TMP)
os.execute("mkdir -p '" .. TMP .. "'")

package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ffi/util"] = { template = function(s, ...)
    local a = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
end }
local settings = {}
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(k) return settings[k] end,
    save = function(k, v) settings[k] = v end,
    flush = function() end,
    generation = function() return 0 end,
}
package.loaded["lib/bookshelf_paths"] = {
    cacheDir = function() return TMP .. "/cache" end,
    settingsDir = function() return TMP .. "/settings" end,
}
package.loaded["lib/bookshelf_home_dir"] = { get = function() return TMP .. "/home" end }
local notes = {}
-- KOReader's dialogs: the last ButtonDialog shown, its buttons pressed by
-- name; a progress bar that records how far it got.
local last_dialog
package.loaded["ui/widget/buttondialog"] = { new = function(_s, o) last_dialog = o return o end }
local function press(text)
    for _i, row in ipairs(last_dialog and last_dialog.buttons or {}) do
        for _j, b in ipairs(row) do if b.text == text then return b.callback() end end
    end
    error("no button " .. text)
end
local Bar = { new = function(cls, o) o = o or {}; return setmetatable(o, { __index = cls }) end,
              show = function() end, close = function() end, reportProgress = function() end }
Bar.extend = function(cls, o) o = o or {}; return setmetatable(o, { __index = cls }) end
package.loaded["ui/widget/progressbardialog"] = Bar
package.loaded["ui/widget/notification"] = { new = function(_s, o) notes[#notes + 1] = o.text return o end }
package.loaded["ui/uimanager"] = { show = function() end, close = function() end,
    scheduleIn = function() end, unschedule = function() end, nextTick = function(_s, f) f() end }
package.loaded["lib/bookshelf_scan_progress"] = {
    active = function() return false end, begin = function() return {} end,
    update = function() end, finish = function() end, stopped = function() return false end,
    holdAwake = function() end, reading = function() return false end, liveShelf = function() end,
}
package.loaded["lib/bookshelf_book_repository"] = { invalidateWalkCache = function() end }
-- Per-book sidecars, kept by path: what a volume's table of contents and a
-- reader's last page are written to and read from.
local sidecars = {}
-- KOReader's custom metadata, by book path: what writeMetadata leaves for the
-- shelves and KOReader to read, and how many times each was written.
local custom_meta, custom_writes = {}, 0
local function customFile(file)
    local t = {}
    if file then for k, v in pairs(custom_meta[file:gsub("^cm:", "")] or {}) do t[k] = v end end
    return {
        saveSetting = function(_x, k, v) t[k] = v end,
        readSetting = function(_x, k, d) if t[k] == nil then t[k] = d end return t[k] end,
        flushCustomMetadata = function(_x, path) custom_meta[path] = t; custom_writes = custom_writes + 1 end,
    }
end
-- KOReader's custom covers, by book path: the image a book's cover was set to.
local custom_covers = {}
package.loaded["docsettings"] = {
    findCustomCoverFile = function(_s, path) return custom_covers[path] end,
    flushCustomCover = function(_s, path, image) custom_covers[path] = image return true end,
    openSettingsFile = function(file) return customFile(file) end,
    findCustomMetadataFile = function(_s, path) return custom_meta[path] and ("cm:" .. path) or nil end,
    open = function(_s, path)
        sidecars[path] = sidecars[path] or {}
        local t = sidecars[path]
        return { saveSetting = function(_x, k, v) t[k] = v end, readSetting = function(_x, k) return t[k] end,
                 flush = function() end, purge = function() sidecars[path] = nil end }
    end,
}

local NULL = function() end
local function fixture(name)
    return assert(loadfile("tests/fixtures/mangadex/" .. name .. ".lua"))(NULL)
end

local Net = require("lib/bookshelf_mangadex_net")
local Work = require("lib/bookshelf_mangadex_work")
local Jobs = require("lib/bookshelf_mangadex_jobs")
local Store = require("lib/bookshelf_mangadex_store")
local Src = require("lib/bookshelf_mangadex_source")
local Sources = require("lib/bookshelf_sources")
local Boxes = require("lib/bookshelf_series_boxes")
-- sameShelf(a, b) is true when two prepare() results stand the same: the
-- same records in the same places, and boxes of the same books.
local function sameShelf(a, b)
    if #a ~= #b then return false, #a .. " items, then " .. #b end
    for i = 1, #a do
        local x, y = a[i], b[i]
        if Boxes.isBox(x) ~= Boxes.isBox(y) then return false, "item " .. i .. " boxed in one only" end
        local xs, ys = Boxes.isBox(x) and x.books or { x }, Boxes.isBox(y) and y.books or { y }
        if #xs ~= #ys then return false, "item " .. i .. " holds " .. #xs .. ", then " .. #ys end
        for j = 1, #xs do
            if xs[j].filepath ~= ys[j].filepath then return false, "item " .. i .. " differs" end
        end
    end
    return true
end
Jobs._inline = true
Store._write_now = true
-- Without SQLite (this runs under plain Lua) the store keeps its download
-- index in memory only; a table stands in for the database, so an index
-- survives Store._reset() as it would a restart.
Store._persist = {}

-- The fixtures' JSON nulls are a function value; the serializer drops
-- functions, as the real decoders' null sentinels would be dropped.
local calls = {}
local fail_with = nil
Net.api = function(url, _opts)
    calls[#calls + 1] = url
    if fail_with then return nil, fail_with end
    if url:find("/manga%?") then return fixture("manga_list_popular") end
    if url:find("/feed%?") then return fixture("manga_feed") end
    if url:find("/cover%?") then return fixture("cover_list_volumes") end
    if url:find("/at%-home/") then return fixture("at_home_server") end
    return nil, "not_found"
end
local fetched = {}
Net.fetchFile = function(url, path)
    fetched[#fetched + 1] = url
    -- As the real one: the folder must already be there.
    local f = io.open(path, "wb")
    if not f then return false, { err = "no folder", bytes = 0 } end
    f:write("\255\216\255\224fakejpeg")
    f:close()
    return true, { bytes = 12, ms = 1 }
end
local reports = 0
Net.report = function() reports = reports + 1 end
Net._sleep = function() end
local zipped
Work._zip = function(dest, files, info)
    zipped = { dest = dest, files = files, info = info }
    local f = assert(io.open(dest, "wb")); f:write("PK"); f:close()
    return true
end

local REAL_API = Net.api
local function reset()
    Net.api = REAL_API
    settings.mangadex_embed_cover = nil
    calls, fetched, notes, reports, zipped, fail_with = {}, {}, {}, 0, nil, nil
    custom_meta, custom_writes = {}, 0
    for k in pairs(custom_covers) do custom_covers[k] = nil end
    Store._reset(); Src._reset(); Jobs._reset()
    Store._persist = {}
    Jobs._inline = true
    os.execute("rm -rf '" .. TMP .. "/cache' '" .. TMP .. "/settings' '" .. TMP .. "/home'")
    settings = { mangadex_enabled = true }
    Src._setOnline(true)
end

local POPULAR = { kind = "mangadex", list = "popular" }

t.test("registered as a built-in fetch source, off until switched on", function()
    reset()
    assert(Sources.get("mangadex"), "registered")
    assert(Sources.isPaged("mangadex"), "fetch mode")
    assert(Sources.spinesOk("mangadex"), "spines")
    assert(Sources.isRemotePath("mangadex://chapter/x"), "remote prefix")
    settings.mangadex_enabled = nil
    assert(not Sources.isAvailable("mangadex"), "off by default")
    settings.mangadex_enabled = true
    assert(Sources.isAvailable("mangadex"), "on")
end)

t.test("first fetch asks; the answer is a shelf of series folders with covers", function()
    reset()
    local recs, total = Src.fetch(POPULAR, nil, 0, 12)
    -- Nothing held yet: stand-ins keep the shelf's shape while it loads.
    assert(#recs == 12 and recs[1].skeleton and total == 12, "skeletons while loading")
    assert(#calls >= 1 and calls[1]:find("followedCount"), "asked for popular")
    assert(#fetched == 3, "three covers fetched, got " .. #fetched)
    recs, total = Src.fetch(POPULAR, nil, 0, 12)
    assert(#recs == 3, "three titles")
    assert(total > 1000, "server total for paging")
    local r = recs[1]
    assert(r.is_folder and r.series == true, "a series folder")
    assert(r.title == "Solo Leveling", r.title)
    assert(r.cover_image_path and r.has_cover, "cover on the device")
    assert(r.drill and r.drill.manga == "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0", "drill entry")
end)

-- The covers worker samples each cover it downloads (in the forked child)
-- and the shelf keeps the sample, so a rebuild need not decode the cover
-- only to colour its spine.
t.test("a downloaded cover's spine colour is sampled by the worker", function()
    local was = package.loaded["lib/bookshelf_spine_shelf"]
    local sampled, noted = {}, {}
    package.loaded["lib/bookshelf_spine_shelf"] = {
        sampleCoverFile = function(path)
            sampled[#sampled + 1] = path
            return 10.4, 20.6, 30, 1.42189
        end,
        noteCoverLook = function(path, r, g, b, a)
            noted[path] = { r, g, b, a }
        end,
    }
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local recs = Src.fetch(POPULAR, nil, 0, 12)
    package.loaded["lib/bookshelf_spine_shelf"] = was
    eq(#sampled, 3, "every new cover sampled")
    local n = noted[recs[1].cover_image_path]
    assert(n, "the shelf was not given the sample")
    eq(n[1], 10); eq(n[2], 21); eq(n[3], 30); eq(n[4], 1.4219)
end)

t.test("a cover the worker can't sample still arrives", function()
    local was = package.loaded["lib/bookshelf_spine_shelf"]
    package.loaded["lib/bookshelf_spine_shelf"] = {
        sampleCoverFile = function() error("no decoder") end,
        noteCoverLook = function() error("should not be called") end,
    }
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local recs = Src.fetch(POPULAR, nil, 0, 12)
    package.loaded["lib/bookshelf_spine_shelf"] = was
    assert(recs[1].cover_image_path and recs[1].has_cover, "cover not on the device")
end)

t.test("Sources.fetch stamps the folder as a series that boxes", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local recs = Sources.fetch("mangadex", POPULAR, nil, 0, 12)
    assert(recs[1].source_series and recs[1].series_name == recs[1].title, "series stamp")
    assert(recs[1].kind == "opds_nav" and recs[1].source_nav, "still a navigation folder")
end)

t.test("a title opens into volumes (box-set folders) and loose chapters", function()
    reset()
    settings.mangadex_volumes = false   -- volumes as folders of chapters
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    local recs = Src.fetch(POPULAR, { manga = id }, 0, 50)
    assert(#recs == 12 and recs[1].skeleton, "chapters not held yet: stand-ins")
    recs = Src.fetch(POPULAR, { manga = id }, 0, 50)
    assert(#recs > 0, "level")
    local saw_folder, saw_book = false, false
    for _i, r in ipairs(recs) do
        if r.is_folder then
            saw_folder = true
            assert(r.series and r.books and #r.books > 0, "volume box with members")
            assert(r.drill.volume, "drills into the volume")
            for _j, b in ipairs(r.books) do
                assert(b.filepath:find("^mangadex://chapter/"), "remote member")
                assert(b.status == "unread", "remote members say their status")
            end
        else
            saw_book = true
        end
    end
    assert(saw_folder or saw_book, "something to show")
end)

t.test("chapter records read as books: series, number, pages, CBZ", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local c = Store.chaptersOf(id)
    assert(c and #c.chapters > 0, "chapters stored")
    local ch = c.chapters[1]
    local rec = Src.chapterRecord(ch, Store.manga[id], nil, nil)
    assert(rec.series_name == "Solo Leveling")
    assert(rec.format == "CBZ")
    assert(rec.title:find("^Solo Leveling, Chapter "), rec.title)
    assert(rec.md_chapter == ch.id and rec.md_manga == id)
end)

t.test("Spines: the whole level probes each title's first chapters, then titles box", function()
    reset()
    -- Chapters as books: the fixture's chapters are all in one volume, and a
    -- box of one volume stands as a title (volumes: below).
    settings.mangadex_volumes = false
    local function probes()
        local n = 0
        for _i, u in ipairs(calls) do if u:find("/feed%?") and u:find("limit=100", 1, true) then n = n + 1 end end
        return n
    end
    Src.fetch(POPULAR, nil, 0, 100000)
    assert(probes() == 0, "no titles held on the first pass")
    Src.fetch(POPULAR, nil, 0, 100000)
    assert(probes() == 3, "one probe per title, got " .. probes())
    for _i, u in ipairs(calls) do
        if u:find("/feed%?") then
            assert(u:find("includeExternalUrl=0", 1, true), "publisher links left out")
            assert(not u:find("includes", 1, true), "a bare probe")
        end
    end
    local recs, total = Src.fetch(POPULAR, nil, 0, 100000)
    assert(probes() == 3, "not asked again")
    assert(total == #recs, "a spine level is told the held count, so it boxes")
    assert(recs[1].books and #recs[1].books > 0, "members from the probe")
    assert(recs[1].books[1].page_count, "real chapters: pages for the spine's width")
    local stamped = Sources.fetch("mangadex", POPULAR, nil, 0, 100000)
    local out = Boxes.prepare(stamped)
    assert(Boxes.isBox(out[1]), "the title stands as a box set")
    assert(out[1].source_nav, "the box keeps its way back to the source")
    -- On the shelf itself a paged source's books are boxed (box_paged, issue
    -- 640): a list of titles stands the same, each title its own box.
    local same, why = sameShelf(Boxes.prepare(stamped, nil, { box_paged = true }), out)
    assert(same, "box_paged changed the shelf: " .. tostring(why))
end)

t.test("a title with nothing to read leaves the shelf (and says so when opened)", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    local real = Net.api
    Net.api = function(url, o)
        if url:find("/feed%?") and url:find(id, 1, true) then
            calls[#calls + 1] = url
            return { result = "ok", data = {}, total = 0 }
        end
        return real(url, o)
    end
    Src.fetch(POPULAR, nil, 0, 12)      -- probes
    local recs, total = Src.fetch(POPULAR, nil, 0, 12)
    for _i, r in ipairs(recs) do assert(r.md_manga ~= id, "empty title hidden") end
    assert(#recs == 2, "two left")
    assert(total >= 2, "total")
    settings.mangadex_hide_empty = false
    recs = Src.fetch(POPULAR, nil, 0, 12)
    assert(#recs == 3, "shown when the reader wants them")
    Src.fetch(POPULAR, { manga = id }, 0, 20)
    local said = false
    for _i, n in ipairs(notes) do if n:find("Nothing to read", 1, true) then said = true end end
    assert(said, "opening it explains")
    Net.api = real
end)

t.test("open: a remote chapter downloads, then opens", function()
    reset()
    settings.mangadex_volumes = false   -- chapters as books (volumes: below)
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local recs = Src.fetch(POPULAR, { manga = id }, 0, 500)
    local book
    for _i, r in ipairs(recs) do
        if not r.is_folder then book = r break end
        if r.books then book = r.books[1] break end
    end
    assert(book, "a chapter")
    local opened
    fetched = {}
    local handled = Src.open(book, { open = function(p) opened = p end })
    assert(handled == true, "the source handles it")
    assert(not opened and #fetched == 0, "a tap alone downloads nothing: the reader is asked")
    press("Download and open")
    assert(opened and opened:find("%.cbz$"), "opened the CBZ: " .. tostring(opened) .. " notes: " .. table.concat(notes, " | "))
    assert(opened:find(TMP .. "/home/MangaDex/Solo Leveling/", 1, true), opened)
    assert(zipped and #zipped.files > 3, "pages zipped")
    assert(zipped.info:find("<Series>Solo Leveling</Series>", 1, true), "ComicInfo")
    assert(reports == #zipped.files, "every @Home image reported")
    local saver = 0
    for _i, u in ipairs(fetched) do if u:find("/data-saver/", 1, true) then saver = saver + 1 end end
    assert(saver == #zipped.files, "data saver pages by default")
    -- Now a book on the device.
    local again = Src.chapterRecord(Src.findChapter(id, book.md_chapter), Store.manga[id], nil, nil)
    assert(again.filepath == opened and again.downloaded, "record points at the file")
    assert(again.status == nil, "KOReader's own progress, not ours")
    -- Opening again is immediate.
    assert(Src.open(book, {}) == opened, "path returned")
end)

t.test("the Downloaded shelf lists what is on the device, offline", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local ch = Store.chaptersOf(id).chapters[1]
    assert(Src.download(ch.id, id, {}))
    Src._setOnline(false)
    calls = {}
    local recs, total = Src.fetch({ kind = "mangadex", list = "downloaded" }, nil, 0, 20)
    assert(#calls == 0, "no network")
    assert(total == 1 and recs[1].title == "Solo Leveling", "one title")
    assert(#recs[1].books == 1 and recs[1].books[1].downloaded, "its chapter")
    local inner = Src.fetch({ kind = "mangadex", list = "downloaded" }, recs[1].drill, 0, 20)
    assert(#inner == 1, "drill shows the downloaded chapter")
end)

t.test("download index survives a restart, and forgets deleted files", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local chs = Store.chaptersOf(id).chapters
    Src.download(chs[1].id, id, {})
    Src.download(chs[2].id, id, {})
    local p2 = Store.download(chs[2].id).path
    os.remove(p2)
    Store._reset()
    assert(Store.download(chs[1].id), "kept")
    assert(not Store.download(chs[2].id), "deleted file forgotten")
end)

t.test("offline: nothing is asked; the disk cache still shows", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)          -- fetched and written
    Store._reset()
    Src._setOnline(false)
    calls = {}
    local recs = Src.fetch(POPULAR, nil, 0, 12)
    assert(#calls == 0, "no requests offline")
    assert(#recs == 3, "titles from the disk cache")
end)

t.test("a failed request is not retried on every render", function()
    reset()
    fail_with = "offline"
    Src.fetch(POPULAR, nil, 0, 12)
    local n = #calls
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, nil, 0, 12)
    assert(#calls == n, "backed off: " .. n .. " then " .. #calls)
end)

t.test("own lists need a sign-in and say so without asking", function()
    reset()
    local recs = Src.fetch({ kind = "mangadex", list = "follows" }, nil, 0, 12)
    assert(#recs == 0 and #calls == 0, "no request without a sign-in")
end)

t.test("level key changes with language and content setting", function()
    reset()
    local a = Src.levelKey(POPULAR)
    settings.mangadex_lang = "fr"
    local b = Src.levelKey(POPULAR)
    settings.mangadex_rating = "suggestive"
    local c = Src.levelKey(POPULAR)
    assert(a ~= b and b ~= c, "distinct caches")
end)

t.test("level key and request carry the shelf's sort and filters", function()
    reset()
    local plainKey = Src.levelKey(POPULAR)
    -- No sort or filters: the key a shelf had before they existed.
    assert(not plainKey:find("s=", 1, true) and select(2, plainKey:gsub("|", "")) == 8, plainKey)
    local seen = { [plainKey] = true }
    for _i, extra in ipairs({ { sort = "title" }, { pub_status = { "completed" } }, { demographic = { "shoujo" } },
                              { year = 2001 }, { origin = { "ko" } } }) do
        local s = { kind = "mangadex", list = "popular" }
        for k, v in pairs(extra) do s[k] = v end
        local k = Src.levelKey(s)
        assert(not seen[k], "distinct cache: " .. k)
        seen[k] = true
    end
    calls = {}
    Src.fetch({ kind = "mangadex", list = "popular", sort = "year", year = 2001, origin = { "ja" } }, nil, 0, 12)
    local url
    for _i, u in ipairs(calls) do if u:find("/manga%?") then url = u break end end
    assert(url and url:find("order%5Byear%5D=desc", 1, true) and url:find("year=2001", 1, true)
        and url:find("originalLanguage%5B%5D=ja", 1, true), tostring(url))
end)

t.test("nextChapters: in reading order, after the one given", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local chs = Store.chaptersOf(id).chapters
    local nx = Src.nextChapters(id, chs[1].id, 2)
    assert(#nx == math.min(2, #chs - 1) and nx[1].id == chs[2].id, "next two")
end)

local MANGA = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
local function loaded()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    return Store.chaptersOf(MANGA).chapters
end

t.test("built records are kept until the data moves", function()
    loaded()
    Src.fetch(POPULAR, nil, 0, 12)          -- the probes it asks for land
    Src.fetch(POPULAR, nil, 0, 12)
    local a = Src.fetch(POPULAR, nil, 0, 12)
    local b = Src.fetch(POPULAR, nil, 0, 12)
    assert(a[1] == b[1], "same record objects between redraws")
    Store.bump()
    local c = Src.fetch(POPULAR, nil, 0, 12)
    assert(c[1] ~= a[1], "rebuilt after a change")
end)

t.test("a paged shelf builds no box-set members; a whole level does", function()
    loaded()
    settings.mangadex_volumes = false   -- the fixture is one volume (see above)
    local paged = Src.fetch(POPULAR, nil, 0, 12)
    for _i, r in ipairs(paged) do assert(r.books == nil, "no members on a paged level") end
    Src.fetch(POPULAR, nil, 0, 100000)
    local whole = Src.fetch(POPULAR, nil, 0, 100000)
    local with = 0
    for _i, r in ipairs(whole) do if r.books then with = with + 1 end end
    assert(with > 0, "members on a whole level")
    for _i, r in ipairs(whole) do
        if r.books then assert(#r.books <= Src.MEMBERS_CAP, "capped") end
    end
end)

t.test("a request never asks for more than 100 titles", function()
    reset()
    Src.requestList(POPULAR, 150, 400)
    local url
    for _i, u in ipairs(calls) do if u:find("%.org/manga%?") then url = u end end
    assert(url and url:find("limit=100&", 1, true), tostring(url))
end)

t.test("empty levels say why", function()
    reset()
    Src._setOnline(false)
    local title, hint = Src.empty(POPULAR, nil)
    assert(title:find("Wi%-Fi") and hint, title)
    title = Src.empty({ kind = "mangadex", list = "follows" }, nil)
    assert(title:find("signed in"), title)
    title = Src.empty({ kind = "mangadex", list = "downloaded" }, nil)
    assert(title:find("downloaded"), title)
    local Sources = require("lib/bookshelf_sources")
    local t2 = Sources.emptyText("mangadex", { kind = "mangadex", list = "downloaded" })
    assert(t2 == title, "through the registry")
end)

t.test("a chapter deleted elsewhere leaves the index when Bookshelf says so", function()
    local chs = loaded()
    Src.download(chs[1].id, MANGA, {})
    local path = Store.download(chs[1].id).path
    os.remove(path)
    Src.invalidate(path)
    assert(not Store.download(chs[1].id), "forgotten")
    Src.invalidate("/somewhere/else.epub")   -- not ours: nothing happens
end)

t.test("a chapter finished here stays read after its download is deleted", function()
    local chs = loaded()
    Src.download(chs[1].id, MANGA, {})
    local path = Store.download(chs[1].id).path
    Src.bookClosed(path, true)
    Src.deleteDownload(chs[1].id)
    local rec = Src.chapterRecord(chs[1], Store.manga[MANGA], nil, nil)
    assert(rec.status == "finished", "read without a sign-in: " .. tostring(rec.status))
    local rec2 = Src.chapterRecord(chs[2], Store.manga[MANGA], nil, nil)
    assert(rec2.status == "unread")
end)

t.test("the Downloaded shelf follows the content setting", function()
    local chs = loaded()
    Src.download(chs[1].id, MANGA, {})
    Store.dl_manga[MANGA].rating = "erotica"
    Store.bump()
    local recs = Src.fetch({ kind = "mangadex", list = "downloaded" }, nil, 0, 20)
    assert(#recs == 0, "hidden at Safe")
    settings.mangadex_rating = "all"
    Store.bump()
    recs = Src.fetch({ kind = "mangadex", list = "downloaded" }, nil, 0, 20)
    assert(#recs == 1, "shown when the reader allows it")
end)

t.test("a probe that fails is not asked again on every redraw", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local real = Net.api
    Net.api = function(url, o)
        if url:find("/feed%?") then calls[#calls + 1] = url return nil, "not_found" end
        return real(url, o)
    end
    Src.fetch(POPULAR, nil, 0, 12)
    local n = #calls
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, nil, 0, 12)
    assert(#calls == n, "backed off")
    Net.api = real
end)

t.test("two titles of the same name never overwrite each other's chapters", function()
    local chs = loaded()
    local m = Store.manga[MANGA]
    -- A twin: same title, different id, a chapter of the same number.
    local twin_id = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    Store.manga[twin_id] = { id = twin_id, title = m.title, authors = {} }
    Store.putChapters(twin_id, { chapters = { { id = "abababab-0000-0000-0000-000000000001",
        chapter = chs[1].chapter, volume = chs[1].volume, pages = 3 } } })
    Src.download(chs[1].id, MANGA, {})
    Src.download("abababab-0000-0000-0000-000000000001", twin_id, {})
    local p1 = Store.download(chs[1].id).path
    local p2 = Store.download("abababab-0000-0000-0000-000000000001").path
    assert(p1 ~= p2, "different files: " .. p1)
end)

t.test("two titles of one book with the same name stay apart on the shelf (issue 640)", function()
    -- As titleOrOnlyBook stands them: each its own title's one book, both
    -- named "Love Letter". box_paged boxes a paged source's books on the
    -- shelf, but MangaDex's are its own series already (own_series).
    local function one(id, m)
        return { filepath = "mangadex://chapter/" .. id, title = "Love Letter Ch. 1",
                 series_name = "Love Letter", series = "Love Letter", md_manga = m,
                 md_chapter = id, source_kind = "mangadex" }
    end
    local out = Boxes.prepare({ one("aaa", "A"), one("bbb", "B") }, nil, { box_paged = true })
    eq(#out, 2, "two different titles boxed together by name")
    assert(not Boxes.isBox(out[1]) and not Boxes.isBox(out[2]))
end)

t.test("a title with one chapter stays a title, not a lone chapter", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local real = Net.api
    Net.api = function(url, o)
        if url:find("/feed%?") then
            calls[#calls + 1] = url
            local f = fixture("manga_feed")
            local keep
            for _i, c in ipairs(f.data) do
                if c.attributes.pages and c.attributes.pages > 0 then keep = c break end
            end
            return { result = "ok", data = { keep }, total = 1 }
        end
        return real(url, o)
    end
    Src.fetch(POPULAR, nil, 0, 100000)
    local recs = Src.fetch(POPULAR, nil, 0, 100000)
    local stamped = Sources.fetch("mangadex", POPULAR, nil, 0, 100000)
    local out = Boxes.prepare(stamped)
    -- The same with box_paged (the shelf's top level, issue 640): the
    -- titles' one books have different names, so none are boxed together.
    local same, why = sameShelf(Boxes.prepare(stamped, nil, { box_paged = true }), out)
    assert(same, "box_paged changed the shelf: " .. tostring(why))
    -- A title of one book now stands as that book (maintainer, PW5), and it
    -- carries the title's name: never a bare "Extra" or "Chapter 5".
    for _i, it in ipairs(out) do
        if not (it.is_folder or it.source_nav) then
            assert(it.md_chapter or it.md_volume_book, "a title or its one book: " .. tostring(it.title))
            local name = it.series_name or it.series
            assert(name and tostring(it.title):find(name, 1, true), "the book carries the title's name: " .. tostring(it.title))
        end
    end
    assert(#recs == 3)
end)

-- A title of one book known from the shelf's probe alone stands in the
-- title's own cover, often a later volume's (PW5: the cover changed when it
-- downloaded): the shelf loads such a title, volume covers and all.
t.test("a one-book title from a probe is loaded for its volume cover", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local real = Net.api
    Net.api = function(url, o)
        if url:find("/feed%?") then
            local f = fixture("manga_feed")
            local keep
            for _i, c in ipairs(f.data) do
                if c.attributes.pages and c.attributes.pages > 0 then keep = c break end
            end
            return { result = "ok", data = { keep }, total = 1 }
        end
        return real(url, o)
    end
    local ok, err = pcall(function()
        Src.fetch(POPULAR, nil, 0, 100000)
        local recs = Src.fetch(POPULAR, nil, 0, 100000)
        local n = 0
        for _i, r in ipairs(recs) do
            if r.md_manga and not r.is_folder then
                n = n + 1
                assert(Store.chaptersOf(r.md_manga), "not loaded: " .. tostring(r.title))
            end
        end
        assert(n > 0, "no one-book titles on the shelf")
        -- Held now: the next view asks for nothing more.
        local before = #calls
        Src.fetch(POPULAR, nil, 0, 100000)
        eq(#calls, before)
    end)
    Net.api = real
    assert(ok, err)
end)

t.test("the shared request budget is switched on before the first task", function()
    reset()
    Jobs.pace_file = nil
    Src.fetch(POPULAR, nil, 0, 12)
    assert(Jobs.pace_file and Jobs.pace_file:find("/cache/mangadex/pace%.lock$"), tostring(Jobs.pace_file))
    assert(Net.pace_file == Jobs.pace_file, "the child (here: inline) reads it")
end)

t.test("a probe stopped by a dead connection is not asked again at once", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local real = Net.api
    Net.api = function(url, o)
        if url:find("/feed%?") then calls[#calls + 1] = url return nil, "offline" end
        return real(url, o)
    end
    Src.fetch(POPULAR, nil, 0, 12)
    local n = #calls
    for _i = 1, 3 do Src.fetch(POPULAR, nil, 0, 12) end
    assert(#calls == n, "no loop: " .. n .. " then " .. #calls)
end)

t.test("an empty level that has loaded says so, not Loading", function()
    reset()
    local real = Net.api
    Net.api = function(url, o)
        calls[#calls + 1] = url
        if url:find("/manga%?") then return { result = "ok", data = {}, total = 0 } end
        return real(url, o)
    end
    Src.fetch(POPULAR, nil, 0, 12)
    local title = Src.empty(POPULAR, nil)
    assert(title == "Nothing here yet", title)
end)

os.execute("rm -rf '" .. TMP .. "'")
-- A parent's lock, a line in mangadex.txt: it beats the Content setting, a
-- typo locks to safe, the menu loses the Content row, and a change shows
-- without a restart.
t.test("content lock: beats the setting, fails closed, hides the menu row", function()
    reset()
    local Txt = require("lib/bookshelf_mangadex_txt")
    local UI = require("lib/bookshelf_mangadex_ui")
    os.execute("mkdir -p '" .. TMP .. "/settings'")
    local function lock(v)
        if v then
            local f = assert(io.open(Txt.path(), "wb")); f:write("content = " .. v .. "\n"); f:close()
        else
            os.remove(Txt.path())
        end
        Txt._reset()
    end
    local function contentRow()
        for _i, it in ipairs(UI.menuItems()) do if it._rating_row then return true end end
        return false
    end
    local function asked()
        calls = {}
        Src.fetch(POPULAR, nil, 0, 12)
        for _i, u in ipairs(calls) do if u:find("/manga%?") then return u end end
    end
    settings.mangadex_rating = "all"
    assert(contentRow(), "no lock: the row is there")
    assert(asked():find("pornographic", 1, true), "no lock: the reader's choice")
    lock("safe")
    assert(Src.opts().rating == "safe")
    local u = asked()
    assert(u, "a new request: the shelf was rebuilt for the lock")
    assert(u:find("contentRating%5B%5D=safe", 1, true) and not u:find("suggestive", 1, true), u)
    assert(not contentRow(), "locked: no Content row")
    lock("Mature")
    assert(Src.ratingLock() == "all")
    lock("sfae")
    assert(Src.ratingLock() == "safe", "a typo locks to safe")
    lock("suggestive")
    settings.mangadex_rating = "safe"
    assert(Src.opts().rating == "suggestive", "the lock decides")
    lock(nil)
    assert(Src.ratingLock() == nil and contentRow(), "lock gone: the row is back")
end)

-- What the reader does in Bookshelf goes up to their MangaDex account: queued
-- while signed out or offline, sent once signed in, never lowering a status
-- they set on MangaDex.
t.test("sync: queued signed out, sent on sign-in, kept offline, never lowers", function()
    reset()
    local Account = require("lib/bookshelf_mangadex_account")
    local real_status = Src._statusOf
    Account.signOut(); Account._reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local chs = Store.chaptersOf(id).chapters
    assert(Src.download(chs[1].id, id, {}))
    local reads, starts = Store.pendingSync()
    assert(starts[id] == "plan_to_read", "a download: plan to read")
    local path = Store.download(chs[1].id).path
    Src.bookClosed(path, true)
    reads, starts = Store.pendingSync()
    assert(reads[chs[1].id] and reads[chs[1].id].r == true, "finished: read, queued")
    assert(starts[id] == "reading", "read: reading beats plan to read")

    -- MangaDex, as the account sees it.
    local acct = { status = nil, following = false }
    local sent = {}
    local real = Net.api
    Net.api = function(url, o)
        o = o or {}
        local m = o.method or "GET"
        if url:find("/manga/" .. id .. "/read", 1, true) and m == "POST" then
            -- As MangaDex now: asking for reading history is a 400, and so
            -- is an empty list sent as an object.
            if url:find("updateHistory", 1, true) then return nil, "http 400" end
            for _k, l in pairs(o.json) do assert(#l > 0, "no empty lists sent") end
            sent[#sent + 1] = "read:" .. table.concat(o.json.chapterIdsRead or {}, ",") .. "|"
                .. table.concat(o.json.chapterIdsUnread or {}, ",")
            return { result = "ok" }
        end
        if url:find("/manga/" .. id .. "/status", 1, true) then
            if m == "POST" then sent[#sent + 1] = "status:" .. tostring(o.json.status); acct.status = o.json.status; return { result = "ok" } end
            return { result = "ok", status = acct.status }
        end
        if url:find("/user/follows/manga/" .. id, 1, true) then
            if acct.following then return { result = "ok" } end
            return nil, "not_found"
        end
        if url:find("/manga/" .. id .. "/follow", 1, true) then
            sent[#sent + 1] = "follow"; acct.following = true; return { result = "ok" }
        end
        return real(url, o)
    end
    Src.syncNow(true)
    assert(#sent == 0, "signed out: nothing sent")

    Account.save({ auth = { client_id = "c", client_secret = "s", refresh = "R", access = "A",
                            access_exp = os.time() + 600 }, username = "u" })
    Src._setOnline(false)
    Src.syncNow(true)
    assert(#sent == 0, "offline: nothing sent")
    reads, starts = Store.pendingSync()
    assert(next(reads) and next(starts), "and still queued")

    Src._setOnline(true)
    Src.syncNow(true)
    assert(sent[1] == "read:" .. chs[1].id .. "|", table.concat(sent, " "))
    assert(sent[2] == "status:reading" and sent[3] == "follow", table.concat(sent, " "))
    reads, starts = Store.pendingSync()
    assert(next(reads) == nil and next(starts) == nil, "queue empty")
    assert(Store.chaptersOf(id).read[chs[1].id], "shown read")

    -- Sent once: opening again asks nothing more.
    sent = {}
    Src.bookClosed(path, false)
    assert(#sent == 0, "reading already sent")

    -- Set back to unread from the book's menu.
    Src._statusOf = function() return "new" end
    Src.invalidate(path)
    assert(sent[1] == "read:|" .. chs[1].id, table.concat(sent, " "))
    assert(not Store.finishedHere(chs[1].id))

    -- A status the reader chose on MangaDex stays.
    sent = {}
    acct.status = "completed"
    Store.sync.started[id] = nil
    Src._statusOf = function() return "reading" end
    Src.invalidate(path)
    assert(#sent == 0, "completed is not replaced: " .. table.concat(sent, " "))
    assert(next(select(2, Store.pendingSync())) == nil, "but it counts as sent")

    -- Switched off: nothing is queued.
    settings.mangadex_sync_read = false
    Src.download(chs[2].id, id, {})
    Src.bookClosed(Store.download(chs[2].id).path, true)
    reads = Store.pendingSync()
    assert(reads[chs[2].id] == nil, "off: nothing queued")
    Src._statusOf = real_status
    Net.api = real
    Account.signOut()
end)

-- A licensed series' early chapters are often gone from MangaDex; the title's
-- details say where what is left starts.
t.test("first chapter: the lowest number, written as MangaDex does", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    assert(UI.firstChapter({ { chapter = "80" }, { chapter = "74.1" }, { chapter = nil } }) == 74.1)
    assert(UI.firstChapter({ { chapter = nil } }) == nil, "oneshots only: no number")
    assert(UI.chapterNumber(74.1) == "74.1" and UI.chapterNumber(288) == "288" and UI.chapterNumber(1.25) == "1.25")
end)

-- A whole volume as one book: shown as a book in its title, downloaded as
-- one CBZ of its chapters in order, with a table of contents, its chapters
-- read on MangaDex as the reader gets past them.
t.test("volumes: one book, one CBZ, a table of contents, chapters read by page", function()
    reset()
    -- Pages counted from 1: the cover page put first is tested on its own.
    settings.mangadex_embed_cover = false
    local Account = require("lib/bookshelf_mangadex_account")
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local recs = Src.fetch(POPULAR, { manga = id }, 0, 500)
    local vol
    for _i, r in ipairs(recs) do if r.md_volume_book then vol = r break end end
    assert(vol, "a volume book in the title")
    assert(not vol.is_folder and not vol.md_chapter and vol.title == "Solo Leveling, Volume 1" and vol.series_num == "1")
    local v = Src.volumeOf(id, "1")
    local pages = 0
    for _i, ch in ipairs(v.chapters) do pages = pages + (ch.pages or 0) end
    assert(vol.page_count == pages, "pages: the chapters' together")
    -- Tapped: asked, then downloaded whole and opened.
    local opened
    fetched = {}
    assert(Src.open(vol, { open = function(p) opened = p end }) == true)
    assert(not opened and #fetched == 0, "asked first")
    press("Download and open")
    assert(opened and opened:find("Solo Leveling Vol%.01%.cbz$"), tostring(opened) .. " " .. table.concat(notes, " | "))
    assert(zipped.info:find("<Volume>1</Volume>", 1, true) and zipped.info:find("/title/" .. id, 1, true), zipped.info)
    local e = Store.volumeDownload(id, "1")
    assert(e and #e.chapters == #v.chapters, "every chapter in it")
    local expect = 1
    for k, r in ipairs(e.chapters) do
        assert(r.start == expect and r.last >= r.start, "chapter " .. k .. " pages run on")
        expect = r.last + 1
        assert(zipped.files[r.start].name:find(string.format("^c%03d_", k)), "files in chapter order")
    end
    assert(expect - 1 == #zipped.files, "no page lost")
    local toc = sidecars[opened].handmade_toc
    assert(toc and #toc == #v.chapters and toc[2].page == e.chapters[2].start and sidecars[opened].handmade_toc_enabled,
        "KOReader's table of contents, one entry a chapter")
    -- Now on the device: the title shows it so, a chapter in it opens there.
    local again
    for _i, r in ipairs(Src.fetch(POPULAR, { manga = id }, 0, 500)) do if r.md_volume_book then again = r break end end
    assert(again.downloaded and again.filepath == opened)
    local d = Store.download(v.chapters[2].id)
    assert(d and d.in_volume and d.start == e.chapters[2].start, "a chapter knows its volume and page")
    assert(Src.open(again, {}) == opened, "a downloaded volume opens at once")
    -- Read to the end of chapter 2 and closed: chapters 1 and 2 go up as read.
    Account.save({ auth = { client_id = "c", client_secret = "s", refresh = "R", access = "A",
                            access_exp = os.time() + 600 }, username = "u" })
    Src._setOnline(false)
    sidecars[opened].last_page = e.chapters[2].last
    Src.bookClosed(opened, false)
    local reads = Store.pendingSync()
    assert(reads[v.chapters[1].id] and reads[v.chapters[2].id] and not reads[v.chapters[3].id], "read up to where it got")
    Src.bookClosed(opened, true)
    reads = Store.pendingSync()
    assert(reads[v.chapters[#v.chapters].id], "finished: every chapter")
    -- On the Downloaded shelf, as a book.
    local dl = Src.fetch({ kind = "mangadex", list = "downloaded" }, { manga = id, downloaded = true }, 0, 20)
    assert(dl[1] and dl[1].md_volume_book and dl[1].filepath == opened)
    -- Deleted: gone, its chapters stay read here.
    sidecars[opened].summary = { status = "complete" }
    assert(Src.deleteVolume(id, "1"))
    assert(not Store.volumeDownload(id, "1") and Store.finishedHere(v.chapters[1].id))
    Account.signOut()
end)

-- A licensed series whose early chapters were taken down starts part-way:
-- off the shelf by default, back when the reader asks.
t.test("a title that starts part-way leaves the shelf, unless asked for", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    local real = Net.api
    Net.api = function(url, o)
        if url:find("/feed%?") and url:find(id, 1, true) then
            local f = fixture("manga_feed")
            for i, c in ipairs(f.data) do c.attributes.chapter = tostring(73 + i) .. ".1" end
            return f
        end
        return real(url, o)
    end
    Src.fetch(POPULAR, nil, 0, 12)      -- probes
    local recs = Src.fetch(POPULAR, nil, 0, 12)
    for _i, r in ipairs(recs) do assert(r.md_manga ~= id, "part-way title hidden") end
    assert(Store.probeOf(id).first == 74.1, "where it starts, from the probe")
    settings.mangadex_hide_partway = false
    recs = Src.fetch(POPULAR, nil, 0, 12)
    local back = false
    for _i, r in ipairs(recs) do if r.md_manga == id then back = true end end
    assert(back, "shown when the reader wants it")
    Net.api = real
end)

-- Which way a title reads, said on every record MangaDex builds (the shelf
-- asks Manga.rtl, which honours reads_rtl before any file).
t.test("records carry reads_rtl from the title's original language", function()
    reset()
    local ja = { id = "j1", title = "J", original_language = "ja", authors = {}, tags = {} }
    local ko = { id = "k1", title = "K", original_language = "ko", authors = {}, tags = {} }
    assert(A.readsRtl(ja) and not A.readsRtl(ko) and not A.readsRtl(nil))
    eq(Src.mangaRecord(ja).reads_rtl, true, "title folder")
    eq(Src.mangaRecord(ko).reads_rtl, false, "manhwa reads left to right")
    local ch = { id = "c1", chapter = "1", volume = "1", pages = 10 }
    eq(Src.chapterRecord(ch, ja, nil, nil).reads_rtl, true, "chapter")
    eq(Src.chapterRecord(ch, ko, nil, nil).reads_rtl, false)
    eq(Src.volumeRecord(ja, { volume = "1", chapters = { ch } }, nil, nil).reads_rtl, true, "volume")
    eq(Src.volumeRecord(ko, { volume = "1", chapters = { ch } }, nil, nil).reads_rtl, false)
    eq(Src._dress({}, ja).reads_rtl, true)
    assert(A.comicInfo(ja, ch):find("YesAndRightToLeft", 1, true), "ComicInfo follows the same rule")
end)

-- Manga volumes are paperbacks: every record says so, whatever way it reads
-- (BookBinding.resolve honours binding_hint after a series' own choice).
t.test("records say they are paperbacks", function()
    reset()
    local ko = { id = "k2", title = "K", original_language = "ko", authors = {}, tags = {} }
    local ch = { id = "c2", chapter = "1", volume = "1", pages = 10 }
    eq(Src.mangaRecord(ko).binding_hint, "paperback", "title folder")
    eq(Src.chapterRecord(ch, ko, nil, nil).binding_hint, "paperback", "chapter")
    eq(Src.volumeRecord(ko, { volume = "1", chapters = { ch } }, nil, nil).binding_hint, "paperback", "volume")
end)

-- What a title says about its books: tags as genres, MangaDex's rating as
-- stars out of five; and a level still loading says so, quietly.
t.test("records carry genres and community stars; loading is quiet", function()
    reset()
    local rec = Src._dress({}, { tags = { "Action", "Comedy" }, score = 9.18 })
    assert(rec.genres[2] == "Comedy" and rec.community_rating == 4.6, tostring(rec.community_rating))
    assert(Src._dress({}, { tags = {} }).community_rating == nil, "no score, no stars")
    Src._setOnline(true)
    local title, hint, extra = Src.empty({ kind = "mangadex", list = "popular" }, nil)
    assert(title and extra and extra.loading, "loading, flagged")
    local Sources = require("lib/bookshelf_sources")
    local spec = Sources.get and Sources.get("mangadex")
    if spec then
        local t2, _h2, loading = Sources.emptyText("mangadex", { kind = "mangadex", list = "popular" }, nil)
        assert(t2 and loading == true, "and the registry passes it on")
    end
end)

-- Lists opened inside a shelf ("More like this", an author), "New for you",
-- and a title marked Completed counting as read.
-- A list opened inside the Downloaded shelf (a title's Related, More like
-- this, an author): a title opened from it shows what it has, not only its
-- downloads (KLC: "Nothing downloaded yet" for a related title).
t.test("a title opened from a list keeps the list, whatever shelf it was on", function()
    reset()
    local DOWNLOADED = { kind = "mangadex", list = "downloaded" }
    local drill = { label = "More like Solo Leveling",
                    list_source = { kind = "mangadex", list = "similar", tags = { "391b0423-d847-456f-aff0-8b0cfc03066b" },
                                    not_id = "x" } }
    Src.fetch(DOWNLOADED, drill, 0, 12)
    local recs = Src.fetch(DOWNLOADED, drill, 0, 12)
    assert(#recs > 0, "the list is empty")
    local title
    for _i, r in ipairs(recs) do if r.drill and r.drill.manga then title = r break end end
    assert(title, "no title to open")
    eq(title.drill.list_source, drill.list_source, "the title does not know the list it came from")
    Src.fetch(DOWNLOADED, title.drill, 0, 50)
    local inside = Src.fetch(DOWNLOADED, title.drill, 0, 50)
    assert(#inside > 0, "the title shows nothing")
    local t1, t2 = Src.empty(DOWNLOADED, title.drill)
    assert(t1 ~= "Nothing downloaded yet", "read as the Downloaded shelf's")
    -- The list's own memo is left as it was.
    local again = Src.fetch({ kind = "mangadex", list = "similar", tags = drill.list_source.tags, not_id = "x" }, nil, 0, 12)
    for _i, r in ipairs(again) do
        if r.drill then eq(r.drill.list_source, nil, "the list's own records were changed") end
    end
end)

t.test("list drill-downs, new for you, completed reads through", function()
    reset()
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    -- More like this: served as its own list, without the title it came from.
    local drill = { label = "More like Solo Leveling",
                    list_source = { kind = "mangadex", list = "similar", tags = { "391b0423-d847-456f-aff0-8b0cfc03066b" },
                                    not_id = id, like = "Solo Leveling" } }
    Src.fetch(POPULAR, drill, 0, 12)
    local asked
    for _i, u in ipairs(calls) do if u:find("%.org/manga%?") then asked = u end end
    assert(asked and asked:find("includedTags", 1, true), tostring(asked))
    local recs = Src.fetch(POPULAR, drill, 0, 12)
    assert(#recs > 0)
    for _i, r in ipairs(recs) do assert(r.md_manga ~= id, "the title itself is left out") end
    -- New for you: followed titles with unread chapters, and how many.
    local Account = require("lib/bookshelf_mangadex_account")
    Account.save({ auth = { client_id = "c", client_secret = "s", refresh = "R", access = "A",
                            access_exp = os.time() + 600 }, username = "u" })
    local real = Net.api
    local feed = fixture("manga_feed")
    for _i, c in ipairs(feed.data) do
        for _j, r in ipairs(c.relationships or {}) do if r.type == "manga" then r.id = id end end
    end
    Net.api = function(url, o)
        if url:find("/user/follows/manga/feed", 1, true) then return feed end
        if url:find("/manga/read?", 1, true) then
            return { result = "ok", data = { [id] = { feed.data[1].id } } }
        end
        return real(url, o)
    end
    local NEW = { kind = "mangadex", list = "updates" }
    Src.fetch(NEW, nil, 0, 12)
    local nrecs = Src.fetch(NEW, nil, 0, 12)
    assert(#nrecs >= 1 and nrecs[1].md_manga == id, "the followed title with news")
    assert(nrecs[1].new_chapters and nrecs[1].new_chapters == #feed.data - 1, tostring(nrecs[1].new_chapters))
    Net.api = real
    -- Completed on MangaDex: every chapter reads as read.
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    settings.mangadex_volumes = false
    local before = Src.fetch(POPULAR, { manga = id }, 0, 500)
    local function anyUnread(list)
        for _i, r in ipairs(list) do
            for _j, b in ipairs(r.books or { r }) do if b.status == "unread" then return true end end
        end
    end
    assert(anyUnread(before), "unread before")
    Net.api = function(url, o)
        if url:find("/manga/status", 1, true) then return { result = "ok", statuses = { [id] = "completed" } } end
        return real(url, o)
    end
    Src.requestStatuses(true)
    Net.api = real
    assert(Src.statusOf(id) == "completed")
    local after = Src.fetch(POPULAR, { manga = id }, 0, 500)
    assert(not anyUnread(after), "completed: all read")
    -- Its volumes too, counted through the empty-but-answering READ_ALL.
    settings.mangadex_volumes = nil
    Store.bump()
    local vols = Src.fetch(POPULAR, { manga = id }, 0, 500)
    assert(#vols > 0 and not anyUnread(vols), "completed: every volume read")
    for _i, r in ipairs(vols) do
        if r.md_volume_book then eq(r.status, "finished") end
    end
    Account.signOut()
end)

-- The book's own title carries the manga's name, so the top panel, book
-- details and KOReader's screens say which manga "Volume 1" is.
t.test("a download's title carries the manga's name", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    -- A chapter.
    settings.mangadex_volumes = false
    local ch = Store.chaptersOf(id).chapters[1]
    assert(Src.download(ch.id, id, {}))
    local d = Store.download(ch.id)
    local title = custom_meta[d.path].custom_props.title
    assert(title == "Solo Leveling, " .. Src.chapterLabel(ch), title)
    -- A volume.
    settings.mangadex_volumes = nil
    assert(Src.downloadVolume(id, "1", {}))
    local v = Store.volumeDownload(id, "1")
    assert(v and custom_meta[v.path], "no metadata written for the volume")
    assert(custom_meta[v.path].custom_props.title == "Solo Leveling, Volume 1", custom_meta[v.path].custom_props.title)
    assert(custom_meta[v.path].custom_props.series == "Solo Leveling")
    settings.mangadex_volumes = false
    -- The title's own records carry the same name; a spine inside the
    -- title shows the short label (SpineShelf.shownTitle).
    local recs = Src.fetch(POPULAR, { manga = id }, 0, 500)
    for _i, r in ipairs(recs) do
        for _j, b in ipairs(r.books or { r }) do
            if not b.is_folder then
                assert(A.splitTitle(b.title or "", "Solo Leveling"), "a record without the manga's name: " .. tostring(b.title))
            end
        end
    end
end)

-- A book on a list shelf can come from the shelf's probe alone, its title
-- never opened: downloading it loads the chapter list first, then goes
-- ahead, instead of "Open the title once" (device report).
t.test("downloading a book whose title was never opened loads its chapters first", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    assert(Store.chaptersOf(id) == nil, "the title is not loaded yet")
    local got
    assert(Src.downloadVolume(id, "1", { on_done = function(path) got = path end }))
    assert(Store.chaptersOf(id), "the chapter list was loaded")
    local v = Store.volumeDownload(id, "1")
    assert(v and v.path, "the volume downloaded")
    eq(got, v.path)
end)

-- A new MangaDex shelf stands every book face out, at one height, each
-- title a series box with its cover; what the shelf already says stays.
t.test("a new MangaDex shelf's spine defaults", function()
    local tab = {}
    Src.shelfDefaults(tab)
    eq(tab.spine_face_out, "all")
    eq(tab.spine_same_size, "height")
    eq(tab.series_boxes, true)
    local own = { spine_face_out = false, spine_same_size = true, series_boxes = "spines" }
    Src.shelfDefaults(own)
    eq(own.spine_face_out, false); eq(own.spine_same_size, true); eq(own.series_boxes, "spines")
end)

-- The one-time metadata pass runs out of the load, a batch per UI tick:
-- queued here, run by drain(), which says how many ticks it took.
local UI = package.loaded["ui/uimanager"]
local ui_queue = {}
local function queueUI()
    ui_queue = {}
    local saved = { UI.scheduleIn, UI.nextTick }
    UI.scheduleIn = function(_s, _t, f) ui_queue[#ui_queue + 1] = f end
    UI.nextTick = function(_s, f) ui_queue[#ui_queue + 1] = f end
    return function() UI.scheduleIn, UI.nextTick = saved[1], saved[2] end
end
local function drain()
    local n = 0
    while #ui_queue > 0 do
        local f = table.remove(ui_queue, 1)
        n = n + 1
        f()
    end
    return n
end
-- unmark(kind, key) -- the index entry as an older version or the lost-files
-- pass left it: its metadata never brought up to date (no meta_v).
local function unmark(kind, key)
    local t = Store._persist.index[kind == "volume" and "volumes" or "chapters"]
    t[key].meta_v = nil
end

-- Downloads an older version made, or the lost-files pass found again, keep
-- "Volume 1" in their metadata until the store next loads them: then, each
-- book once and with no network, their titles are brought up to date. Marked
-- per book, not per index, so a book found later is not missed.
t.test("older downloads take the manga's name once each, offline", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    -- Two chapters as files of their own (before the volume, which then
    -- leaves them be), and the volume.
    settings.mangadex_volumes = false
    local chs = Store.chaptersOf(id).chapters
    assert(Src.download(chs[1].id, id, {}))
    assert(Src.download(chs[2].id, id, {}))
    settings.mangadex_volumes = nil
    assert(Src.downloadVolume(id, "1", {}))
    local vkey = Store.volKey(id, "1")
    local vpath = Store.volumeDownload(id, "1").path
    local p1, p2 = Store.download(chs[1].id).path, Store.download(chs[2].id).path
    assert(p1 ~= vpath and p2 ~= vpath, "a chapter went into the volume")
    eq(Store.volumeDownload(id, "1").meta_v, Src.META_V, "a fresh download is not marked up to date")
    eq(Store.download(chs[1].id).meta_v, Src.META_V)
    -- As an older version left them: short titles, unmarked.
    custom_meta[vpath].custom_props.title = "Volume 1"
    custom_meta[p1].custom_props.title = Src.chapterLabel(chs[1])
    Store.flush()
    unmark("volume", vkey); unmark("download", chs[1].id); unmark("download", chs[2].id)
    Store._reset()
    Src._setOnline(false)
    calls, custom_writes = {}, 0
    local restore = queueUI()
    assert(Store.download(chs[1].id), "the store loads")
    eq(custom_writes, 0, "rewritten inside the load")
    assert(not Store.volumeDownload(id, "1").meta_v, "marked before the pass ran")
    assert(drain() >= 1)
    restore()
    eq(Store.volumeDownload(id, "1").meta_v, Src.META_V, "the pass finished but did not mark the book")
    assert(#calls == 0, "no network")
    eq(custom_meta[vpath].custom_props.title, "Solo Leveling, Volume 1")
    eq(custom_meta[p1].custom_props.title, "Solo Leveling, " .. Src.chapterLabel(chs[1]))
    eq(custom_meta[p2].custom_props.title, "Solo Leveling, " .. Src.chapterLabel(chs[2]))
    eq(custom_writes, 2, "the already-named chapter was written again")
    assert(custom_meta[vpath].custom_props.series == "Solo Leveling", "the rest of its metadata was lost")
    -- The shelf's record is titled from the index, whatever the file says.
    custom_meta[vpath].custom_props.title = "Volume 1"
    local vol = Src.volumeRecord(Store.dl_manga[id], { volume = "1", chapters = {} }, nil, nil)
    assert(vol.downloaded)
    eq(vol.title, "Solo Leveling, Volume 1")
    -- Once: loaded again, nothing is rewritten.
    custom_meta[p1].custom_props.title = "Changed by hand"
    Store.flush()
    Store._reset()
    custom_writes = 0
    restore = queueUI()
    assert(Store.download(chs[1].id))
    drain()
    restore()
    eq(custom_writes, 0, "rewritten again on the next load")
    eq(custom_meta[p1].custom_props.title, "Changed by hand")
end)


-- A volume says which chapters it holds: on the record (the top panel and
-- book details show its description) and in a download's metadata.
t.test("chapterSpan: first and last chapter, sorted by number", function()
    eq(Src.chapterSpan({ { chapter = "152.5" }, { chapter = "113" }, { chapter = "120" } }), "Chapters 113-152.5")
    eq(Src.chapterSpan({ { chapter = "113" } }), "Chapter 113")
    eq(Src.chapterSpan({ { chapter = "9" }, { chapter = "10" } }), "Chapters 9-10")
    eq(Src.chapterSpan({ { title = "Extra" }, { chapter = "4" } }), "Chapter 4", "an unnumbered extra counts for nothing")
    eq(Src.chapterSpan({ { title = "Oneshot" } }), nil)
    eq(Src.chapterSpan({}), nil)
end)

t.test("a volume's record and download carry its chapter span", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local v = Src.volumeOf(id, "1")
    local span = Src.chapterSpan(v.chapters)
    assert(span and span:find("^Chapters? "), tostring(span))
    local vol
    for _i, r in ipairs(Src.fetch(POPULAR, { manga = id }, 0, 500)) do if r.md_volume_book then vol = r break end end
    local blurb = Store.manga[id].description
    eq(vol.description, blurb and ("[" .. span .. "] " .. blurb) or span)
    settings.mangadex_volumes = nil
    assert(Src.downloadVolume(id, "1", {}))
    local d = Store.volumeDownload(id, "1")
    eq(custom_meta[d.path].custom_props.description, blurb and ("[" .. span .. "] " .. blurb) or span)
    -- On the device, from the download index: the same line.
    local again
    for _i, r in ipairs(Src.fetch(POPULAR, { manga = id }, 0, 500)) do if r.md_volume_book then again = r break end end
    assert(again.downloaded)
    eq(again.description, vol.description)
end)


-- A chapter wears its volume's cover (the title's when it has no volume, or
-- the volume's is not held): its Ch. badge tells it from the volume. Only a
-- chapter with no cover at all gets a made one; a downloaded chapter with
-- none shows its file's own cover.
t.test("chapter covers: the volume's cover, a made one only when none exists", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local manga = Store.manga[id]
    local ch = Store.chaptersOf(id).chapters[1]
    local rec = Src.chapterRecord(ch, manga, "/covers/vol1.jpg", nil)
    eq(rec.cover_image_path, "/covers/vol1.jpg")
    assert(rec.has_cover and not rec.cover_text, "a chapter with a cover got a made one")
    -- No cover at all: the made one.
    local bare = Src.chapterRecord(ch, manga, nil, nil)
    local HAIR = "\xE2\x80\x8A"
    assert(not bare.cover_image_path and not bare.has_cover)
    eq(bare.cover_text and bare.cover_text.title, "Ch." .. HAIR .. ch.chapter)
    eq(bare.cover_text.subtitle, ch.title or manga.title)
    local extra = Src.chapterRecord({ id = "x1", title = "Omake" }, manga, nil, nil)
    eq(extra.cover_text.title, "Omake")
    eq(extra.cover_text.subtitle, manga.title)
    -- Downloaded: the MangaDex cover too; with none, the file's own.
    settings.mangadex_volumes = false
    assert(Src.download(ch.id, id, {}))
    local dl = Src.chapterRecord(ch, manga, "/covers/vol1.jpg", nil)
    assert(dl.downloaded)
    eq(dl.cover_image_path, "/covers/vol1.jpg")
    local dl2 = Src.chapterRecord(ch, manga, nil, nil)
    assert(dl2.has_cover == true and not dl2.cover_image_path and not dl2.cover_text,
        "a downloaded chapter with no MangaDex cover should show its file's")
    settings.mangadex_volumes = nil
end)

-- Volumes downloaded before they said which chapters they hold get the span
-- at the head of their description, once; a title edited by hand stays.
t.test("older volumes take their chapter span once, offline", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    settings.mangadex_volumes = nil
    assert(Src.downloadVolume(id, "1", {}))
    local v = Store.volumeDownload(id, "1")
    local span = Src.chapterSpan(v.chapters)
    local blurb = Store.manga[id].description or "Blurb"
    local props = custom_meta[v.path].custom_props
    props.description = blurb
    props.title = "Edited by hand"
    Store.flush()
    unmark("volume", Store.volKey(id, "1"))
    Store._reset()
    Src._setOnline(false)
    calls, custom_writes = {}, 0
    local restore = queueUI()
    assert(Store.volumeDownload(id, "1"), "the store loads")
    drain()
    restore()
    eq(#calls, 0, "no network")
    eq(custom_meta[v.path].custom_props.description, "[" .. span .. "] " .. blurb)
    eq(custom_meta[v.path].custom_props.title, "Edited by hand", "a title edited by hand was rewritten")
    eq(custom_writes, 1)
    -- Once: loaded again, nothing is rewritten.
    Store.flush()
    Store._reset()
    custom_writes = 0
    restore = queueUI()
    assert(Store.volumeDownload(id, "1"))
    drain()
    restore()
    eq(custom_writes, 0, "rewritten again on the next load")
end)

-- A volume found again from its file has no chapter list of its own: its
-- span comes from the title's chapter list, when that is held.
t.test("a volume found again takes its span from the title's chapter list", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    settings.mangadex_volumes = nil
    assert(Src.downloadVolume(id, "1", {}))
    local v = Store.volumeDownload(id, "1")
    local span = Src.chapterSpan(Src.volumeOf(id, "1").chapters)
    custom_meta[v.path].custom_props = { title = "Volume 1" }
    custom_covers[v.path] = nil
    Store.flush()
    local key = Store.volKey(id, "1")
    unmark("volume", key)
    Store._persist.index.volumes[key].chapters = {}
    Store._reset()
    Src._setOnline(false)
    local restore = queueUI()
    assert(Store.volumeDownload(id, "1"))
    drain()
    restore()
    eq(custom_meta[v.path].custom_props.title, "Solo Leveling, Volume 1")
    eq(custom_meta[v.path].custom_props.description, span)
    assert(custom_covers[v.path], "no MangaDex cover for the file")
end)

-- The file's own first page is often a scanlation group's credits: a
-- downloaded book takes its MangaDex cover as KOReader's custom cover, so
-- the top panel, the file browser and History show that.
t.test("a download takes its MangaDex cover as KOReader's cover", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local c = Store.chaptersOf(id)
    local vcover = Store.coverIfHeld(id, c.volume_covers["1"])
    assert(vcover, "the fixture holds volume 1's cover")
    settings.mangadex_volumes = nil
    assert(Src.downloadVolume(id, "1", {}))
    local vpath = Store.volumeDownload(id, "1").path
    eq(custom_covers[vpath], vcover)
    -- A chapter: its volume's cover, or the title's when it has none.
    settings.mangadex_volumes = false
    local loose
    for _i, ch in ipairs(c.chapters) do
        if not ch.volume or ch.volume == "none" then loose = ch break end
    end
    local ch = loose or c.chapters[1]
    assert(Src.download(ch.id, id, {}))
    local p = Store.download(ch.id).path
    local want = loose and Store.coverIfHeld(id, Store.manga[id].cover_file)
        or Store.coverIfHeld(id, c.volume_covers[ch.volume])
    if p ~= vpath then eq(custom_covers[p], want) end
    -- A cover the reader picked is never replaced.
    custom_covers[vpath] = "/mine.jpg"
    Store.flush()
    unmark("volume", Store.volKey(id, "1"))
    Store._reset()
    local restore = queueUI()
    assert(Store.volumeDownload(id, "1"))
    drain()
    restore()
    eq(custom_covers[vpath], "/mine.jpg")
    settings.mangadex_volumes = nil
end)


-- The span goes in brackets at the head of the description, not a line of
-- its own, so the blurb keeps the room; a description written the old way
-- is put in the new form, once.
t.test("the span heads the description in brackets; the old form is redone once", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    settings.mangadex_volumes = nil
    assert(Src.downloadVolume(id, "1", {}))
    local v = Store.volumeDownload(id, "1")
    local span = Src.chapterSpan(v.chapters)
    custom_meta[v.path].custom_props.description = span .. "\n\nJust like how everyone adored heroes."
    Store.flush()
    unmark("volume", Store.volKey(id, "1"))
    Store._reset()
    local restore = queueUI()
    assert(Store.volumeDownload(id, "1"))
    drain()
    restore()
    eq(custom_meta[v.path].custom_props.description, "[" .. span .. "] Just like how everyone adored heroes.")
end)

-- A download's top panel shows what its remote record does: the title's
-- genres as the file's keywords (written when the file has none; a
-- reader's own kept), and MangaDex's community rating.
t.test("a download carries the title's genres and community rating", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local manga = Store.manga[id]
    manga.score = manga.score or 8.4
    assert(type(manga.tags) == "table" and #manga.tags > 0, "the fixture has tags")
    settings.mangadex_volumes = nil
    assert(Src.downloadVolume(id, "1", {}))
    local v = Store.volumeDownload(id, "1")
    local want_kw = table.concat(manga.tags, ", ")
    eq(custom_meta[v.path].custom_props.keywords, want_kw)
    -- Found again from its file: no keywords, a title record with no tags.
    custom_meta[v.path].custom_props.keywords = nil
    Store.dl_manga[id] = { id = id, title = manga.title, authors = manga.authors }
    Store.flush()
    unmark("volume", Store.volKey(id, "1"))
    Store._reset()
    Store.manga[id] = manga
    local restore = queueUI()
    assert(Store.volumeDownload(id, "1"))
    drain()
    restore()
    eq(custom_meta[v.path].custom_props.keywords, want_kw)
    eq(Store.dl_manga[id].tags and #Store.dl_manga[id].tags, #manga.tags, "the title record was not filled in")
    -- The community rating, out of five, for the file's path.
    eq(Src.downloadRating(v.path), math.floor(tonumber(manga.score) * 5 + 0.5) / 10)
    eq(Src.downloadRating("/books/other.epub"), nil)
    -- A reader's own keywords stay.
    custom_meta[v.path].custom_props.keywords = "Mine"
    Store.flush()
    unmark("volume", Store.volKey(id, "1"))
    Store._reset()
    Store.manga[id] = manga
    restore = queueUI()
    assert(Store.volumeDownload(id, "1"))
    drain()
    restore()
    eq(custom_meta[v.path].custom_props.keywords, "Mine")
end)

-- The title pass only rewrites the bare label an older version wrote: a title
-- a reader edited stays as it is.
t.test("amend leaves a hand-edited title alone", function()
    local restore = queueUI()
    Store.dl_manga = Store.dl_manga or {}
    local m = { id = "m1", title = "Berserk" }
    custom_meta["/r/a.cbz"] = { custom_props = { title = Src.chapterLabel({ chapter = "1" }) } }
    custom_meta["/r/b.cbz"] = { custom_props = { title = "My own name" } }
    local items = {
        { kind = "download", key = "a", entry = { path = "/r/a.cbz", manga_id = "m1", chapter = "1" }, manga = m },
        { kind = "download", key = "b", entry = { path = "/r/b.cbz", manga_id = "m1", chapter = "2" }, manga = m },
    }
    local done, marked = false, 0
    Src.amend(items, function() marked = marked + 1 end, function() done = true end)
    drain()
    restore()
    assert(done)
    eq(marked, 2)
    eq(custom_meta["/r/a.cbz"].custom_props.title, "Berserk, " .. Src.chapterLabel({ chapter = "1" }))
    eq(custom_meta["/r/b.cbz"].custom_props.title, "My own name")
end)

t.test("amend runs in batches over ticks and says done at the end", function()
    local restore = queueUI()
    local m = { id = "m1", title = "Berserk" }
    local items = {}
    for n = 1, 25 do
        local p = "/r/c" .. n .. ".cbz"
        custom_meta[p] = { custom_props = { title = Src.chapterLabel({ chapter = tostring(n) }) } }
        items[n] = { kind = "download", key = "c" .. n, manga = m,
                     entry = { path = p, manga_id = "m1", chapter = tostring(n) } }
    end
    local done = 0
    custom_writes = 0
    Src.amend(items, function() end, function() done = done + 1 end)
    eq(custom_writes, 0, "work done before the first tick")
    eq(#ui_queue, 1)
    ui_queue[1]()
    table.remove(ui_queue, 1)
    eq(custom_writes, Src.AMEND_BATCH, "one batch per tick")
    eq(done, 0, "done before the pass ended")
    local ticks = drain()
    restore()
    eq(ticks, 2, "25 books in batches of 10")
    eq(custom_writes, 25)
    eq(done, 1)
end)

t.test("a book the pass fails on stays unmarked; the next load finishes it", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    settings.mangadex_volumes = false
    local ch = Store.chaptersOf(id).chapters[1]
    assert(Src.download(ch.id, id, {}))
    local p = Store.download(ch.id).path
    custom_meta[p].custom_props.title = Src.chapterLabel(ch)
    Store.flush()
    unmark("download", ch.id)
    Store._reset()
    local DS = package.loaded["docsettings"]
    local real = DS.findCustomMetadataFile
    DS.findCustomMetadataFile = function() error("disk gone") end
    local restore = queueUI()
    assert(Store.download(ch.id))
    drain()
    DS.findCustomMetadataFile = real
    assert(not Store.download(ch.id).meta_v, "marked after a failed pass")
    -- Next launch it runs again and finishes.
    Store.flush()
    Store._reset()
    assert(Store.download(ch.id))
    drain()
    restore()
    eq(Store.download(ch.id).meta_v, Src.META_V)
    eq(custom_meta[p].custom_props.title, "Solo Leveling, " .. Src.chapterLabel(ch))
    settings.mangadex_volumes = nil
end)

-- ── Device test, 2026-11-29 ───────────────────────────────────────────────

-- synthFeed(list) -> a feed answer of { volume, chapter } pairs, one upload
-- each with pages; `limit` keeps the first n (a probe's limit=1).
local function synthFeed(list, limit)
    local data = {}
    for i, e in ipairs(list) do
        if limit and i > limit then break end
        data[#data + 1] = {
            id = string.format("00000000-0000-4000-8000-%012d", i), type = "chapter",
            attributes = { volume = e[1], chapter = e[2], pages = 20, translatedLanguage = "en",
                           readableAt = "2024-01-01T00:00:00+00:00" },
            relationships = { { id = "aaaaaaaa-0000-4000-8000-000000000001", type = "scanlation_group" } },
        }
    end
    return { result = "ok", data = data, total = #list }
end
local function feedLimit(url) return tonumber(url:match("[?&]limit=(%d+)")) end
local function withFeed(id, list)
    local real = Net.api
    Net.api = function(url, o)
        if url:find("/feed%?") and url:find(id, 1, true) then
            calls[#calls + 1] = url
            return synthFeed(list, feedLimit(url))
        end
        return real(url, o)
    end
    return function() Net.api = real end
end
local function onShelf(recs, id)
    for _i, r in ipairs(recs) do if r.md_manga == id then return r end end
end

-- So I'm a Spider, So What?: the shelf showed it, opening it fetched its
-- chapters (English starts at 74.1), and it left the shelf. Where a title
-- starts is decided from what the shelf's own probe saw, never from a title
-- the reader opened.
t.test("opening a title never takes it off the shelf it was opened from", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    -- The probe's one chapter is an unnumbered extra: where the title
    -- starts is not known from it, so the title shows.
    local list = { { nil, nil } }
    for i = 74, 80 do list[#list + 1] = { nil, i .. ".1" } end
    local restore = withFeed(id, list)
    Src.fetch(POPULAR, nil, 0, 12)      -- probes (limit 1)
    local recs, total = Src.fetch(POPULAR, nil, 0, 12)
    assert(onShelf(recs, id), "shown: where it starts is not known")
    Src.fetch(POPULAR, { manga = id }, 0, 500)   -- opened: chapters fetched
    assert(Store.chaptersOf(id) and #Store.chaptersOf(id).chapters == 8, "chapters held")
    local after, total2 = Src.fetch(POPULAR, nil, 0, 12)
    assert(onShelf(after, id), "still on the shelf after opening it")
    eq(total2, total)
    restore()
end)

-- Komi Can't Communicate: the box said 0/3 (chapters 288, 500, 500.5) and
-- opened onto 2 books (volumes 22 and 37).
t.test("a box counts what opening it shows: volumes, then loose chapters", function()
    reset()
    settings.mangadex_hide_partway = false
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    local restore = withFeed(id, { { "22", "288" }, { "37", "500" }, { "37", "500.5" } })
    Src.fetch(POPULAR, nil, 0, 100000)   -- probes (first chapters)
    local box = onShelf(Src.fetch(POPULAR, nil, 0, 100000), id)
    assert(box and box.books, "a box from the probe")
    local inside = Src.fetch(POPULAR, { manga = id }, 0, 500)
    inside = Src.fetch(POPULAR, { manga = id }, 0, 500)
    eq(#inside, 2)
    eq(box.book_count, #inside)
    eq(#box.books, #inside)
    restore()
end)

-- So I'm a Spider: the box said 0/14 from an older probe, the title opened
-- onto 15. Opening it brings the probe up to date, so a later shelf (the
-- chapters file gone, as after clearing the cache) agrees.
t.test("opening a title updates its box's count, and a stale probe is refreshed", function()
    reset()
    settings.mangadex_hide_partway = false
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    local list = {}
    for i = 1, 14 do list[#list + 1] = { nil, tostring(i) } end
    local restore = withFeed(id, list)
    Src.fetch(POPULAR, nil, 0, 100000)
    eq(onShelf(Src.fetch(POPULAR, nil, 0, 100000), id).book_count, 14)
    restore()
    list[#list + 1] = { nil, "15" }
    restore = withFeed(id, list)
    local inside = Src.fetch(POPULAR, { manga = id }, 0, 500)
    inside = Src.fetch(POPULAR, { manga = id }, 0, 500)
    eq(#inside, 15)
    eq(onShelf(Src.fetch(POPULAR, nil, 0, 100000), id).book_count, 15)
    -- Without the chapters (forgotten): the probe alone says the same.
    Store.chapters[id] = false
    Store.bump()
    eq(onShelf(Src.fetch(POPULAR, nil, 0, 100000), id).book_count, 15)
    -- A quick re-check that finds a different number of uploads drops the
    -- probe's old list, so the next whole shelf asks again.
    Store.chapters[id] = false
    Store.putProbe({ [id] = { readable = 16, first = 1 } })
    assert(not Store.probeOf(id).chapters, "a stale list is not kept")
    Store.putProbe({ [id] = { readable = 15, chapters = { { id = "x", chapter = "1" } } } })
    Store.putProbe({ [id] = { readable = 15, first = 1 } })
    assert(Store.probeOf(id).chapters, "the same count keeps the list")
    restore()
end)

t.test("a title's one volume with no cover of its own wears the title's", function()
    -- PW5: Suikoden (one volume, no volume cover) opened onto a blank Vol.1.
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    local manga = Store.manga[id]
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local c = Store.chaptersOf(id)
    local vols = {}
    for _i, v in ipairs(require("lib/bookshelf_mangadex_api").byVolume(c.chapters)) do vols[#vols + 1] = v end
    eq(#vols, 1, "the fixture's title has one volume")
    c.volume_covers = {}
    Store.bump()
    local recs = Src.fetch(POPULAR, { manga = id }, 0, 500)
    local vol
    for _i, r in ipairs(recs) do if r.md_volume_book then vol = r break end end
    eq(vol.cover_image_path, Store.coverIfHeld(id, manga.cover_file))
end)

-- Komi Vol. 22 showed the Vol. 37 art (the title's cover) until previewed.
t.test("a volume tile never wears another volume's cover", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    local manga = Store.manga[id]
    -- Covers are not fetched: none held but the title's own.
    local real_fetch = Net.fetchFile
    Net.fetchFile = function(url, path) fetched[#fetched + 1] = url return false, { err = "x" } end
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    Net.fetchFile = real_fetch
    local c = Store.chaptersOf(id)
    assert(c.volume_covers["1"], "the cover list came with the chapters")
    local recs = Src.fetch(POPULAR, { manga = id }, 0, 500)
    local vol
    for _i, r in ipairs(recs) do if r.md_volume_book then vol = r break end end
    assert(vol, "a volume")
    assert(Store.coverIfHeld(id, manga.cover_file), "the title's cover is held")
    assert(not vol.cover_image_path, "a volume took the title's cover: " .. tostring(vol.cover_image_path))
    assert(vol.has_cover == false and vol.cover_text, "a made cover instead")
    -- Only the covers of volumes there are chapters of are asked for.
    for _i, u in ipairs(fetched) do
        for v, file in pairs(c.volume_covers) do
            if v ~= "1" then assert(not u:find(file, 1, true), "fetched volume " .. v .. "'s cover") end
        end
    end
end)

-- Kobo, The Eminence in Shadow: Shadow Side Story: opened on the Downloaded
-- shelf after a restart, Vol. 1 and Vol. 2 both wore the title's cover
-- (another volume's art), while each file, and so the top panel, had its
-- own. The shelf read the chapter list only from memory, which holds it once
-- the title was opened.
t.test("the Downloaded shelf gives each book its own volume's cover after a restart", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    local restore = withFeed(id, { { "1", "1" }, { "1", "2" }, { "2", "3" }, { "2", "4" }, { "3", "5" } })
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local c = Store.chaptersOf(id)
    local v1 = Store.coverIfHeld(id, c.volume_covers["1"])
    local v2 = Store.coverIfHeld(id, c.volume_covers["2"])
    local v3 = Store.coverIfHeld(id, c.volume_covers["3"])
    assert(v1 and v2 and v3 and v1 ~= v2 and v2 ~= v3, "the volume covers held")
    assert(v1 ~= Store.coverIfHeld(id, Store.manga[id].cover_file), "the title's cover is another")
    settings.mangadex_volumes = nil
    assert(Src.downloadVolume(id, "1", {}))
    assert(Src.downloadVolume(id, "2", {}))
    settings.mangadex_volumes = false
    local ch5
    for _i, ch in ipairs(c.chapters) do if ch.chapter == "5" then ch5 = ch end end
    assert(Src.download(ch5.id, id, {}))
    settings.mangadex_volumes = nil
    restore()
    local p1, p2 = Store.volumeDownload(id, "1").path, Store.volumeDownload(id, "2").path
    local p5 = Store.download(ch5.id).path
    assert(p5 ~= p1 and p5 ~= p2, "a chapter file of its own")
    eq(custom_covers[p1], v1)
    eq(custom_covers[p2], v2)
    eq(custom_covers[p5], v3)
    -- Restarted, offline, the title not opened since.
    Store.flush(); Store._reset(); Src._reset()
    Src._setOnline(false)
    calls = {}
    local DL = { kind = "mangadex", list = "downloaded" }
    local function coverOf(recs, path)
        for _i, r in ipairs(recs) do if r.filepath == path then return r.cover_image_path end end
    end
    local inside = Src.fetch(DL, { manga = id, downloaded = true }, 0, 20)
    eq(coverOf(inside, p1), v1)
    eq(coverOf(inside, p2), v2)
    eq(coverOf(inside, p5), v3)
    local box = Src.fetch(DL, nil, 0, 20)[1]
    eq(coverOf(box.books, p1), v1)
    eq(coverOf(box.books, p2), v2)
    eq(coverOf(box.books, p5), v3)
    eq(#calls, 0)
end)

-- The top panel said just "Volume 22": a remote book's title carries the
-- manga's name, as a downloaded one does; inside the title, its spine drops
-- it again.
t.test("remote volume and chapter titles carry the manga's name", function()
    loaded()
    local manga = Store.manga[MANGA]
    local recs = Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    local saw = 0
    for _i, r in ipairs(recs) do
        if r.md_volume_book or r.md_chapter then
            saw = saw + 1
            assert(r.title:find("^Solo Leveling, "), r.title)
            eq(r.display_title, r.title)
            -- SpineShelf.shownTitle's split: what a spine inside the title shows.
            local short = A.splitTitle(r.display_title, r.series_name) or r.display_title
            assert(short:find("^Volume ") or short:find("^Chapter "), short)
        end
    end
    assert(saw > 0, "remote books")
    local ch = Src.chapterRecord(Store.chaptersOf(MANGA).chapters[2], manga, nil, nil)
    eq(ch.title, "Solo Leveling, " .. Src.chapterLabel(Store.chaptersOf(MANGA).chapters[2]))
    -- The shelf's own titles stay as they are (chapters as books: the
    -- fixture's title has one volume, and a title of one book is that book).
    local saved = settings.mangadex_volumes
    settings.mangadex_volumes = false
    Store.bump()
    eq(Src.fetch(POPULAR, nil, 0, 12)[1].title, "Solo Leveling")
    settings.mangadex_volumes = saved
    Store.bump()
end)

-- Review fixes: opening a title that no shelf probed leaves its probe stale
-- (so the next shelf view asks), cover job keys name the covers they carry,
-- and a title with no chapters records what was readable.
t.test("opening a title no shelf probed leaves the probe stale, so a shelf asks", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    local restore = withFeed(id, { { nil, "1" }, { nil, "2" } })
    Src.requestManga(id)
    local p = Store.probeOf(id)
    assert(p and p.first == nil, "no verdict from opening")
    assert(os.time() - (p.at or 0) > Store.PROBE_TTL, "stale: the next shelf view probes")
    local before = #calls
    Src.fetch(POPULAR, nil, 0, 100000)
    assert(#calls > before, "the shelf probed it though its chapters are held")
    -- A shelf's own probe answered first: opening keeps it fresh.
    Store.putProbe({ [id] = { readable = 2, first = 1 } })
    Src.requestManga(id)
    p = Store.probeOf(id)
    eq(p.first, 1)
    assert(os.time() - (p.at or 0) < 100, "kept fresh")
    restore()
end)

t.test("probeFromChapters records what was readable, not the feed's upload count", function()
    local Work = require("lib/bookshelf_mangadex_work")
    eq(Src.probeFromChapters({}, 5, nil).readable, 0)
    eq(Src.probeFromChapters({ { id = "a", chapter = "1" } }, 5, nil).readable, 5)
end)

t.test("cover job keys name the covers, not list positions", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    local restore = withFeed(id, { { "1", "1" }, { "2", "2" }, { "3", "3" } })
    local real = Jobs.enqueue
    local keys = {}
    Jobs.enqueue = function(lane, task)
        if task.kind == "covers" then keys[#keys + 1] = task.key end
        return real(lane, task)
    end
    Src.requestManga(id)
    Jobs.enqueue = real
    restore()
    for _i, k in ipairs(keys) do
        assert(not k:find(":%d+$") or k:find("%.%a+"), "key names files: " .. k)
    end
end)

-- A long title the probe saw only the start of: the drill's count (volumes)
-- is not known until it is opened, so the box says none.
t.test("a box says no count until it can be the drill's count", function()
    reset()
    settings.mangadex_hide_partway = false
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    local list = {}
    for i = 1, 50 do list[#list + 1] = { tostring(math.ceil(i / 5)), tostring(i) } end
    local restore = withFeed(id, list)
    Src.fetch(POPULAR, nil, 0, 100000)
    local box = onShelf(Src.fetch(POPULAR, nil, 0, 100000), id)
    assert(box and box.books, "a box from the probe")
    assert(box.count_unknown, "the count is not known")
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local inside = Src.fetch(POPULAR, { manga = id }, 0, 500)
    box = onShelf(Src.fetch(POPULAR, nil, 0, 100000), id)
    assert(not box.count_unknown, "known once opened")
    eq(box.book_count, #inside)
    restore()
end)

-- A whole shelf counted every chapter of every title through finishedHere
-- (PW5: 7,403 lookups a build) when nothing was finished here and no marks
-- were held: the count is then 0 with no lookups. One finished here counts.
t.test("box counts look up nothing when nothing is read or finished here", function()
    reset()
    settings.mangadex_hide_partway = false
    Src.fetch(POPULAR, nil, 0, 12)
    local id = MANGA
    local list = {}
    for i = 1, 20 do list[#list + 1] = { tostring(math.ceil(i / 5)), tostring(i) } end
    local restore = withFeed(id, list)
    Src.fetch(POPULAR, nil, 0, 100000)
    local real, asked = Store.finishedHere, 0
    Store.finishedHere = function(cid) asked = asked + 1; return real(cid) end
    Store.bump()
    local box = onShelf(Src.fetch(POPULAR, nil, 0, 100000), id)
    Store.finishedHere = real
    assert(box and box.books, "a box from the probe")
    eq(box.finished_count, 0)
    eq(asked, 0, "chapters looked up one by one with nothing to find")
    -- One finished here: counted, and its volume read as started.
    local first = Store.probeOf(id).chapters[1]
    Store.setFinishedHere(first.id, true)
    Store.bump()
    box = onShelf(Src.fetch(POPULAR, nil, 0, 100000), id)
    eq(box.books[1].status, "reading")
    restore()
end)

local function signIn()
    require("lib/bookshelf_mangadex_account").save({ auth = { client_id = "c", client_secret = "s",
        refresh = "R", access = "A", access_exp = os.time() + 600 }, username = "u" })
end
local function signOut()
    local Account = require("lib/bookshelf_mangadex_account")
    Account.signOut(); Account._reset()
end

-- ── The shelf editor's Sort and Filters ───────────────────────────────────
-- The editor's pages stood in for: the last page opened, its chips tapped by
-- name, Back pressed.
local function withPages(fn)
    local saved = package.loaded["lib/bookshelf_chip_editor"]
    local saved_in = package.loaded["ui/widget/inputdialog"]
    local pages = {}
    package.loaded["lib/bookshelf_chip_editor"] = {
        _menu = function(spec)
            local h = { spec = spec, refresh = function() end }
            pages[#pages + 1] = h
            return h
        end,
        _closeMenu = function() end,
    }
    local typed
    -- An input dialog answers at once: typed text and OK.
    package.loaded["ui/widget/inputdialog"] = { new = function(_s, o)
        o.getInputText = function() return typed end
        o.onShowKeyboard = function() if typed then o.buttons[1][2].callback() end end
        return o
    end }
    local function chips(h)
        local out = {}
        for _i, b in ipairs(h.spec.page().blocks) do
            if b.type == "chips" then for _j, it in ipairs(b.items) do out[#out + 1] = it end end
        end
        return out
    end
    local function tap(h, text)
        for _i, it in ipairs(chips(h)) do
            if it.text == text or it.text:find(text, 1, true) == 1 then return it.callback() end
        end
        error("no chip " .. text)
    end
    local function on(h)
        local out = {}
        for _i, it in ipairs(chips(h)) do if it.on then out[#out + 1] = it.text end end
        return table.concat(out, ",")
    end
    local ok, err = pcall(fn, pages, tap, on, function(v) typed = v end)
    package.loaded["lib/bookshelf_chip_editor"] = saved
    package.loaded["ui/widget/inputdialog"] = saved_in
    if not ok then error(err, 0) end
end

t.test("editor: a catalogue shelf gets Sort and Filters; own lists and Downloaded do not", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    local Sources = require("lib/bookshelf_sources")
    local function texts(src)
        local rows = UI.editorRows({ source = src })
        local out = {}
        for _r, row in ipairs(rows) do
            for _b, b in ipairs(row) do out[#out + 1] = Sources.buttonText(b, { source = src }) end
        end
        return table.concat(out, " | ")
    end
    eq(texts({ kind = "mangadex", list = "popular" }), "List: Popular | Sort: Most followed | Filters: None")
    eq(texts({ kind = "mangadex", list = "search", query = "x" }), "List: Search: x | Sort: Best match | Filters: None")
    eq(texts({ kind = "mangadex", list = "rated", sort = "title", year = 2010, origin = { "ko" } }),
        "List: Top rated | Sort: Title | Filters: 2")
    eq(texts({ kind = "mangadex", list = "downloaded" }), "List: Downloaded")
    eq(texts({ kind = "mangadex", list = "follows" }), "List: Followed")
    eq(texts({ kind = "mangadex", list = "mdlist", list_id = "x" }), "List: MangaDex list")
    -- Within the editor's cap.
    assert(#UI.editorRows({ source = { list = "popular" } }) <= Sources.MAX_EDITOR_ROWS)
end)

t.test("editor: Sort picks MangaDex's order; the list's own is no sort", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    withPages(function(pages, tap, on)
        local draft = { source = { kind = "mangadex", list = "popular" } }
        local done_n = 0
        UI.sortPage(draft, function() done_n = done_n + 1 end)
        local p = pages[#pages]
        eq(on(p), "Most followed")
        tap(p, "Title")
        eq(draft.source.sort, "title")
        eq(on(p), "Title")
        tap(p, "Most followed")
        eq(draft.source.sort, nil, "the list's own order")
        p.spec.on_back()
        eq(done_n, 1, "saved on Back")
        -- A search keeps its best match until a sort is picked.
        draft = { source = { kind = "mangadex", list = "search", query = "frieren" } }
        UI.sortPage(draft, function() end)
        p = pages[#pages]
        eq(on(p), "Best match")
        tap(p, "Most followed")
        eq(draft.source.sort, "followed")
        tap(p, "Best match")
        eq(draft.source.sort, nil)
    end)
end)

t.test("editor: Filters set status, demographic, language, a year, left-out genres", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    withPages(function(pages, tap, on, type_in)
        local draft = { source = { kind = "mangadex", list = "latest" } }
        UI.filterPage(draft, function() end)
        local p = pages[#pages]
        eq(on(p), "Any year")
        tap(p, "Ongoing"); tap(p, "Completed"); tap(p, "Ongoing")
        tap(p, "Seinen"); tap(p, "None")
        tap(p, "Manhwa")
        type_in("2015")
        tap(p, "Choose a year")
        local src = draft.source
        eq(src.year, 2015)
        eq(on(p), "Completed,Seinen,None,Manhwa,2015 \xE2\x80\xBA")
        type_in("soon")
        tap(p, "2015")
        eq(src.year, 2015, "not a year: kept")
        eq(table.concat(src.pub_status, ","), "completed")
        eq(table.concat(src.demographic, ","), "seinen,none")
        eq(table.concat(src.origin, ","), "ko")
        local A2 = require("lib/bookshelf_mangadex_api")
        local url = A2.mangaListUrl(src, {}, 0, 30)
        assert(url:find("status%5B%5D=completed", 1, true) and url:find("publicationDemographic%5B%5D=none", 1, true)
            and url:find("originalLanguage%5B%5D=ko", 1, true) and url:find("year=2015", 1, true), url)
        eq(UI.filterCount(src), 5)
        tap(p, "Clear filters")
        eq(UI.filterCount(src), 0)
        eq(A2.mangaListUrl(src, {}, 0, 30), A2.mangaListUrl({ list = "latest" }, {}, 0, 30), "back to the plain list")
        -- A genre shelf leaves genres out on its List page, not here.
        UI.filterPage({ source = { kind = "mangadex", list = "genre", tags = { "a" } } }, function() end)
        local found = false
        for _i, b in ipairs(pages[#pages].spec.page().blocks) do
            if b.type == "heading" and b.text == "Tags" then found = true end
        end
        assert(not found, "no Tags section on a tag shelf")
    end)
end)

t.test("editor: changing the list clears the sort, and the filters off a catalogue list", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    withPages(function(pages, tap)
        local draft = { source = { kind = "mangadex", list = "popular", sort = "title",
            pub_status = { "ongoing" }, demographic = { "shounen" }, year = 2010, origin = { "ko" } } }
        local done_n = 0
        UI.pick(draft, function() done_n = done_n + 1 end)
        tap(pages[#pages], "Latest updates")
        -- Another catalogue list: the filters stay, the sort (a choice on the
        -- old list) goes.
        eq(draft.source.list, "latest")
        eq(draft.source.sort, nil)
        eq(draft.source.year, 2010)
        eq(A.filterKey(draft.source), "st=ongoing;d=shounen;y=2010;o=ko")
        draft.source.sort = "title"
        -- Not a catalogue list: everything goes, and the key is the plain one.
        signIn()
        UI.pick(draft, function() end)
        tap(pages[#pages], "Followed")
        eq(draft.source.list, "follows")
        eq(draft.source.sort, nil); eq(draft.source.pub_status, nil); eq(draft.source.demographic, nil)
        eq(draft.source.year, nil); eq(draft.source.origin, nil)
        eq(A.filterKey(draft.source), "")
        eq(Src.levelKey(draft.source), Src.levelKey({ list = "follows" }), "no filter suffix on the key")
        -- And back: the defaults, nothing resurrected.
        UI.pick(draft, function() end)
        tap(pages[#pages], "Popular")
        eq(A.filterKey(draft.source), "")
        eq(A.mangaListUrl(draft.source, {}, 0, 30), A.mangaListUrl({ list = "popular" }, {}, 0, 30))
        signOut()
    end)
end)

t.test("editor: a new shelf is named after its list, not \"MangaDex\"", function()
    -- The editor runs the source's picker while the shelf is still "New
    -- shelf", then swaps that sentinel for the source's own label. The picker
    -- kept "New shelf", so every new MangaDex shelf came out "MangaDex".
    local UI = require("lib/bookshelf_mangadex_ui")
    withPages(function(pages, tap)
        local draft = { label = "New shelf", source = { kind = "mangadex" } }
        UI.pick(draft, function() end)
        tap(pages[#pages], "Popular")
        eq(draft.label, "Popular manga")
        -- Named by the source already (an older draft): renamed too.
        draft = { label = "MangaDex", source = { kind = "mangadex" } }
        UI.pick(draft, function() end)
        tap(pages[#pages], "Top rated")
        eq(draft.label, "Top rated manga")
        -- A name the reader chose stays.
        draft = { label = "Orla's", source = { kind = "mangadex", list = "popular" } }
        UI.pick(draft, function() end)
        tap(pages[#pages], "Latest updates")
        eq(draft.label, "Orla's")
    end)
end)

t.test("editor: MangaDex's own lists are one tap, under fixed names", function()
    -- Seasonal, staff picks and the supporters' featured list are public
    -- MDLists MangaDex keeps for its home page; the seasonal one is the same
    -- list season after season, retitled ("Seasonal: Fall 2026").
    local UI = require("lib/bookshelf_mangadex_ui")
    withPages(function(pages, tap, on)
        local draft = { label = "New shelf", source = { kind = "mangadex" } }
        UI.pick(draft, function() end)
        tap(pages[#pages], "Seasonal")
        eq(draft.source.list, "mdlist")
        eq(draft.source.list_id, A.CURATED.seasonal.id)
        eq(draft.source.curated, "seasonal")
        eq(draft.label, "Seasonal manga")       -- not the season's own title
        eq(UI.listName(draft.source), "Seasonal")
        -- shown chosen, and a pasted list is not
        UI.pick(draft, function() end)
        local chosen = on(pages[#pages])
        assert(chosen:find("Seasonal", 1, true) and not chosen:find("A MangaDex list", 1, true), chosen)
        tap(pages[#pages], "Staff picks")
        eq(draft.source.curated, "recommended")
        eq(draft.label, "Staff picks")
    end)
end)

t.test("related titles: a list in relation order, from the title's own record", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    local ID = {
        doujin = "aaaaaaaa-0000-4000-8000-000000000001",
        sequel = "aaaaaaaa-0000-4000-8000-000000000002",
        side   = "aaaaaaaa-0000-4000-8000-000000000003",
    }
    local src = UI.relatedSource({ id = "bbbbbbbb-0000-4000-8000-000000000000", title = "T", related = {
        { id = ID.doujin, rel = "doujinshi" }, { id = ID.sequel, rel = "sequel" }, { id = ID.side, rel = "side_story" },
    } })
    eq(src.list, "related")
    eq(src.related[1].id, ID.sequel); eq(src.related[2].id, ID.side); eq(src.related[3].id, ID.doujin)
    eq(UI.listName(src), "Related to T")
    eq(UI.relatedSource({ id = "x", title = "T" }), nil, "no related titles: no list")
    -- The list asks MangaDex for exactly those titles, in that order.
    reset()
    local asked
    local real = Net.api
    Net.api = function(url, o)
        if url:find("/manga?", 1, true) and url:find("ids", 1, true) then
            asked = url
            local data = {}
            for _i, id in ipairs({ ID.doujin, ID.side, ID.sequel }) do
                data[#data + 1] = { id = id, type = "manga", attributes = { title = { en = id:sub(-1) } }, relationships = {} }
            end
            return { result = "ok", data = data, total = 3 }
        end
        if url:find("/statistics/", 1, true) then return { result = "ok", statistics = {} } end
        return real(url, o)
    end
    local W = require("lib/bookshelf_mangadex_work")
    local res = W.list({ source = src, lang = "en", rating = "safe" })
    Net.api = real
    assert(asked, "asked for the titles by id")
    local order = {}
    for _i, m in ipairs(res.items) do order[#order + 1] = m.id:sub(-1) .. ":" .. tostring(m.relation) end
    eq(table.concat(order, " "), "2:sequel 3:side_story 1:doujinshi")
end)

t.test("editor: Popular this month is a list of its own", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    withPages(function(pages, tap)
        local draft = { label = "New shelf", source = { kind = "mangadex" } }
        UI.pick(draft, function() end)
        tap(pages[#pages], "Popular this month")
        eq(draft.source.list, "trending")
        eq(draft.label, "Popular this month")
        assert(UI.sortable(draft.source), "a catalogue list: sort and filters")
    end)
end)

t.test("editor: an automatic name carries the shelf's filters, and follows them", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    eq(UI.shelfName({ list = "popular", demographic = { "shounen" }, pub_status = { "completed" } }),
        "Popular manga: Shounen, Completed")
    eq(UI.shelfName({ list = "rated", year = 2015, origin = { "ko" } }), "Top rated manga: Manhwa, 2015")
    eq(UI.shelfName({ list = "popular" }), "Popular manga")
    withPages(function(pages, tap)
        local draft = { label = "Popular manga", source = { kind = "mangadex", list = "popular" } }
        UI.filterPage(draft, function() end)
        tap(pages[#pages], "Shounen")
        pages[#pages].spec.on_back()
        eq(draft.label, "Popular manga: Shounen")
        UI.filterPage(draft, function() end)
        tap(pages[#pages], "Shounen")          -- off again
        pages[#pages].spec.on_back()
        eq(draft.label, "Popular manga")
        -- A typed name is left alone.
        draft.label = "Mine"
        UI.filterPage(draft, function() end)
        tap(pages[#pages], "Seinen")
        pages[#pages].spec.on_back()
        eq(draft.label, "Mine")
    end)
end)

t.test("tag picker: content warnings only where the content setting reaches them", function()
    -- Gore and Sexual Violence on a Safe-only device were offers of what it
    -- will never show (maintainer).
    local UI = require("lib/bookshelf_mangadex_ui")
    local list = {
        { id = "11111111-1111-4111-8111-000000000001", name = "Action", group = "genre" },
        { id = "11111111-1111-4111-8111-000000000002", name = "Gore", group = "content" },
        { id = "11111111-1111-4111-8111-000000000003", name = "Sexual Violence", group = "content" },
    }
    local real, prev = Src.tagList, settings.mangadex_rating
    Src.tagList = function() return list end
    local function shown(rating, source)
        settings.mangadex_rating = rating
        local out
        withPages(function(pages)
            UI.genrePicker(source or { list = "genre" }, function() end)
            local names = {}
            for _i, b in ipairs(pages[#pages].spec.page().blocks) do
                if b.type == "chips" then
                    for _j, it in ipairs(b.items) do names[#names + 1] = (it.text:gsub("^[^%w]+ ", "")) end
                end
            end
            out = table.concat(names, ",")
        end)
        return out
    end
    -- Put back whatever happens: a stub left behind broke the next test.
    local ok, err = pcall(function()
        eq(shown("safe"), "Make the shelf,Action")
        eq(shown("suggestive"), "Make the shelf,Action,Gore")
        eq(shown("erotica"), "Make the shelf,Action,Gore,Sexual Violence")
        eq(shown("all"), "Make the shelf,Action,Gore,Sexual Violence")
        -- one the shelf already uses stays, so it can be taken off
        eq(shown("safe", { list = "genre", exclude = { "11111111-1111-4111-8111-000000000002" } }),
            "Make the shelf,Action,Gore")
    end)
    Src.tagList = real
    settings.mangadex_rating = prev
    if not ok then error(err, 0) end
end)

t.test("editor: the exclusions chip names one or two genres, counts more", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    withPages(function(pages, _tap, _on)
        local function chipText(names)
            local src = { kind = "mangadex", list = "popular", exclude = {}, exclude_names = names }
            for i = 1, #names do src.exclude[i] = "id" .. i end
            UI.filterPage({ source = src }, function() end)
            for _i, b in ipairs(pages[#pages].spec.page().blocks) do
                if b.type == "chips" then
                    for _j, it in ipairs(b.items) do
                        if it.text:find("eave") or it.text:find("eaving") then return it.text end
                    end
                end
            end
        end
        eq(chipText({ "Romance" }), "Leaving out Romance \xE2\x80\xBA")
        eq(chipText({ "Romance", "Horror" }), "Leaving out Romance, Horror \xE2\x80\xBA")
        eq(chipText({ "A", "B", "C", "D", "E" }), "Leaving out 5 tags \xE2\x80\xBA")
        eq(chipText({}), "Leave out tags \xE2\x80\xBA")
    end)
end)

-- ── Tag pills ─────────────────────────────────────────────────────────────
local function fakeShelf()
    local w = { opened = {} }
    function w:_expandSourceNav(rec) self.opened[#self.opened + 1] = rec end
    return w
end

t.test("search from any shelf: offered while MangaDex is on, opens the results list", function()
    reset()
    settings.mangadex_enabled = nil
    eq(#Sources.searchAnywhereIds(), 0, "off: not offered")
    settings.mangadex_enabled = true
    eq(table.concat(Sources.searchAnywhereIds(), ","), "mangadex")
    local spec = Sources.get("mangadex")
    local ok, text = Sources.call(spec, "search_anywhere_text")
    assert(ok and text == "Search MangaDex", tostring(text))
    local w = fakeShelf()
    w._drilldown_path = { { kind = "folder", label = "Some folder" } }
    local ok2, done = Sources.call(spec, "search_anywhere", "berserk", { widget = w })
    assert(ok2 and done == true, "opened")
    eq(#w.opened, 1)
    eq(#w._drilldown_path, 0, "a new search, not nested in the folder")
    local ls = w.opened[1].drill.list_source
    eq(ls.list, "search"); eq(ls.query, "berserk")
    eq(w.opened[1].source_kind, "mangadex")
end)

t.test("a tag's list is a new search: the trail it was tapped in goes", function()
    local chs = loaded()
    local UI = require("lib/bookshelf_mangadex_ui")
    local rec = Src.chapterRecord(chs[1], Store.manga[MANGA], nil, nil)
    rec.source_kind = "mangadex"
    local w = fakeShelf()
    w._drilldown_path = { { kind = "source_nav", label = "Some series" } }
    local trail
    function w:_expandSourceNav(r) trail = #self._drilldown_path; self.opened[#self.opened + 1] = r end
    local tap = UI.tagActions({ widget = w }, rec, "Fantasy")
    assert(tap() == true, "opened")
    eq(trail, 0)
end)

t.test("tag tap on a MangaDex shelf opens that tag's list, most followed first", function()
    local chs = loaded()
    local UI = require("lib/bookshelf_mangadex_ui")
    local rec = Src.chapterRecord(chs[1], Store.manga[MANGA], nil, nil)
    rec.source_kind = "mangadex"   -- as the registry stamps it
    local w = fakeShelf()
    local tap, hold = UI.tagActions({ widget = w }, rec, "Fantasy")
    assert(tap and hold, "a tap, and a hold offering both searches")
    assert(tap() == true, "opened")
    local drill = w.opened[1].drill
    eq(drill.label, "Fantasy")
    local src = drill.list_source
    eq(src.list, "genre"); eq(src.tags[1], "cdc58593-87dd-415e-bbc0-2ec27bf404cc"); eq(src.kind, "mangadex")
    local url = A.mangaListUrl(src, {}, 0, 30)
    assert(url:find("includedTags%5B%5D=cdc58593", 1, true) and url:find("order%5BfollowedCount%5D=desc", 1, true), url)
    -- The title (a folder record) and its case of the name do as well.
    local title = Src.mangaRecord(Store.manga[MANGA])
    title.source_kind = "mangadex"
    assert(UI.tagActions({ widget = w }, title, "fantasy"), "the title's own pills")
    -- A tag with no id here (a title saved before tags carried every id)
    -- is still MangaDex's: the tag list is fetched for it (see below), not
    -- the library searched.
    assert(type(UI.tagActions({ widget = w }, rec, "Long Strip")) == "function", "offered")
    local old = Store.manga[MANGA].tag_ids
    Store.manga[MANGA].tag_ids = nil
    assert(type(UI.tagActions({ widget = w }, rec, "Fantasy")) == "function", "no ids: offered")
    Store.manga[MANGA].tag_ids = old
end)

-- A MangaDex book's tag opens MangaDex's list of it wherever the book is:
-- a remote record, a download on the Downloaded shelf, or a download as a
-- library shelf (and the top panel's current book) has it, a bare file.
-- Holding the tag offers both searches.
t.test("downloaded on the Downloaded shelf: a tag tap opens MangaDex's list", function()
    local chs = loaded()
    local UI = require("lib/bookshelf_mangadex_ui")
    settings.mangadex_volumes = false
    Src.download(chs[1].id, MANGA, {})
    settings.mangadex_volumes = nil
    local recs = Sources.fetch("mangadex", { kind = "mangadex", list = "downloaded" }, { manga = MANGA, downloaded = true }, 0, 20)
    local rec = recs and recs[1]
    assert(rec and rec.downloaded, "a downloaded record")
    local w = fakeShelf()
    local tap = UI.tagActions({ widget = w }, rec, "Fantasy")
    assert(tap and tap() == true, "the tap did not open MangaDex")
    eq(w.opened[1].drill.list_source.tags[1], "cdc58593-87dd-415e-bbc0-2ec27bf404cc")
end)

t.test("library shelf: a download's tag tap opens MangaDex; holding offers both", function()
    local chs = loaded()
    local UI = require("lib/bookshelf_mangadex_ui")
    Src.download(chs[1].id, MANGA, {})
    local path = Store.download(chs[1].id).path
    -- The book as a library shelf and the top panel have it: a file, no
    -- MangaDex fields, no source.
    local book = { filepath = path, genres = { "Fantasy" } }
    eq(UI.mangaIdOf(book), MANGA)
    local w = fakeShelf()
    local after, library = 0, 0
    local ctx = { widget = w, after = function() after = after + 1 end, library = function() library = library + 1 end }
    local tap, hold = UI.tagActions(ctx, book, "Fantasy")
    assert(tap and hold, "a tap and a hold")
    local n = #calls
    assert(tap() == true)
    eq(#w.opened, 1)
    eq(w.opened[1].drill.list_source.tags[1], "cdc58593-87dd-415e-bbc0-2ec27bf404cc")
    eq(#calls, n, "no request until the list is shown")
    hold()
    assert(last_dialog and last_dialog.title == "Fantasy", "asks first")
    press("Search library")
    eq(library, 1); eq(#w.opened, 1)
    hold()
    press("Search MangaDex")
    eq(#w.opened, 2); eq(after, 1, "the popup behind closes")
    -- Any other book: nothing offered.
    local t1, h1 = UI.tagActions({ widget = w }, { filepath = "/books/novel.epub", genres = { "Fantasy" } }, "Fantasy")
    assert(t1 == nil and h1 == nil, "not a MangaDex download")
end)

t.test("a download's tag name finds its id from the cached title, then the tag list", function()
    local chs = loaded()
    local UI = require("lib/bookshelf_mangadex_ui")
    Src.download(chs[1].id, MANGA, {})
    local book = { filepath = Store.download(chs[1].id).path, genres = { "Fantasy" } }
    -- Found again from its file: a title record with no tag ids; the cached
    -- title has them.
    local full = Store.manga[MANGA]
    Store.dl_manga[MANGA] = { id = MANGA, title = full.title }
    local src = UI.tagSource(book, "Fantasy")
    eq(src and src.tags[1], "cdc58593-87dd-415e-bbc0-2ec27bf404cc")
    -- Neither has them: the genre picker's tag list.
    Store.manga[MANGA] = nil
    Store.dl_manga[MANGA] = { id = MANGA, title = full.title }
    eq(UI.tagSource(book, "Fantasy"), nil, "an id from nowhere")
    Store._mkdirs(Store.cacheDir())
    require("lib/bookshelf_mangadex_serial").writeFile(Store.cacheDir() .. "/tags.lua",
        { v = Src.TAGS_V, list = { { id = "cdc58593-87dd-415e-bbc0-2ec27bf404cc", name = "Fantasy", group = "genre" } } })
    Src._reset()
    src = UI.tagSource(book, "fantasy")
    eq(src and src.tags[1], "cdc58593-87dd-415e-bbc0-2ec27bf404cc")
    -- Not in the record nor the tag list kept: the list is fetched, then the
    -- tag opened (an older record kept genre and theme ids only, and the
    -- tag list is not kept until the picker is first opened: "Award
    -- Winning" in the top panel searched the library). Still nowhere after
    -- that: the library's own search, as before.
    local loads, lib = 0, 0
    local real_load = Src.loadTags
    Src.loadTags = function(cb) loads = loads + 1; cb({
        { id = "cdc58593-87dd-415e-bbc0-2ec27bf404cc", name = "Fantasy", group = "genre" },
        { id = "0234a31e-a729-4e28-9d6a-3f87c4966b9e", name = "Award Winning", group = "format" } }) end
    local w = fakeShelf()
    local ctx = { widget = w, library = function() lib = lib + 1 end }
    local t3 = UI.tagActions(ctx, book, "Award Winning")
    assert(t3, "a MangaDex book's tag is offered")
    assert(t3() == true, "taken")
    eq(loads, 1)
    eq(w.opened[1] and w.opened[1].drill.list_source.tags[1], "0234a31e-a729-4e28-9d6a-3f87c4966b9e")
    local t4 = UI.tagActions(ctx, book, "Nowhere At All")
    t4()
    eq(lib, 1, "unknown everywhere: the library's search")
    Src.loadTags = real_load
end)

t.test("an author pill on a MangaDex book opens MangaDex's list of their titles", function()
    local chs = loaded()
    local UI = require("lib/bookshelf_mangadex_ui")
    local rec = Src.chapterRecord(chs[1], Store.manga[MANGA], nil, nil)
    rec.source_kind = "mangadex"
    local saved = Store.manga[MANGA].people
    Store.manga[MANGA].people = { { id = "11111111-2222-4333-8444-555555555555", name = "Nagano" } }
    local w = fakeShelf()
    local tap = UI.authorAction({ widget = w }, rec, "Nagano")
    assert(tap, "offered")
    assert(tap() == true)
    local src = w.opened[1].drill.list_source
    eq(src.list, "author"); eq(src.author, "11111111-2222-4333-8444-555555555555"); eq(src.author_name, "Nagano")
    eq(UI.authorAction({ widget = w }, rec, "Someone Else"), nil, "not one of the title's people")
    eq(UI.authorAction({ widget = w }, { filepath = "/books/x.epub" }, "Nagano"), nil, "not a MangaDex book")
    Store.manga[MANGA].people = saved
end)

t.test("detail: a MangaDex book in Bookshelf's own popup, with MangaDex's actions", function()
    local chs = loaded()
    local UI = require("lib/bookshelf_mangadex_ui")
    local rec = Src.chapterRecord(chs[1], Store.manga[MANGA], nil, nil)
    local m = UI.detail(rec, { widget = fakeShelf() })
    assert(m, "a model")
    eq(m.actions_label, "MangaDex")
    -- The long-labelled ones are a row of buttons, not cards.
    eq(m.buttons[1].text, "Download and open")
    eq(m.buttons[2].text, "Download in the background")
    local ids = {}
    for _i, a in ipairs(m.actions) do ids[#ids + 1] = a.id end
    local joined = table.concat(ids, ",")
    assert(not joined:find("download", 1, true) and not joined:find("read", 1, true), joined)
    assert(joined:find("like", 1, true), "More like this: " .. joined)
    eq(m.facts[#m.facts], "From MangaDex (mangadex.org).")
    eq(UI.detail({ filepath = "/books/x.epub" }), nil, "not a MangaDex book")
    -- Its reading status: not on the device, so finished or not.
    eq(m.status.path, nil)
    eq(m.status.finished, false)
    m.status.on_pick("complete")
    eq(Store.finishedHere(chs[1].id), true)
    eq(UI.detail(rec, { widget = fakeShelf() }).status.finished, true)
    m.status.on_pick("new")
    eq(Store.finishedHere(chs[1].id) and true or false, false)
    -- signed in: the title's own too, and Finished goes to MangaDex as well
    signIn()
    local marked
    local real = Src.markRead
    Src.markRead = function(mid, list, read) marked = { mid, #list, read } end
    m = UI.detail(rec, { widget = fakeShelf() })
    ids = {}
    for _i, a in ipairs(m.actions) do ids[#ids + 1] = a.id end
    joined = table.concat(ids, ",")
    assert(joined:find("status", 1, true) and joined:find("follow", 1, true), joined)
    m.status.on_pick("complete")
    assert(marked and marked[2] == 1 and marked[3] == true, "MangaDex told")
    Src.markRead = real
    m.status.on_pick("new")
    signOut()
end)

t.test("localDetail: a download keeps MangaDex's actions beside the Edit tab", function()
    local chs = loaded()
    local UI = require("lib/bookshelf_mangadex_ui")
    eq(UI.localDetail({ filepath = "/books/x.epub" }, { widget = fakeShelf() }), nil, "not a download")
    eq(UI.localDetail({ filepath = Src.PREFIX .. "x" }, { widget = fakeShelf() }), nil, "a remote record")
    local real_dl, real_vol = Store.downloadByPath, Store.volumeByPath
    Store.volumeByPath = function() return nil end
    Store.downloadByPath = function(path)
        if path == "/Manga/T/c1.cbz" then return chs[1].id, { manga_id = MANGA, path = path } end
    end
    local ok, err = pcall(function()
        local m = UI.localDetail({ filepath = "/Manga/T/c1.cbz", title = "Ch. 1" }, { widget = fakeShelf() })
        assert(m, "a model")
        eq(m.actions_label, "MangaDex")
        assert(#m.actions > 0)
        -- Status, Read and Delete are the Edit tab's and the footer's.
        eq(m.status, nil); eq(m.buttons, nil); eq(m.open, nil)
    end)
    Store.downloadByPath, Store.volumeByPath = real_dl, real_vol
    assert(ok, err)
end)

t.test("More like this keeps to genres and themes, whatever else a title is tagged", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    local src = UI.similarSource({ id = "x", title = "T", tag_ids = {
        { id = "f", name = "Full Color", group = "format" },
        { id = "g", name = "Action", group = "genre" },
        { id = "c", name = "Gore", group = "content" },
        { id = "t", name = "Magic", group = "theme" },
    } })
    eq(table.concat(src.tags, ","), "g,t")
end)

-- The series pill on a MangaDex book only repeats the title (which now
-- carries the manga's name) and crowds out the tags: the top panel leaves it
-- out. Any other book keeps it.
t.test("the top panel leaves the series pill off MangaDex books", function()
    local chs = loaded()
    local UI = require("lib/bookshelf_mangadex_ui")
    local rec = Src.chapterRecord(chs[1], Store.manga[MANGA], nil, nil)
    eq(UI.hideSeriesPill(rec), true)
    Src.download(chs[1].id, MANGA, {})
    eq(UI.hideSeriesPill({ filepath = Store.download(chs[1].id).path }), true)
    eq(UI.hideSeriesPill({ filepath = "/books/novel.epub", series_name = "Dune" }), false)
end)

t.test("part-way titles: a reading status exempts one from hiding", function()
    reset()
    signIn()
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    local engaged = Src._engagedSet()
    eq(engaged({ id = id }, nil), false, "nothing known: not engaged")
    Src._setStatusesForTest({ [id] = "reading" })
    eq(Src._engagedSet()({ id = id }, nil), true, "a reading status exempts")
    eq(Src._engagedSet()({ id = "other" }, nil), false, "only that title")
    Src._setStatusesForTest(nil)
    eq(Src._engagedSet()({ id = id }, nil), false, "gone with the status")
    local p = { chapters = { { id = "c1" }, { id = "c2" } } }
    eq(Src._engagedSet()({ id = id }, p), false, "nothing of it finished here")
    Store.setFinishedHere("c2", true)
    eq(Src._engagedSet()({ id = id }, p), true, "a chapter finished here exempts")
    signOut()
end)

-- ── The downloaded mark ───────────────────────────────────────────────────
t.test("downloaded mark: on a downloaded chapter, volume or title, and nothing else", function()
    local chs = loaded()
    local manga = Store.manga[MANGA]
    -- Nothing on the device: no mark anywhere.
    assert(not Src.chapterRecord(chs[1], manga, nil, nil).downloaded, "remote chapter")
    assert(not Src.mangaRecord(manga).downloaded, "title with nothing downloaded")
    local vol = chs[1].volume
    if vol then
        assert(not Src.volumeRecord(manga, { volume = vol, chapters = { chs[1] } }, nil, nil).downloaded, "remote volume")
    end
    Src.download(chs[1].id, MANGA, {})
    assert(Src.chapterRecord(chs[1], manga, nil, nil).downloaded, "downloaded chapter")
    assert(not Src.chapterRecord(chs[2], manga, nil, nil).downloaded, "its neighbour is not")
    assert(Src.mangaRecord(manga).downloaded, "the title: something of it is on the device")
    -- Another title on the same shelf is not.
    local other
    for id, m in pairs(Store.manga) do if id ~= MANGA then other = m break end end
    assert(other and not Src.mangaRecord(other).downloaded, "another title")
    -- Gone again: the mark goes with it.
    Src.deleteDownload(chs[1].id)
    assert(not Src.mangaRecord(manga).downloaded, "title after the delete")
    -- A whole volume on the device marks the volume and the title.
    if vol then
        Store.addVolume(manga, vol, TMP .. "/home/v.cbz", { title = "v", pages = 3, ranges = { { id = chs[1].id, start = 1 } } })
        assert(Src.volumeRecord(manga, { volume = vol, chapters = { chs[1] } }, nil, nil).downloaded, "downloaded volume")
        assert(Src.mangaRecord(manga).downloaded, "title with a volume on the device")
    end
end)

-- ── Part-way titles the reader has engaged with ───────────────────────────
-- So I'm a Spider, So What? (device, 2026-11-29): opened from Popular with no
-- probe yet, its probe went stale, the next shelf view probed it, found its
-- first English chapter is 74.1, and "Hide titles that start part-way" took
-- it off the shelf. That rule is for discovery: a title the reader opened,
-- follows, gave a status, downloaded from or read stays.
t.test("part-way rule: an opened title stays listed; a never-opened one is hidden", function()
    reset()
    local other
    for _i, m in ipairs((A.mangaList(fixture("manga_list_popular"), "en"))) do
        if m.id ~= MANGA then other = m.id break end
    end
    assert(other, "a second title")
    local feed = { { nil, "74.1" }, { nil, "75" }, { nil, "76" } }
    local r1 = withFeed(MANGA, feed)
    local r2 = withFeed(other, feed)
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)   -- opened before any probe
    for _i = 1, 3 do Src.fetch(POPULAR, nil, 0, 12) end   -- probes land
    local recs = Src.fetch(POPULAR, nil, 0, 12)
    eq(Store.probeOf(MANGA).first, 74.1, "the Spider's probe")
    eq(Store.probeOf(other).first, 74.1, "the other's probe")
    assert(onShelf(recs, MANGA), "opened: still listed")
    assert(not onShelf(recs, other), "never opened: hidden as part-way")
    r2(); r1()
end)

t.test("part-way rule: a download, reading here or a follow also exempts", function()
    reset()
    local ids = {}
    -- The fixture's three titles.
    for _i, m in ipairs((A.mangaList(fixture("manga_list_popular"), "en"))) do ids[#ids + 1] = m.id end
    assert(#ids == 3)
    local feed = { { nil, "74.1" }, { nil, "75" } }
    local restores = {}
    for i = 1, 3 do restores[i] = withFeed(ids[i], feed) end
    for _i = 1, 3 do Src.fetch(POPULAR, nil, 0, 12) end
    local recs = Src.fetch(POPULAR, nil, 0, 12)
    for i = 1, 3 do assert(not onShelf(recs, ids[i]), "hidden before " .. i) end
    -- A download of it on the device.
    Store.addDownload({ id = "dddddddd-0000-4000-8000-000000000001", chapter = "74.1" },
        Store.manga[ids[1]], TMP .. "/home/x.cbz")
    -- Read here: a chapter finished and queued to go up as read.
    Store.queueRead("00000000-0000-4000-8000-000000000001", ids[2], true)
    -- Followed (on the reader's Followed list).
    Store.putLevel("follows|x", { items = { Store.manga[ids[3]] }, total = 1, complete = true })
    Store.bump()
    recs = Src.fetch(POPULAR, nil, 0, 12)
    assert(onShelf(recs, ids[1]), "downloaded: listed")
    assert(onShelf(recs, ids[2]), "read here: listed")
    assert(onShelf(recs, ids[3]), "followed: listed")
    for i = 3, 1, -1 do restores[i]() end
end)

t.test("downloaded mark: off on the Downloaded shelf, where everything is on the device", function()
    local chs = loaded()
    Src.download(chs[1].id, MANGA, {})
    local DL = { kind = "mangadex", list = "downloaded" }
    local titles = Src.fetch(DL, nil, 0, 12)
    assert(#titles == 1 and titles[1].downloaded and titles[1].downloaded_mark_off, "the title: no mark here")
    for _i, b in ipairs(titles[1].books or {}) do assert(b.downloaded_mark_off, "its books: no mark here") end
    local inside = Src.fetch(DL, titles[1].drill, 0, 50)
    assert(#inside > 0)
    for _i, b in ipairs(inside) do assert(b.downloaded and b.downloaded_mark_off, "inside it: no mark") end
    -- On Popular the same title and chapter keep it (chapters as books: the
    -- fixture's one volume would make the title that one book).
    local saved = settings.mangadex_volumes
    settings.mangadex_volumes = false
    Store.bump()
    local pop = onShelf(Src.fetch(POPULAR, nil, 0, 12), MANGA)
    settings.mangadex_volumes = saved
    Store.bump()
    assert(pop and pop.downloaded and not pop.downloaded_mark_off, "title on Popular")
    local rec = Src.chapterRecord(chs[1], Store.manga[MANGA], nil, nil)
    assert(rec.downloaded and not rec.downloaded_mark_off, "the downloaded chapter as any other shelf builds it")
end)


-- ── For the MangaDex modules ──────────────────────────────────────────────


t.test("ratingOk is exported and follows the setting", function()
    reset()
    local rec = { id = "x", rating = "suggestive" }
    settings.mangadex_rating = "safe"
    eq(Src.ratingOk(rec), false)
    settings.mangadex_rating = "suggestive"
    eq(Src.ratingOk(rec), true)
    eq(Src.ratingOk({ id = "y" }), true)
    -- A parent's lock wins over the reader's setting.
    local Txt = require("lib/bookshelf_mangadex_txt")
    local real = Txt.get
    Txt.get = function() return { content = "safe" } end
    eq(Src.ratingOk(rec), false)
    Txt.get = real
end)

local function statusesApi(map)
    local real = Net.api
    Net.api = function(url, o)
        if url:find("/manga/status", 1, true) then return { result = "ok", statuses = map } end
        return real(url, o)
    end
    return function() Net.api = real end
end

t.test("statuses survive a restart, for the card only", function()
    reset()
    signIn()
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    local restore = statusesApi({ [id] = "reading" })
    Src.requestStatuses(true)
    restore()
    eq(Src.statusOf(id), "reading")
    Src._reset(); Store._reset()
    Src._setOnline(true)
    local map, at = Src.statuses()
    assert(map and map[id] == "reading", "read back from disk")
    assert(at and Src.statusesAt() == at, "with its time")
    -- The shelves' read state is this session's fetch only (controller
    -- ruling): a title Completed on MangaDex does not read as read offline.
    eq(Src.statusOf(id), nil)
    signOut()
end)

local IDA, IDB = "00000000-0000-4000-8000-0000000000aa", "00000000-0000-4000-8000-0000000000bb"
t.test("requestStatuses calls back", function()
    reset()
    signIn()
    local restore = statusesApi({ [IDA] = "completed", [IDB] = "reading" })
    local got, gerr = "unset", nil
    Src.requestStatuses(true, function(map, err) got, gerr = map, err end)
    restore()
    assert(type(got) == "table" and got[IDA] == "completed" and got[IDB] == "reading", "the map")
    eq(gerr, nil)
    -- Fresh and not forced: answered from memory, no request.
    local n = #calls
    got = nil
    Src.requestStatuses(false, function(map) got = map end)
    assert(got and got[IDA] == "completed"); eq(#calls, n)
    -- Signed out: told why.
    signOut()
    local err
    Src.requestStatuses(true, function(map, e) got, err = map, e end)
    eq(got, nil); eq(err, "auth")
end)

t.test("sign-out drops New for you and statuses", function()
    reset()
    signIn()
    local restore = statusesApi({ [IDA] = "reading" })
    Src.requestStatuses(true)
    restore()
    eq(Src.statusOf(IDA), "reading")
    local key = Src.levelKey({ list = "updates" })
    Store.putLevel(key, { items = { { id = "m1", title = "T", new_chapters = 2 } }, total = 1, complete = true })
    assert(Store.level(key), "held")
    assert(Store.exists(Store.cacheDir() .. "/statuses.lua"), "statuses on disk")
    signOut()
    Src.dropOwnLists()
    eq(Store.level(key), nil)
    assert(not Store.exists(Store.cacheDir() .. "/statuses.lua"), "statuses file gone")
    eq(Src.statusOf(IDA), nil)
    eq(Src.statuses(), nil)
    -- Not held in memory (read from disk later): still dropped.
    Store.putLevel(key, { items = { { id = "m1", title = "T", new_chapters = 2 } }, total = 1, complete = true })
    Store._reset()
    Src.dropOwnLists()
    eq(Store.level(key), nil)
end)

-- Src.changed() at once (its scheduleIn a no-op otherwise), for fn.
local function changesAtOnce(fn)
    local UI = package.loaded["ui/uimanager"]
    local real = UI.scheduleIn
    UI.scheduleIn = function(_s, _d, f) f() end
    local ok, err = pcall(fn)
    UI.scheduleIn = real
    if not ok then error(err, 0) end
end

-- A long list loading page by page: background answers (later pages, a
-- list's covers, probes) redraw once the loading settles, or every
-- CHANGED_HOLD_S while it goes on, not once each (a PW5 rebuilt the shelf
-- for seconds at a time, back to back).
local function heldRedraws(fn)
    local UI = package.loaded["ui/uimanager"]
    local Sources = require("lib/bookshelf_sources")
    local real_sched, real_pending, real_time = UI.scheduleIn, Jobs.pending, os.time
    local timers, clock, loading, redraws = {}, 1000, true, 0
    UI.scheduleIn = function(_s, d, f) timers[#timers + 1] = { at = clock + d, f = f } end
    Jobs.pending = function() return loading and 1 or 0 end
    os.time = function() return math.floor(clock) end
    local function onChanged() redraws = redraws + 1 end
    Sources.onChanged("held_test", onChanged)
    Src._resetChanged()
    local function advance(s)
        clock = clock + s
        local due = true
        while due do
            due = false
            for i, tm in ipairs(timers) do
                if tm.at <= clock then table.remove(timers, i); tm.f(); due = true; break end
            end
        end
    end
    local ok, err = pcall(fn, {
        advance = advance,
        setLoading = function(v) loading = v end,
        redraws = function() return redraws end,
    })
    UI.scheduleIn, Jobs.pending, os.time = real_sched, real_pending, real_time
    Sources.offChanged("held_test", onChanged)
    Src._resetChanged()
    if not ok then error(err, 0) end
end

t.test("background answers wait while the shelf is still loading", function()
    heldRedraws(function(h)
        Src.changed(true)
        h.advance(1)
        eq(h.redraws(), 0, "redrew while more was coming")
        Src.changed(true)
        h.advance(1)
        eq(h.redraws(), 0)
        h.setLoading(false)
        h.advance(1)
        eq(h.redraws(), 1, "no redraw once the loading settled")
    end)
end)

t.test("a long load still redraws every few seconds", function()
    heldRedraws(function(h)
        Src.changed(true)
        h.advance(Src.CHANGED_HOLD_S + 1)
        eq(h.redraws(), 1, "the held redraw never came")
    end)
end)

t.test("an answer the reader is waiting on redraws at once, taking held ones with it", function()
    heldRedraws(function(h)
        Src.changed(true)
        h.advance(1)
        eq(h.redraws(), 0)
        Src.changed()
        h.advance(1)
        eq(h.redraws(), 1)
    end)
end)

t.test("nothing loading: a background answer redraws as before", function()
    heldRedraws(function(h)
        h.setLoading(false)
        Src.changed(true)
        h.advance(Src.CHANGED_DELAY_S)
        eq(h.redraws(), 1)
    end)
end)

t.test("sign-out redraws a watched card", function()
    reset()
    signIn()
    local Shared = require("lib/bookshelf_mangadex_modules")
    Shared._reset()
    local key = Src.levelKey({ list = "updates" })
    Store.putLevel(key, { items = { { id = "m1", title = "T", new_chapters = 2 } }, total = 1, complete = true })
    local Account = require("lib/bookshelf_mangadex_account")
    local redraws = 0
    -- Held here: the watch list keys refreshes weakly, and a garbage
    -- collection before the sign-out took an unheld one (one run in ~15).
    local refresh = function() redraws = redraws + 1 end
    Shared.watch(refresh, function()
        return tostring(Account.signedIn()) .. (Store.level(key) and "held" or "none")
    end)
    changesAtOnce(function()
        signOut()
        Src.dropOwnLists()
    end)
    eq(redraws, 1)
    assert(refresh)
    Shared._reset()
end)

-- Levels of each account list, held, and the statuses (memory and disk).
local function ownLevels()
    local keys = {
        updates = Src.levelKey({ list = "updates" }),
        follows = Src.levelKey({ list = "follows" }),
        status = Src.levelKey({ list = "status", status = "reading" }),
    }
    for _k, key in pairs(keys) do
        Store.putLevel(key, { items = { { id = "m1", title = "T" } }, total = 1, complete = true })
    end
    local restore = statusesApi({ [IDA] = "reading" })
    Src.requestStatuses(true)
    restore()
    return keys
end

t.test("a status change drops the status shelves and the statuses only", function()
    reset()
    signIn()
    local keys = ownLevels()
    Src.dropStatusLists()
    assert(Store.level(keys.updates), "New for you kept")
    assert(Store.level(keys.follows), "Followed kept")
    eq(Store.level(keys.status), nil)
    eq(Src.statusOf(IDA), nil)
    assert(not Store.exists(Store.cacheDir() .. "/statuses.lua"), "statuses file gone")
    -- Not held in memory (read from disk later): still dropped.
    Store.putLevel(keys.status, { items = {}, total = 0, complete = true })
    Store._reset()
    Src.dropStatusLists()
    eq(Store.level(keys.status), nil)
    signOut()
end)

t.test("a follow change drops Followed and New for you, the statuses stay", function()
    reset()
    signIn()
    local keys = ownLevels()
    Src.dropFollowLists()
    eq(Store.level(keys.updates), nil)
    eq(Store.level(keys.follows), nil)
    assert(Store.level(keys.status), "status shelf kept")
    eq(Src.statusOf(IDA), "reading")
    assert(Store.exists(Store.cacheDir() .. "/statuses.lua"), "statuses file kept")
    signOut()
end)

t.test("each drop redraws the cards", function()
    reset()
    signIn()
    local fired = 0
    local function count() fired = fired + 1 end
    Sources.onChanged("test_drops", count)
    changesAtOnce(function()
        Src.dropStatusLists()
        Src.dropFollowLists()
        Src.dropOwnLists()
    end)
    Sources.offChanged("test_drops", count)
    eq(fired, 3)
    signOut()
end)

-- The details dialog: a status change drops the status lists, a follow
-- change the follow lists, neither the whole account's.
t.test("details actions drop only what they change", function()
    local f = assert(io.open("lib/bookshelf_mangadex_ui.lua"))
    local src = f:read("*a")
    f:close()
    local follow = src:match('Src%.authTask%("follow".-end%)')
    assert(follow and follow:find("Src.dropFollowLists()", 1, true), "follow drops follow lists")
    assert(not follow:find("dropOwnLists", 1, true), "follow keeps the rest")
    local n = 0
    for block in src:gmatch('Src%.authTask%("set_status".-end%)') do
        n = n + 1
        assert(block:find("Src.dropStatusLists()", 1, true), "status drops status lists")
        assert(not block:find("dropOwnLists", 1, true), "status keeps the rest")
    end
    eq(n, 2)
end)

-- One item of the popular fixture, with the total it says.
local function oneItem(idx, total)
    local f = fixture("manga_list_popular")
    return { result = "ok", data = { f.data[idx] }, total = total or 49539, limit = 1, offset = 0 }
end
local function randomApi(seq)
    local real, n, offsets = Net.api, 0, {}
    Net.api = function(url, o)
        if url:find("followedCount", 1, true) and url:find("limit=1&", 1, true) then
            n = n + 1
            offsets[#offsets + 1] = tonumber(url:match("offset=(%d+)"))
            return oneItem(seq[math.min(n, #seq)])
        end
        return real(url, o)
    end
    return function() Net.api = real end, function() return n end, offsets
end

t.test("requestRandom does not touch the Popular level", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local key = Src.levelKey(POPULAR)
    local before = {}
    for i, r in ipairs(Store.level(key).items) do before[i] = r.id end
    local f = fixture("manga_list_popular")
    local want = f.data[3].id
    Store.manga[want] = nil
    fetched = {}
    local restore = randomApi({ 3 })
    local got
    Src.requestRandom(function(rec) got = rec end)
    restore()
    assert(got and got.id == want, "cb got the record")
    assert(Store.manga[want], "kept with the titles")
    local after = Store.level(key).items
    eq(#after, #before)
    for i, r in ipairs(after) do eq(r.id, before[i]) end
    local cover = false
    for _i, u in ipairs(fetched) do if u:find(want, 1, true) then cover = true end end
    assert(cover or Store.coverIfHeld(got.id, got.cover_file), "its cover asked for")
end)

t.test("requestRandom respects rating and language", function()
    reset()
    settings.mangadex_lang = "fr"
    settings.mangadex_rating = "suggestive"
    local seen
    local real = Jobs.enqueue
    Jobs.enqueue = function(lane, task)
        if task.kind == "list" and not seen then seen = task.args end
        return real(lane, task)
    end
    local restore = randomApi({ 1 })
    Src.requestRandom(function() end)
    restore()
    Jobs.enqueue = real
    assert(seen, "a list job")
    local o = Src.opts()
    eq(seen.lang, "fr"); eq(seen.rating, o.rating); eq(seen.no_long_strip, o.no_long_strip)
    eq(seen.limit, 1)
    assert(seen.offset >= 0 and seen.offset < 1000, tostring(seen.offset))
    eq(seen.source.list, "popular")
end)

t.test("requestRandom avoids a recent id once", function()
    reset()
    local restore, count = randomApi({ 1 })
    local first
    Src.requestRandom(function(rec) first = rec end)
    eq(count(), 1)
    -- The same title again: one re-roll, then it is taken.
    local second
    Src.requestRandom(function(rec) second = rec end)
    restore()
    eq(count(), 3)
    assert(second and second.id == first.id, "a second repeat is accepted")
end)

t.test("downloadBytes sums known sizes", function()
    reset()
    local m = { id = "m1", title = "T", authors = {} }
    os.execute("mkdir -p '" .. TMP .. "/home'")
    Store.addDownload({ id = "c1", chapter = "1" }, m, TMP .. "/home/a.cbz", 100)
    Store.addDownload({ id = "c2", chapter = "2" }, m, TMP .. "/home/b.cbz", 200)
    Store.addDownload({ id = "c3", chapter = "3" }, m, TMP .. "/home/c.cbz")
    local total, unknown = Store.downloadBytes()
    eq(total, 300); eq(unknown, 1)
    Store.addVolume(m, "1", TMP .. "/home/v1.cbz", { title = "Volume 1", pages = 3, bytes = 50 })
    total, unknown = Store.downloadBytes()
    eq(total, 350); eq(unknown, 1)
end)

t.test("holdManga counts only a new or changed record", function()
    reset()
    local g = Store.mg_gen
    Store.holdManga({ id = "h1", title = "T", status = "ongoing", rating = "safe" })
    eq(Store.mg_gen, g + 1)
    Store.holdManga({ id = "h1", title = "T", status = "ongoing", rating = "safe" })
    eq(Store.mg_gen, g + 1)
    Store.holdManga({ id = "h1", title = "T", status = "completed", rating = "safe" })
    eq(Store.mg_gen, g + 2)
end)

t.test("fillSizes stats a batch", function()
    reset()
    local m = { id = "m1", title = "T", authors = {} }
    os.execute("mkdir -p '" .. TMP .. "/home'")
    for i = 1, 3 do
        local p = TMP .. "/home/f" .. i .. ".cbz"
        local fh = assert(io.open(p, "wb")); fh:write(string.rep("x", 10 * i)); fh:close()
        Store.addDownload({ id = "f" .. i, chapter = tostring(i) }, m, p)
    end
    local total, unknown = Store.downloadBytes()
    eq(total, 0); eq(unknown, 3)
    eq(Store.fillSizes(2), 1)
    eq(Store.fillSizes(2), 0)
    total, unknown = Store.downloadBytes()
    eq(unknown, 0); eq(total, 60)
    -- Kept with the index.
    Store._reset()
    total, unknown = Store.downloadBytes()
    eq(unknown, 0); eq(total, 60)
end)

t.test("a download records its size", function()
    local chs = loaded()
    settings.mangadex_volumes = false
    assert(Src.download(chs[1].id, MANGA, {}))
    local d = Store.download(chs[1].id)
    assert(d and d.bytes == 2, "the written file's size: " .. tostring(d and d.bytes))
end)

t.test("queueing a download pokes the modules", function()
    local chs = loaded()
    local pokes = 0
    package.loaded["lib/bookshelf_mangadex_modules"] = { poke = function() pokes = pokes + 1 end }
    Src.download(chs[1].id, MANGA, {})
    package.loaded["lib/bookshelf_mangadex_modules"] = nil
    eq(pokes, 1)
end)


-- A statuses request still out when the account changes: its answer is the
-- old account's and must not come back (memory or disk).
local function holdStatuses()
    local held, real = {}, Jobs.enqueue
    Jobs.enqueue = function(lane, task)
        if task.kind == "statuses" then held[#held + 1] = task; return true end
        return real(lane, task)
    end
    return held, function() Jobs.enqueue = real end
end

t.test("a statuses answer from before a sign-out is let go", function()
    reset()
    signIn()
    local held, restore = holdStatuses()
    local got, gerr = "unset", nil
    Src.requestStatuses(true, function(map, err) got, gerr = map, err end)
    eq(#held, 1)
    signOut()
    Src.dropOwnLists()
    eq(got, nil); eq(gerr, "auth")
    held[1].on_done({ map = { [IDA] = "reading" } })
    restore()
    eq(Src.statusOf(IDA), nil)
    eq(Src.statuses(), nil)
    assert(not Store.exists(Store.cacheDir() .. "/statuses.lua"), "not written")
end)

t.test("a status change asks again; the older answer is let go", function()
    reset()
    signIn()
    local held, restore = holdStatuses()
    local got
    Src.requestStatuses(true, function(map) got = map end)
    Src.dropOwnLists()
    Src.requestStatuses(true)
    eq(#held, 2)
    assert(held[1].key ~= held[2].key, "the new one does not join the old")
    held[1].on_done({ map = { [IDA] = "reading" } })
    eq(Src.statusOf(IDA), nil)
    held[2].on_done({ map = { [IDA] = "completed" } })
    restore()
    eq(Src.statusOf(IDA), "completed")
    assert(got and got[IDA] == "completed", "the waiting card got the new answer")
    signOut()
end)

t.test("fillSizes counts an entry without a path as done", function()
    reset()
    local m = { id = "m1", title = "T", authors = {} }
    os.execute("mkdir -p '" .. TMP .. "/home'")
    Store.addDownload({ id = "p1", chapter = "1" }, m, TMP .. "/home/p1.cbz")
    Store.downloads.p1.path = nil
    eq(Store.fillSizes(5), 0)
    local _total, unknown = Store.downloadBytes()
    eq(unknown, 0)
end)

-- Switching MangaDex on the first time shows what it is and whose content
-- it is; Cancel leaves it off, and once accepted it never asks again.
t.test("first switch-on: a notice, Cancel leaves it off, asked once", function()
    reset()
    settings = {}
    local UI = require("lib/bookshelf_mangadex_ui")
    local boxes = {}
    local saved_box, saved_tabs = package.loaded["ui/widget/confirmbox"], package.loaded["lib/bookshelf_tab_model"]
    package.loaded["ui/widget/confirmbox"] = { new = function(_s, o) boxes[#boxes + 1] = o return o end }
    package.loaded["lib/bookshelf_tab_model"] = { load = function() return {} end }
    local function row()
        for _i, it in ipairs(UI.menuItems()) do
            if it.text == "MangaDex shelves" then return it end
        end
        error("no MangaDex shelves row")
    end
    row().callback()
    eq(#boxes, 1)
    eq(boxes[1].ok_text, "Turn on")
    assert(boxes[1].text:find("not affiliated with MangaDex", 1, true), boxes[1].text)
    assert(boxes[1].text:find("copyright", 1, true), "says whose responsibility it is")
    assert(not Src.enabled(), "not on before Turn on")
    -- Cancel: nothing called, still off, and asked again next time.
    row().callback()
    eq(#boxes, 2)
    assert(not Src.enabled() and not settings.mangadex_notice_seen)
    boxes[2].ok_callback()
    assert(Src.enabled(), "Turn on switches it on")
    eq(settings.mangadex_notice_seen, true)
    eq(#boxes, 3, "then the first-shelf offer, as before")
    row().callback()
    assert(not Src.enabled(), "off again")
    row().callback()
    assert(Src.enabled(), "on again without the notice")
    eq(#boxes, 4, "only the first-shelf offer")
    assert(boxes[4].ok_text ~= "Turn on")
    package.loaded["ui/widget/confirmbox"], package.loaded["lib/bookshelf_tab_model"] = saved_box, saved_tabs
end)

-- MangaDex asks apps to credit it and the scanlation groups: both show on
-- a chapter's and a volume's details, and the title's.
t.test("details credit MangaDex and the scanlation groups", function()
    reset()
    local UI = require("lib/bookshelf_mangadex_ui")
    local shown = {}
    local saved_tv = package.loaded["ui/widget/textviewer"]
    package.loaded["ui/widget/textviewer"] = { new = function(_s, o) shown[#shown + 1] = o return o end }
    local saved_find, saved_manga, saved_vol = Src.findChapter, Src.mangaOf, Src.volumeOf
    local ch = { id = "c1", chapter = "3", volume = "1", pages = 20, groups = { "Group A", "Group B" } }
    Src.findChapter = function() return ch end
    Src.mangaOf = function(id) return { id = id, title = "Some Title", authors = {} } end
    Src.volumeOf = function() return { chapters = { ch } } end
    UI.chapterDialog({ md_chapter = "c1", md_manga = "m1", title = "Some Title, Chapter 3" }, {})
    UI.volumeDialog({ md_manga = "m1", md_volume = "1", md_volume_book = true, title = "Some Title, Volume 1" }, {})
    UI.folderDialog({ md_manga = "m1", title = "Some Title" }, {})
    Src.findChapter, Src.mangaOf, Src.volumeOf = saved_find, saved_manga, saved_vol
    package.loaded["ui/widget/textviewer"] = saved_tv
    eq(#shown, 3)
    for i = 1, 2 do
        assert(shown[i].text:find("Translated by Group A, Group B", 1, true), shown[i].text)
    end
    for i = 1, 3 do
        assert(shown[i].text:find("From MangaDex (mangadex.org)", 1, true), shown[i].text)
    end
end)

-- MangaDex refuses offset + limit past 10000: the last page is cut to fit,
-- and past it the list just ends, with nothing asked.
t.test("catalogue paging stops at MangaDex's 10000 window", function()
    reset()
    local asked = {}
    local real = Net.api
    Net.api = function(url) asked[#asked + 1] = url return { result = "ok", data = {}, total = 50000 } end
    local res = Work.list({ source = { list = "popular" }, offset = 9990, limit = 30 })
    eq(#asked, 1)
    assert(asked[1]:find("limit=10&", 1, true) and asked[1]:find("offset=9990", 1, true), asked[1])
    eq(res.total, A.WINDOW)
    local res2 = Work.list({ source = { list = "popular" }, offset = 10000, limit = 30 })
    eq(#asked, 1, "nothing asked past the window")
    eq(#res2.items, 0)
    Net.api = real
end)

-- A swipe-down answers at once: a notice up while it works, closed at the
-- end, and gone on its own if Wi-Fi was declined and nothing ever calls back.
local function noticeSpy()
    local shown, closed = {}, 0
    local real = { UI.show, UI.close, package.loaded["ui/widget/infomessage"] }
    package.loaded["ui/widget/infomessage"] = { new = function(_s, o) return { text = o.text } end }
    UI.show = function(_s, w) shown[#shown + 1] = w.text end
    UI.close = function() closed = closed + 1 end
    return shown, function() return closed end, function()
        UI.show, UI.close, package.loaded["ui/widget/infomessage"] = real[1], real[2], real[3]
    end
end
local DOWNLOADED = { kind = "mangadex", list = "downloaded" }

t.test("refreshing a list shows a notice and closes it when done", function()
    reset()
    local shown, closed, undo = noticeSpy()
    local done = 0
    Src.refresh(POPULAR, nil, function() done = done + 1 end)
    undo()
    eq(done, 1)
    eq(#shown, 1)
    eq(shown[1], "Checking MangaDex\xE2\x80\xA6")
    eq(closed(), 1)
end)

t.test("a refresh whose Wi-Fi was declined drops its notice after a timeout", function()
    reset()
    package.loaded["ui/network/manager"] = { runWhenOnline = function() end }
    local shown, closed, undo = noticeSpy()
    local restore = queueUI()
    local done = 0
    Src.refresh(POPULAR, nil, function() done = done + 1 end)
    eq(#shown, 1)
    eq(closed(), 0, "still up while waiting")
    assert(#ui_queue >= 1, "a timeout is set")
    drain()
    restore(); undo()
    package.loaded["ui/network/manager"] = nil
    eq(closed(), 1)
    eq(done, 0, "nothing came back")
end)

-- Two downloads as an older version left them: unmarked, a bare title.
local function oldDownloads()
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    settings.mangadex_volumes = false
    local chs = Store.chaptersOf(MANGA).chapters
    assert(Src.download(chs[1].id, MANGA, {}))
    local p = Store.download(chs[1].id).path
    custom_meta[p].custom_props.title = Src.chapterLabel(chs[1])
    Store.flush()
    unmark("download", chs[1].id)
    Store._reset()
    assert(Store.download(chs[1].id), "the store loads")
    settings.mangadex_volumes = nil
    return p, chs[1]
end

t.test("refreshing the Downloaded shelf runs the local upkeep now, with no network", function()
    reset()
    local p, ch = oldDownloads()
    local shown, closed, undo = noticeSpy()
    local restore = queueUI()
    calls, fetched = {}, {}
    local done = 0
    Src.refresh(DOWNLOADED, nil, function() done = done + 1 end)
    eq(#shown, 1)
    eq(shown[1], "Refreshing downloads\xE2\x80\xA6")
    drain()
    restore(); undo()
    eq(done, 1)
    eq(closed(), 1)
    eq(#calls, 0, "no network")
    eq(#fetched, 0)
    eq(Store.download(ch.id).meta_v, Src.META_V)
    eq(custom_meta[p].custom_props.title, "Solo Leveling, " .. Src.chapterLabel(ch))
end)

t.test("a title opened from the Downloaded shelf is brought up to date, and re-asked when online", function()
    reset()
    local p, ch = oldDownloads()
    local shown, closed, undo = noticeSpy()
    local restore = queueUI()
    Src._setOnline(false)
    calls = {}
    local done = 0
    Src.refresh(DOWNLOADED, { manga = MANGA, downloaded = true }, function() done = done + 1 end)
    drain()
    eq(done, 1)
    eq(#calls, 0, "offline: no network")
    eq(Store.download(ch.id).meta_v, Src.META_V)
    eq(custom_meta[p].custom_props.title, "Solo Leveling, " .. Src.chapterLabel(ch))
    Src._setOnline(true)
    Src.refresh(DOWNLOADED, { manga = MANGA, downloaded = true }, function() done = done + 1 end)
    drain()
    restore(); undo()
    eq(done, 2)
    assert(#calls > 0, "online: the chapters were asked for again")
    eq(closed(), 2)
end)

t.test("a download the reader waits on has its bar, not the status line too", function()
    reset()
    settings.mangadex_volumes = false
    Src.fetch(POPULAR, nil, 0, 12)
    local id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"
    Src.fetch(POPULAR, { manga = id }, 0, 500)
    local recs = Src.fetch(POPULAR, { manga = id }, 0, 500)
    local book
    for _i, r in ipairs(recs) do
        if not r.is_folder then book = r break end
        if r.books then book = r.books[1] break end
    end
    local P = package.loaded["lib/bookshelf_scan_progress"]
    local real, begun = P.begin, 0
    P.begin = function() begun = begun + 1 return {} end
    local opened
    Src.open(book, { open = function(p) opened = p end })
    press("Download and open")
    assert(opened, "opened")
    eq(begun, 0)
    P.begin = real
end)

-- ── MDLists ───────────────────────────────────────────────────────────────

t.test("an MDList is asked for signed in when the reader is (private lists)", function()
    reset()
    local LID = "58803a47-5eca-4fc8-8935-b9924a3f18ba"
    local real = Net.api
    local tokens = {}
    Net.api = function(url, o)
        if url:find("/list/" .. LID, 1, true) then
            tokens[#tokens + 1] = (o and o.token) or false
            return { result = "ok", data = { id = LID, type = "custom_list",
                attributes = { name = "Shelf picks" }, relationships = {} } }
        end
        return real(url, o)
    end
    local src = { kind = "mangadex", list = "mdlist", list_id = LID }
    local name
    Src.requestList(src, 0, 30, function(res) name = res and res.name end)
    eq(tokens[1], false)                 -- signed out: a public list still loads
    eq(name, "Shelf picks")
    signIn()
    Src.requestList(src, 0, 30)
    eq(tokens[2], "A")
    signOut()
    Net.api = real
end)

t.test("an MDList shelf is named after the list", function()
    local UI = require("lib/bookshelf_mangadex_ui")
    eq(UI.listName({ list = "mdlist", list_id = "x", list_name = "Shelf picks" }), "Shelf picks")
    eq(UI.listName({ list = "mdlist", list_id = "x" }), "MangaDex list")
end)

t.test("Download and open: a second request for the same book starts nothing", function()
    -- A double tap stacked two dialogs; pressed in both, two waiters on one
    -- download each opened the book (PW5: "ReaderUI instance mismatch").
    local UI = require("lib/bookshelf_mangadex_ui")
    local real_dl, real_online = Src.downloadBook, Src.whenOnline
    local started, done_cbs = 0, {}
    Src.whenOnline = function(f) f() end
    Src.downloadBook = function(_b, opts) started = started + 1; done_cbs[#done_cbs + 1] = opts.on_done; return true end
    local ok, err = pcall(function()
        local book = { filepath = "mangadex://volume/x/1/book", md_manga = "x", md_volume_book = true, md_volume = "1", title = "T" }
        local opened = 0
        local function open() opened = opened + 1 end
        UI.downloadAndOpen(book, open)
        UI.downloadAndOpen(book, open)
        eq(started, 1, "the second request started a download")
        done_cbs[1]("/books/T Vol.01.cbz")
        eq(opened, 1)
        -- Finished: the book can be asked for again.
        UI.downloadAndOpen(book, open)
        eq(started, 2)
        done_cbs[2](nil, "cancelled")
    end)
    Src.downloadBook, Src.whenOnline = real_dl, real_online
    assert(ok, err)
end)

t.test("a title of one book stands as that book; any other stays a title", function()
    -- PW5: a one-volume title stood as one cover but opened like a folder.
    local only = Src._titleOrOnlyBook
    local book = { filepath = "mangadex://volume/x/1/book", md_volume_book = true }
    local rec = { is_folder = true, books = { book }, book_count = 1 }
    assert(only(rec) == book)
    rec = { is_folder = true, books = { book }, book_count = 3 }     -- capped members
    assert(only(rec) == rec)
    rec = { is_folder = true, books = { book }, book_count = 1, count_unknown = true }
    assert(only(rec) == rec, "a count not known yet")
    rec = { is_folder = true }
    assert(only(rec) == rec, "members not known")
    rec = { is_folder = true, books = { { is_folder = true } }, book_count = 1 }
    assert(only(rec) == rec, "a folder in it")
end)

t.test("Download and open: a tap asks; in the background, the book does not open itself", function()
    -- PW5: a tap outside the dialog closed it with no question; the download
    -- went on as if waited for, a second Download and open did nothing, and
    -- the book opened by itself a minute later.
    local UI = require("lib/bookshelf_mangadex_ui")
    local real_dl, real_online, real_bg = Src.downloadBook, Src.whenOnline, Src.toBackground
    local started, done_cbs = 0, {}
    Src.whenOnline = function(f) f() end
    Src.toBackground = function() end
    Src.downloadBook = function(_b, opts) started = started + 1; done_cbs[#done_cbs + 1] = opts.on_done; return true end
    local shown
    local saved_bar_show = package.loaded["ui/widget/progressbardialog"].show
    package.loaded["ui/widget/progressbardialog"].show = function(self) shown = self end
    local ok, err = pcall(function()
        local book = { filepath = "mangadex://volume/y/1/book", md_manga = "y", md_volume_book = true, md_volume = "1", title = "T" }
        local opened = 0
        UI.downloadAndOpen(book, function() opened = opened + 1 end)
        assert(shown and shown.onTapClose, "the dialog")
        last_dialog = nil
        shown:onTapClose()
        assert(last_dialog, "a tap asks first")
        press("Download in the background")
        done_cbs[1]("/books/T Vol.01.cbz")
        eq(opened, 0, "the book opened by itself")
        -- And it can be asked for again.
        UI.downloadAndOpen(book, function() opened = opened + 1 end)
        eq(started, 2)
        done_cbs[2]("/books/T Vol.01.cbz")
        eq(opened, 1)
    end)
    package.loaded["ui/widget/progressbardialog"].show = saved_bar_show
    Src.downloadBook, Src.whenOnline, Src.toBackground = real_dl, real_online, real_bg
    assert(ok, err)
end)

-- Cover in the downloaded file: the cover put first in a download, so it
-- outlives Reset book data (which takes the custom cover with it).
t.test("embedCoverUrl: the full-size cover, on until turned off", function()
    reset()
    Src.fetch(POPULAR, nil, 0, 12)
    local m = Store.manga[MANGA]
    settings.mangadex_embed_cover = false
    eq(Src.embedCoverUrl(m, nil), nil, "turned off")
    settings.mangadex_embed_cover = nil
    local url = Src.embedCoverUrl(m, nil)
    assert(url, "on by default")
    assert(url and url:find("/covers/" .. MANGA .. "/", 1, true), tostring(url))
    assert(not url:find("%.512%.jpg$") and not url:find("%.256%.jpg$"), "the original, not a thumbnail: " .. url)
    settings.mangadex_embed_cover = nil
end)

local function workerArgs(extra)
    local a = { manga = { id = "m-embed", title = "Embed" }, dir = TMP .. "/embed",
                file_name = "Embed.cbz", data_saver = true }
    for k, v in pairs(extra or {}) do a[k] = v end
    return a
end

t.test("a chapter never gets the cover page, the setting on or not", function()
    reset()
    settings.mangadex_embed_cover = true
    Src.fetch(POPULAR, nil, 0, 12)
    local src = io.open("lib/bookshelf_mangadex_source.lua"):read("*a")
    local body = src:match("\nfunction M%.download%(chapter_id, manga_id, opts%)\n(.-)\nend\n")
    assert(body and not body:find("cover_url", 1, true), "a chapter download asks for the cover")
    Work.download(workerArgs{ chapter = { id = "c-plain", pages = 3 } })
    assert(not zipped.files[1].name:find("cover", 1, true), zipped.files[1].name)
    settings.mangadex_embed_cover = nil
end)

t.test("a volume opens on its cover, and its chapters' pages start after it", function()
    reset()
    local res = assert(Work.download_volume(workerArgs{ volume = "1", title = "Volume 1",
        chapters = { { id = "v1", chapter = "1", pages = 2 }, { id = "v2", chapter = "2", pages = 2 } },
        cover_url = "https://uploads.mangadex.org/covers/m-embed/vol1.png" }))
    eq(zipped.files[1].name, "000_cover.png")
    eq(res.ranges[1].start, 2, "the first chapter starts after the cover")
    eq(res.ranges[2].start, res.ranges[1].last + 1)
    eq(res.ranges[2].last, #zipped.files)
    eq(res.pages, #zipped.files)
end)

t.test("a cover that will not come down leaves the volume as it was", function()
    reset()
    local real = Net.fetchFile
    Net.fetchFile = function(url, path, o)
        if url:find("/covers/", 1, true) then return false, { err = "x" } end
        return real(url, path, o)
    end
    local res = Work.download_volume(workerArgs{ volume = "9", title = "Volume 9",
        file_name = "Embed 9.cbz", chapters = { { id = "v9", chapter = "9", pages = 2 } },
        cover_url = "https://uploads.mangadex.org/covers/m-embed/vol9.png" })
    Net.fetchFile = real
    assert(res and res.path, "the download failed for its cover")
    assert(not zipped.files[1].name:find("cover", 1, true))
    eq(res.ranges[1].start, 1)
end)

-- Issue 642: a sign-in whose token MangaDex's API refused showed "Signed
-- in". The sign-in dialog, driven as a reader would, says MangaDex's
-- reason for a refusal, and "check your details" only when the details
-- were refused. The worker's answer is stood in for (its own tests are in
-- _test_mangadex_token_refused).
t.test("sign-in dialog: a refused token says MangaDex's reason, not 'check your details'", function()
    local function signInWith(err)
        reset()
        local Account = require("lib/bookshelf_mangadex_account")
        local real_details, real_signed, real_notify, real_login, real_dlg =
            Account.details, Account.signedIn, Src.notify, Work.login, package.loaded["ui/widget/multiinputdialog"]
        local shown = {}
        local ok, e = pcall(function()
            package.loaded["ui/widget/multiinputdialog"] = { new = function(_s, o)
                o.getFields = function() return { "personal-client-x", "secret", "name", "pw" } end
                o.onShowKeyboard = function()
                    for _i, row in ipairs(o.buttons) do
                        for _j, b in ipairs(row) do if b.text == "Sign in" then b.callback() end end
                    end
                end
                return o
            end }
            Account.details = function() return { client_id = "personal-client-x" } end
            Account.signedIn = function() return false end
            Src.notify = function(text) shown[#shown + 1] = text end
            Work.login = function() return nil, err end
            package.loaded["lib/bookshelf_mangadex_ui"] = nil
            local UI = require("lib/bookshelf_mangadex_ui")
            local pressed = false
            for _i, it in ipairs(UI.menuItems()) do
                if it.text_func and it.text_func() == "Sign in…" then it.callback(); pressed = true end
            end
            assert(pressed, "no Sign in… item")
        end)
        Account.details, Account.signedIn, Src.notify, Work.login = real_details, real_signed, real_notify, real_login
        package.loaded["ui/widget/multiinputdialog"] = real_dlg
        package.loaded["lib/bookshelf_mangadex_ui"] = nil
        assert(ok, e)
        return shown
    end
    local shown = signInWith("refused: Invalid token sub format")
    eq(#shown, 1, "said nothing, or more than once")
    eq(shown[1], "MangaDex accepted those details, but its API then refused the sign-in (Invalid token sub format). Try again later.")
    eq(signInWith("refused: HTTP 401")[1],
        "MangaDex accepted those details, but its API then refused the sign-in (HTTP 401). Try again later.")
    eq(signInWith("auth")[1], "MangaDex did not accept those details. Check your username, password, client id and secret.")
    eq(signInWith("offline")[1], "Could not reach MangaDex. Check the Wi-Fi connection.")
end)

-- A download folder that cannot be made (issue: a PocketBook downloading to
-- its SD card, /mnt/ext2) said only "Could not create the download folder.",
-- so nobody could tell which folder or why. The same words still open the
-- message (no new string to translate); the folder the system refused, and
-- its reason when there is one, follow on a line of their own.
local NO_DIR = "Could not create the download folder."
local RO = { dir = "/mnt/ext2/eBooks/MangaDex", reason = "Read-only file system" }

t.test("errorText: a folder that cannot be made says which and why, under the same words", function()
    eq(Src.errorText("no_dir"), NO_DIR)
    eq(Src.errorText("no_dir", RO), NO_DIR .. "\n/mnt/ext2/eBooks/MangaDex: Read-only file system")
    eq(Src.errorText("no_dir", { dir = "/mnt/ext2" }), NO_DIR .. "\n/mnt/ext2", "no reason without lfs")
    eq(Src.errorText("no_dir", { dir = "/mnt/ext2", reason = "" }), NO_DIR .. "\n/mnt/ext2")
    eq(Src.errorText("no_dir", {}), NO_DIR)
    eq(Src.errorText("offline", RO), Src.errorText("offline"), "only no_dir reads a detail")
end)

-- messageSpy() -> the messages (InfoMessage, not toasts) notify put up,
-- each with .open while on screen, the widgets closed, and an undo.
local function messageSpy()
    local shown, closed = {}, {}
    local real = { UI.show, UI.close, package.loaded["ui/widget/infomessage"] }
    package.loaded["ui/widget/infomessage"] = { new = function(_s, o)
        return { info = true, text = o.text, timeout = o.timeout, dismiss_callback = o.dismiss_callback }
    end }
    UI.show = function(_s, w) if w and w.info then shown[#shown + 1] = w; w.open = true end end
    UI.close = function(_s, w)
        if not w then return end
        closed[#closed + 1] = w
        w.open = false
        if w.dismiss_callback then w.dismiss_callback() end
    end
    return shown, closed, function()
        UI.show, UI.close, package.loaded["ui/widget/infomessage"] = real[1], real[2], real[3]
    end
end

-- childAnswers(reply) -> drain, undo. Download tasks run in a "forked
-- child" whose reply (what the pipe holds) is the one given; drain() runs
-- the scheduled ticks that read it, and undo() puts the inline jobs back.
local function childAnswers(reply)
    local Serial = require("lib/bookshelf_mangadex_serial")
    local FU = package.loaded["ffi/util"]
    local ticks = {}
    local real_sched = UI.scheduleIn
    UI.scheduleIn = function(_s, _t, f) ticks[#ticks + 1] = f end
    FU.runInSubProcess = function() return 41, 7 end
    FU.getNonBlockingReadSize = function() return 0 end
    FU.isSubProcessDone = function() return true end
    FU.readAllFromFD = function() return "R\t" .. Serial.encode(reply) .. "\n" end
    FU.terminateSubProcess = function() end
    Jobs._inline = false
    return function()
        while #ticks > 0 do table.remove(ticks, 1)() end
    end, function()
        UI.scheduleIn = real_sched
        FU.runInSubProcess, FU.getNonBlockingReadSize, FU.isSubProcessDone, FU.readAllFromFD,
            FU.terminateSubProcess = nil, nil, nil, nil, nil
        Jobs._inline = true
    end
end

-- warnSpy() -> the lines logged as warnings (each one string), and an undo.
local function warnSpy()
    local logger = package.loaded["logger"]
    local real_warn, warned = logger.warn, {}
    logger.warn = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        warned[#warned + 1] = table.concat(parts, " ")
    end
    return warned, function() logger.warn = real_warn end
end

-- withBookOpen(fn) -- runs fn as if KOReader's reader had a book open.
local function withBookOpen(fn)
    local real = package.loaded["apps/reader/readerui"]
    package.loaded["apps/reader/readerui"] = { instance = { document = { file = "/books/open.epub" } } }
    local ok, e = pcall(fn)
    package.loaded["apps/reader/readerui"] = real
    assert(ok, e)
end

-- A note is a toast, as it always was, whatever its text holds: a chapter
-- title or a server's reply can carry a line break, and MangaDex's data
-- must not decide that a message goes up over the screen.
t.test("a note with a line break is still a toast, as it always was", function()
    reset()
    local shown, _closed, undo = messageSpy()
    local ok, e = pcall(function()
        Src.notify("One line")
        eq(notes[#notes], "One line")
        Src.notify("Downloaded Solo Leveling, Chapter 1: Arise\nAgain")
        eq(notes[#notes], "Downloaded Solo Leveling, Chapter 1: Arise\nAgain", "the text as it came")
        Src.notify("Chapter 1: " .. NO_DIR .. "\n/mnt/ext2: Read-only file system")
        eq(notes[#notes], "Chapter 1: " .. NO_DIR .. "\n/mnt/ext2: Read-only file system")
        eq(#shown, 0, "a message over the screen: " .. tostring(shown[1] and shown[1].text))
    end)
    undo()
    assert(ok, e)
end)

-- A toast is one line, cut to the screen's width and gone in two seconds:
-- the folder and its reason would never be seen in one, so the caller asks
-- for a message that stays.
t.test("a note asked to stay stays up to be read; the next one replaces it", function()
    reset()
    local shown, closed, undo = messageSpy()
    local ok, e = pcall(function()
        Src.notify("Chapter 1: " .. NO_DIR .. "\n/mnt/ext2: Read-only file system", { stay = true })
        eq(#shown, 1)
        eq(#notes, 0, "no toast as well")
        eq(shown[1].text, "Chapter 1: " .. NO_DIR .. "\n/mnt/ext2: Read-only file system")
        eq(shown[1].timeout, nil, "it stays until tapped")
        -- A batch failing the same way leaves one message, not one a chapter.
        Src.notify("Chapter 2: " .. NO_DIR .. "\n/mnt/ext2: Read-only file system", { stay = true })
        eq(#shown, 2)
        eq(shown[1].open, false, "the first one replaced")
        eq(shown[2].open, true)
        -- Tapped away: the next one closes nothing.
        UI:close(shown[2])
        local n = #closed
        Src.notify("Chapter 3: " .. NO_DIR .. "\n/mnt/ext2", { stay = true })
        eq(#closed, n, "closed a message already gone")
        eq(shown[3].open, true)
    end)
    undo()
    assert(ok, e)
end)

-- A message over the page takes the reader's next tap or page turn key, and
-- a batch failing would put one up every few seconds: with a book open, a
-- note asked to stay is the caller's brief note, as a toast.
t.test("with a book open, a note asked to stay is its brief note, as a toast", function()
    reset()
    local shown, _closed, undo = messageSpy()
    local ok, e = pcall(function()
        withBookOpen(function()
            Src.notify("Chapter 1: " .. NO_DIR .. "\n/mnt/ext2: Read-only file system",
                       { stay = true, brief = "Chapter 1: " .. NO_DIR })
        end)
        eq(#shown, 0, "a message over the page")
        eq(notes[#notes], "Chapter 1: " .. NO_DIR)
        -- No brief note given: the whole text, as a toast.
        withBookOpen(function()
            Src.notify("Chapter 1: " .. NO_DIR .. "\n/mnt/ext2", { stay = true })
        end)
        eq(#shown, 0, "a message over the page")
        eq(notes[#notes], "Chapter 1: " .. NO_DIR .. "\n/mnt/ext2")
        -- The reader there with no book in it is not reading.
        package.loaded["apps/reader/readerui"] = { instance = { } }
        Src.notify("Chapter 2: " .. NO_DIR .. "\n/mnt/ext2", { stay = true })
        package.loaded["apps/reader/readerui"] = nil
        eq(#shown, 1, "no book open: the message")
    end)
    package.loaded["apps/reader/readerui"] = nil
    undo()
    assert(ok, e)
end)

-- The real path: a chapter whose title MangaDex gave with a line break in
-- it. Its "Downloading" and "Downloaded" notes are toasts, as on 6.8.0.
t.test("a line break in a chapter's title leaves its download notes toasts", function()
    reset()
    settings.mangadex_volumes = false
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    local ch = Store.chaptersOf(MANGA).chapters[1]
    ch.title = "Arise\nAgain"
    local label = Src.chapterLabel(ch)
    assert(label:find("\n", 1, true), label)
    local shown, _closed, undo = messageSpy()
    local ok, e = pcall(function()
        assert(Src.download(ch.id, MANGA, {}))
        assert(Store.download(ch.id), "downloaded")
        eq(#shown, 0, "a message over the screen: " .. tostring(shown[1] and shown[1].text))
        local said = {}
        for _i, n in ipairs(notes) do if n:find(label, 1, true) then said[#said + 1] = n end end
        eq(said, { "Downloading Solo Leveling, " .. label .. "…", "Downloaded Solo Leveling, " .. label })
    end)
    undo()
    assert(ok, e)
end)

-- A failure in MangaDex's own words (an error that is not ours) with a line
-- break in it: a toast, as on 6.8.0.
t.test("a failure whose words hold a line break is a toast", function()
    reset()
    settings.mangadex_volumes = false
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    local ch = Store.chaptersOf(MANGA).chapters[1]
    local drain, undo_child = childAnswers({ err = "upstream\nsaid no" })
    local shown, _closed, undo = messageSpy()
    local ok, e = pcall(function()
        Src.download(ch.id, MANGA, { quiet = true })
        drain()
        eq(#shown, 0, "a message over the screen: " .. tostring(shown[1] and shown[1].text))
        eq(notes[#notes], Src.chapterLabel(ch) .. ": " .. Src.errorText("upstream\nsaid no"))
    end)
    undo()
    undo_child()
    assert(ok, e)
end)

-- The real path: the worker's answer crosses from a forked child (stood in
-- for: its reply is what the pipe holds), the queued download's note and
-- the waiting caller's on_done both carry the folder and the reason.
t.test("a chapter whose folder cannot be made says which and why, from the forked child", function()
    reset()
    settings.mangadex_volumes = false
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    local ch = Store.chaptersOf(MANGA).chapters[1]
    local drain, undo_child = childAnswers({ err = "no_dir", detail = RO })
    local shown, _closed, undo = messageSpy()
    local got
    local ok, e = pcall(function()
        Src.download(ch.id, MANGA, { quiet = true, on_done = function(...) got = { ... } end })
        drain()
        assert(got, "the caller heard nothing")
        eq(got[1], nil)
        eq(got[2], "no_dir")
        eq(got[3], RO, "the caller's on_done carries the detail")
        eq(#shown, 1, "toasts: " .. table.concat(notes, " | "))
        eq(shown[1].text, Src.chapterLabel(ch) .. ": " .. NO_DIR .. "\n/mnt/ext2/eBooks/MangaDex: Read-only file system")
    end)
    undo()
    undo_child()
    assert(ok, e)
end)

t.test("Download and open: the reader's own message says which folder and why", function()
    reset()
    local UI_ = require("lib/bookshelf_mangadex_ui")
    local real_dl, real_online = Src.downloadBook, Src.whenOnline
    Src.whenOnline = function(f) f() end
    Src.downloadBook = function(_b, opts) opts.on_done(nil, "no_dir", RO); return true end
    local shown, _closed, undo = messageSpy()
    local ok, e = pcall(function()
        local book = { filepath = "mangadex://volume/z/1/book", md_manga = "z", md_volume_book = true,
                       md_volume = "1", title = "T" }
        local opened
        UI_.downloadAndOpen(book, function(p) opened = p end)
        eq(opened, nil)
        eq(#shown, 1, "toasts: " .. table.concat(notes, " | "))
        assert(shown[1].text:find(": " .. NO_DIR .. "\n/mnt/ext2/eBooks/MangaDex: Read-only file system", 1, true),
            shown[1].text)
    end)
    undo()
    Src.downloadBook, Src.whenOnline = real_dl, real_online
    assert(ok, e)
end)

-- With a book open, the same failures put nothing over the page: the first
-- line as a toast, and the folder and the reason in the log (crash.log).
t.test("with a book open, a folder failure the reader started is a toast, and the log says which and why", function()
    reset()
    settings.mangadex_volumes = false
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    local ch = Store.chaptersOf(MANGA).chapters[1]
    local drain, undo_child = childAnswers({ err = "no_dir", detail = RO })
    local warned, undo_warn = warnSpy()
    local shown, _closed, undo = messageSpy()
    local UI_ = require("lib/bookshelf_mangadex_ui")
    local real_dl, real_online = Src.downloadBook, Src.whenOnline
    local ok, e = pcall(function()
        withBookOpen(function()
            Src.download(ch.id, MANGA, { quiet = true })
            drain()
        end)
        eq(#shown, 0, "a message over the page: " .. tostring(shown[1] and shown[1].text))
        eq(notes[#notes], Src.chapterLabel(ch) .. ": " .. NO_DIR)
        local logged = 0
        for _i, w in ipairs(warned) do
            if w:find("no_dir " .. RO.dir .. ": " .. RO.reason, 1, true) then logged = logged + 1 end
        end
        eq(logged, 1, "logged: " .. table.concat(warned, " | "))
        -- Download and open, as well.
        Src.whenOnline = function(f) f() end
        Src.downloadBook = function(_b, opts) opts.on_done(nil, "no_dir", RO); return true end
        withBookOpen(function()
            UI_.downloadAndOpen({ filepath = "mangadex://volume/z/1/book", md_manga = "z",
                                  md_volume_book = true, md_volume = "1", title = "T" }, function() end)
        end)
        eq(#shown, 0, "a message over the page: " .. tostring(shown[1] and shown[1].text))
        assert(notes[#notes]:find(": " .. NO_DIR .. "$"), notes[#notes])
    end)
    Src.downloadBook, Src.whenOnline = real_dl, real_online
    undo()
    undo_warn()
    undo_child()
    assert(ok, e)
end)

-- Hot parking (on by default) keeps the reader, its book still open, under
-- the shelf for a while after the reader goes back to it. The shelf is in
-- front, so a download started there right after reading says which folder
-- and why in a message that stays, as with no book open at all.
t.test("a reader parked under the shelf is not a book on screen: the folder failure stays up", function()
    reset()
    settings.mangadex_volumes = false
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    local ch = Store.chaptersOf(MANGA).chapters[1]
    local drain, undo_child = childAnswers({ err = "no_dir", detail = RO })
    local shown, _closed, undo = messageSpy()
    local real_park = package.loaded["lib/bookshelf_reader_park"]
    local parked = true
    package.loaded["lib/bookshelf_reader_park"] = { isParked = function() return parked end }
    local ok, e = pcall(function()
        withBookOpen(function()
            Src.download(ch.id, MANGA, { quiet = true })
            drain()
        end)
        eq(#shown, 1, "toasts: " .. table.concat(notes, " | "))
        eq(shown[1].text, Src.chapterLabel(ch) .. ": " .. NO_DIR .. "\n/mnt/ext2/eBooks/MangaDex: Read-only file system")
        -- Unparked, the book is on screen again: the brief note, as a toast.
        parked = false
        withBookOpen(function()
            Src.notify("Chapter 2: " .. NO_DIR .. "\n/mnt/ext2", { stay = true, brief = "Chapter 2: " .. NO_DIR })
        end)
        eq(#shown, 1, "a message over the page")
        eq(notes[#notes], "Chapter 2: " .. NO_DIR)
    end)
    package.loaded["lib/bookshelf_reader_park"] = real_park
    undo()
    undo_child()
    assert(ok, e)
end)

-- With a book open, the toast leaves out only the folder and the reason: a
-- chapter title (or a book's name) with a line break in it keeps the whole
-- failure, not the title's first line.
t.test("with a book open, a line break in the title keeps the whole failure in the toast", function()
    reset()
    settings.mangadex_volumes = false
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    local ch = Store.chaptersOf(MANGA).chapters[1]
    ch.title = "Arise\nAgain"
    local label = Src.chapterLabel(ch)
    assert(label:find("\n", 1, true), label)
    local drain, undo_child = childAnswers({ err = "no_dir", detail = RO })
    local shown, _closed, undo = messageSpy()
    local UI_ = require("lib/bookshelf_mangadex_ui")
    local real_dl, real_online = Src.downloadBook, Src.whenOnline
    local ok, e = pcall(function()
        withBookOpen(function()
            Src.download(ch.id, MANGA, { quiet = true })
            drain()
        end)
        eq(#shown, 0, "a message over the page: " .. tostring(shown[1] and shown[1].text))
        eq(notes[#notes], label .. ": " .. NO_DIR)
        -- Download and open, a book whose name holds a line break.
        Src.whenOnline = function(f) f() end
        Src.downloadBook = function(_b, opts) opts.on_done(nil, "no_dir", RO); return true end
        withBookOpen(function()
            UI_.downloadAndOpen({ filepath = "mangadex://volume/z/1/book", md_manga = "z",
                                  md_volume_book = true, md_volume = "1", title = "Arise\nAgain" },
                                function() end)
        end)
        eq(#shown, 0, "a message over the page: " .. tostring(shown[1] and shown[1].text))
        eq(notes[#notes], "Arise\nAgain: " .. NO_DIR)
    end)
    Src.downloadBook, Src.whenOnline = real_dl, real_online
    undo()
    undo_child()
    assert(ok, e)
end)

-- Without lfs (here, as on a build without it) the folder is made by the
-- shell's mkdir -p, which says nothing back: the folder asked for, no reason.
t.test("a download folder blocked by a file names the folder, with no reason, without lfs", function()
    reset()
    settings.mangadex_volumes = false
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    local ch = Store.chaptersOf(MANGA).chapters[1]
    local f = assert(io.open(TMP .. "/blocked", "wb")); f:write("x"); f:close()
    settings.mangadex_dir = TMP .. "/blocked/MangaDex"
    local dir = TMP .. "/blocked/MangaDex/Solo Leveling"
    local shown, _closed, undo = messageSpy()
    local ok, e = pcall(function()
        Src.download(ch.id, MANGA, { quiet = true })
        eq(#shown, 1, "toasts: " .. table.concat(notes, " | "))
        eq(shown[1].text, Src.chapterLabel(ch) .. ": " .. NO_DIR .. "\n" .. dir)
        assert(not Store.download(ch.id), "nothing filed")
    end)
    undo()
    os.remove(TMP .. "/blocked")
    assert(ok, e)
end)

-- A download nobody asked for (the "ahead" setting, when a book is opened)
-- is the one-line toast it always was: a message that stays would sit over
-- the page, and the reader's next tap would only close it. The folder and
-- the reason still reach the log (crash.log), which is what a report brings.
t.test("download ahead: a folder that cannot be made is a toast, and the log says which and why", function()
    reset()
    settings.mangadex_volumes = false
    settings.mangadex_ahead = 2
    Src.fetch(POPULAR, nil, 0, 12)
    Src.fetch(POPULAR, { manga = MANGA }, 0, 500)
    local chs = Store.chaptersOf(MANGA).chapters
    local ahead = Src.nextChapters(MANGA, chs[1].id, 2)
    eq(#ahead, 2)
    local drain, undo_child = childAnswers({ err = "no_dir", detail = RO })
    local warned, undo_warn = warnSpy()
    local shown, _closed, undo = messageSpy()
    local ok, e = pcall(function()
        Src.downloadAhead({ md_manga = MANGA, md_chapter = chs[1].id })
        drain()
        eq(#shown, 0, "a message over the page: " .. tostring(shown[1] and shown[1].text))
        local said = {}
        for _i, n in ipairs(notes) do if n:find(NO_DIR, 1, true) then said[#said + 1] = n end end
        eq(said, { Src.chapterLabel(ahead[1]) .. ": " .. NO_DIR, Src.chapterLabel(ahead[2]) .. ": " .. NO_DIR })
        local logged = 0
        for _i, w in ipairs(warned) do
            if w:find("no_dir " .. RO.dir .. ": " .. RO.reason, 1, true) then logged = logged + 1 end
        end
        eq(logged, 2, "logged: " .. table.concat(warned, " | "))
    end)
    undo()
    undo_warn()
    undo_child()
    assert(ok, e)
end)

t.done()
