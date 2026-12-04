-- tests/_test_manga_direction.lua
-- Books that read right to left (manga): what in a file says so
-- (lib/bookshelf_file_facts), the background read storing it
-- (lib/bookshelf_published), and what it changes: a paperback binding
-- (lib/bookshelf_book_binding) and a mirrored face-out pose
-- (lib/bookshelf_faceout_pose).
-- Usage (from plugin root): lua tests/_test_manga_direction.lua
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
}
local scheduled = {}
package.loaded["ui/uimanager"] = { scheduleIn = function(_s, _d, fn) scheduled[#scheduled + 1] = fn end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }
local store = {}
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(k) return store[k] end,
    save = function(k, v) store[k] = v end,
    nilOrTrue = function(k) return store[k] ~= false end,
}
package.loaded["lib/bookshelf_tab_model"] = { getById = function() return {} end }
package.loaded["lib/bookshelf_pubdate"] = dofile("lib/bookshelf_pubdate.lua")
local FileFacts = dofile("lib/bookshelf_file_facts.lua")
package.loaded["lib/bookshelf_file_facts"] = FileFacts
local Published = dofile("lib/bookshelf_published.lua")
package.loaded["lib/bookshelf_published"] = Published
local Manga = dofile("lib/bookshelf_manga.lua")
package.loaded["lib/bookshelf_manga"] = Manga
local Binding = dofile("lib/bookshelf_book_binding.lua")
local Pose = dofile("lib/bookshelf_faceout_pose.lua")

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

-- ── What a file says ────────────────────────────────────────────────────────

t.test("EPUB: the spine's page-progression-direction, either quote, any case", function()
    assert(FileFacts.rtlFromOpf('<package><spine toc="ncx" page-progression-direction="rtl"><itemref idref="a"/></spine></package>'))
    assert(FileFacts.rtlFromOpf("<opf:spine page-progression-direction='RTL'>"))
    assert(not FileFacts.rtlFromOpf('<spine toc="ncx"><itemref/></spine>'), "no attribute")
    assert(not FileFacts.rtlFromOpf('<spine page-progression-direction="ltr">'), "ltr")
    assert(not FileFacts.rtlFromOpf('<spine>'), "bare spine")
    assert(not FileFacts.rtlFromOpf('<spineitem page-progression-direction="rtl">'), "not the spine")
    assert(not FileFacts.rtlFromOpf(nil))
end)

t.test("ComicInfo: YesAndRightToLeft only; plain Yes is a flipped edition", function()
    assert(FileFacts.rtlFromComicInfo("<ComicInfo><Manga>YesAndRightToLeft</Manga></ComicInfo>"))
    assert(FileFacts.rtlFromComicInfo("<Manga> yesandrighttoleft </Manga>"))
    assert(not FileFacts.rtlFromComicInfo("<Manga>Yes</Manga>"))
    assert(not FileFacts.rtlFromComicInfo("<Manga>No</Manga>"))
    assert(not FileFacts.rtlFromComicInfo(""))
end)

t.test("only comics and EPUBs can say; the rest read left to right", function()
    for _i, fp in ipairs({ "/a.cbz", "/a.CBR", "/a.cb7", "/a.epub" }) do assert(FileFacts.tellsDirection(fp), fp) end
    for _i, fp in ipairs({ "/a.pdf", "/a.mobi", "/a.fb2", "/a.kepub.epub.txt" }) do assert(not FileFacts.tellsDirection(fp), fp) end
end)

-- ── The background read ─────────────────────────────────────────────────────

t.test("not read yet: false for now, queued once, stored with the date", function()
    reset()
    local found
    Published.on_direction = function(fps) found = fps end
    local b = { filepath = "/m/vol1.cbz" }
    eq(Published.rtl(b), nil)
    eq(Published.rtl(b), nil)
    eq(Manga.rtl(b), false, "the shelf draws it left to right meanwhile")
    tick()
    eq(#spawned, 1)
    eq(#spawned[1].batch, 1, "queued once")
    spawned[1].done({ ["/m/vol1.cbz"] = { date = "2019", rtl = 1, mtime = 5 } })
    eq(rows["/m/vol1.cbz"].rtl, 1)
    eq(rows["/m/vol1.cbz"].pd, "2019", "the date came with it")
    eq(found and found[1], "/m/vol1.cbz", "the shelf hears")
    assert(Manga.rtl(b))
    eq(Published.info(b), "2019", "and %published needs no second read")
end)

t.test("a book read before for its date is read once more for its direction", function()
    reset()
    rows["/b/old.epub"] = { pd = "1999", pdm = 3 }
    eq(Published.rtl({ filepath = "/b/old.epub" }), nil)
    tick()
    eq(#spawned, 1)
    spawned[1].done({ ["/b/old.epub"] = { date = "1999", rtl = 0, mtime = 3 } })
    eq(rows["/b/old.epub"].rtl, 0, "0 is stored, not cleared")
    eq(Published.rtl({ filepath = "/b/old.epub" }), false)
end)

t.test("a date the reader set stays when the direction is read", function()
    reset()
    rows["/b/u.epub"] = { pd = "1066", pdm = Published.USER_MTIME }
    Published.rtl({ filepath = "/b/u.epub" })
    tick()
    spawned[1].done({ ["/b/u.epub"] = { date = "2001", rtl = 1, mtime = 9 } })
    eq(rows["/b/u.epub"].pd, "1066")
    eq(rows["/b/u.epub"].rtl, 1)
end)

t.test("formats that cannot say are never read for it", function()
    reset()
    eq(Published.rtl({ filepath = "/b/a.pdf" }), false)
    eq(Published.rtl({ filepath = "OPDS://x/y.cbz" }), false)
    tick()
    eq(#spawned, 0)
end)

t.test("Detect manga off: nothing is asked, nothing reads right to left", function()
    reset()
    rows["/m/v.cbz"] = { pd = "", rtl = 1 }
    assert(Manga.rtl({ filepath = "/m/v.cbz" }))
    store.manga_detect = false
    eq(Manga.rtl({ filepath = "/m/v.cbz" }), false)
    eq(Manga.rtl({ filepath = "/m/new.cbz" }), false)
    tick()
    eq(#spawned, 0)
end)

-- ── What it changes ─────────────────────────────────────────────────────────

t.test("binding: the series' own wins, then a manga is a paperback, then the shelf", function()
    reset()
    rows["/m/v.cbz"] = { pd = "", rtl = 1 }
    rows["/b/n.epub"] = { pd = "", rtl = 0 }
    local opts = { book_binding = "hardcover", series_bindings = {} }
    eq(Binding.resolve({ filepath = "/m/v.cbz" }, {}, opts), "paperback")
    eq(Binding.resolve({ filepath = "/b/n.epub" }, {}, opts), "hardcover")
    opts.series_bindings = { Berserk = "hardcover" }
    eq(Binding.resolve({ filepath = "/m/v.cbz", series_name = "Berserk" }, {}, opts), "hardcover",
        "a binding chosen for the series stands")
end)

t.test("pose: mirrored about the cover's centre, same extent", function()
    local W, H, T = 100, 150, 12
    local o = { x = 200, base_y = 400, gap = 10 }
    local P, info = Pose.pose(W, H, T, o)
    o.mirror = true
    local M, minfo = Pose.pose(W, H, T, o)
    local cx = 200 + W / 2
    for _i, c in ipairs({ { 0, 0, 0 }, { W, 0, 0 }, { W, H, -T }, { 0, H, -T }, { W / 3, H / 2, -T / 2 } }) do
        local ax, ay = P(c[1], c[2], c[3])
        local bx, by = M(c[1], c[2], c[3])
        assert(math.abs((ax - cx) + (bx - cx)) < 1e-6, "x mirrored")
        assert(math.abs(ay - by) < 1e-6, "y the same")
    end
    assert(math.abs((info.minx - cx) + (minfo.maxx - cx)) < 1e-6, "extent mirrored")
    eq(minfo.miny, info.miny)
    -- The fore-edge (x = W) lands left of the spine (x = 0) when mirrored.
    assert(P(W, 0, 0) > P(0, 0, 0) and M(W, 0, 0) < M(0, 0, 0))
end)

t.test("an explicit reads_rtl hint wins over the file, and Detect manga still gates it", function()
    reset()
    local b = { filepath = "mangadex://manga/abc", is_folder = true, reads_rtl = true }
    assert(Manga.rtl(b), "hint true")
    eq(Manga.rtl({ filepath = "/m/x.cbz", reads_rtl = false }), false, "hint false")
    rows["/m/h.cbz"] = { pd = "", rtl = 1 }
    eq(Manga.rtl({ filepath = "/m/h.cbz", reads_rtl = false }), false, "false beats the file's yes")
    rows["/m/n.cbz"] = { pd = "", rtl = 0 }
    assert(Manga.rtl({ filepath = "/m/n.cbz", reads_rtl = true }), "true beats the file's no")
    eq(#spawned, 0, "a hint queues no read")
    store.manga_detect = false
    eq(Manga.rtl(b), false, "off means off")
end)

t.test("a series box reads right to left when its known members do; unread ones wait", function()
    reset()
    local function box(...) return { _series_box = true, books = { ... } } end
    local a, b, c = { filepath = "/m/a.cbz" }, { filepath = "/m/b.cbz" }, { filepath = "/m/c.cbz" }
    rows["/m/a.cbz"] = { pd = "", rtl = 1 }
    rows["/m/b.cbz"] = { pd = "", rtl = 1 }
    assert(Manga.rtl(box(a, b)), "all members rtl")
    assert(Manga.rtl(box(a, b, c)), "an unread member counts for nothing")
    tick()
    eq(#spawned, 1, "the unread one is queued")
    rows["/m/c.cbz"] = { pd = "", rtl = 0 }
    Published._reset()
    assert(Manga.rtl(box(a, b, c)), "2 of 3 known")
    rows["/m/d.cbz"] = { pd = "", rtl = 0 }
    eq(Manga.rtl(box(a, { filepath = "/m/d.cbz" })), false, "tie is false")
    local u1, u2 = { filepath = "/m/u1.cbz" }, { filepath = "/m/u2.cbz" }
    local bx = box(u1, u2)
    eq(Manga.rtl(bx), false, "unknown: false now")
    rows["/m/u1.cbz"] = { pd = "", rtl = 1 }
    Published._reset()
    assert(Manga.rtl(bx), "true once the facts arrive")
    eq(Manga.rtl({ _series_box = true, books = { a, b }, reads_rtl = false }), false, "explicit hint wins")
    eq(Manga.rtl({ _series_box = true, books = {}, reads_rtl = true }), true)
end)

t.done()
