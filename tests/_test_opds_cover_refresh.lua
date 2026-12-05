-- tests/_test_opds_cover_refresh.lua
-- Issue 637: a cover changed on the server never showed. The cache names a
-- file by its url and calibre keeps the url when the cover changes, so the old
-- file was served for ever and a swipe-down refresh did nothing about it.
--
-- The maintainer's fix: an explicit refresh asks for the covers again.
--   * _opdsRefresh notes the refresh for its catalog (the server key), in
--     memory. Nothing else does: not the age refetch, not a page turn.
--   * a cover of that catalog downloaded before the refresh (file mtime older
--     than it) is stale, and the cover pass fetches it again the first time
--     its book is shown - once per refresh, landed or failed.
--   * a stale record keeps its cover_image_path (the old picture stays up), so
--     the pass must select it anyway.
--   * Settings > Clear cover cache empties covers/opds too.
--
-- OpdsCovers runs for real against an lfs stub backed by a table of files;
-- the widget methods are extracted by name and run against stubs, as the
-- cover step and pool suites do.
package.path = "./?.lua;./?/init.lua;" .. package.path

package.loaded["datastorage"] = {
    getDataDir     = function() return "/tmp/opds_refresh_test_data" end,
    getSettingsDir = function() return "/tmp/opds_refresh_test_settings" end,
}
package.loaded["logger"] = { dbg = function() end, info = function() end,
                             warn = function() end, err = function() end }

-- The files on "disk", by path: { mtime = n, body = s }. Directories are
-- implied by the paths.
local files = {}
local removed_dirs = {}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, key)
        local e = files[path]
        if not e then return nil end
        local a = { mode = "file", size = 1024, modification = e.mtime or 0 }
        if key then return a[key] end
        return a
    end,
    dir = function(path)
        local names, seen, prefix = { ".", ".." }, {}, path .. "/"
        for p in pairs(files) do
            if p:sub(1, #prefix) == prefix then
                local child = p:sub(#prefix + 1):match("^([^/]+)")
                if child and not seen[child] then
                    seen[child] = true
                    names[#names + 1] = child
                end
            end
        end
        if #names == 2 then error("cannot open " .. tostring(path)) end
        table.sort(names)
        local i = 0
        return function() i = i + 1; return names[i] end
    end,
    rmdir = function(path) removed_dirs[#removed_dirs + 1] = path; return true end,
}
os.remove = function(path)                       -- luacheck: ignore
    if files[path] then files[path] = nil; return true end
    return nil, "no such file"
end

-- The download writes the file at the current clock, as a real one would
-- (the rename keeps the new file's own mtime); a url in `failing` leaves the
-- old file exactly as it was, as CoverFetch's tmp-then-rename does.
local now = 1000
local failing = {}
local downloads = {}
package.loaded["lib/bookshelf_cover_fetch"] = {
    download = function(url, dest)
        downloads[#downloads + 1] = url
        if failing[url] then return nil, "download failed (boom)" end
        files[dest] = { mtime = now, body = "new" }
        return dest
    end,
}
local RealOpdsSource = dofile("lib/bookshelf_opds_source.lua")
package.loaded["lib/bookshelf_opds_source"] = {
    serverKey = RealOpdsSource.serverKey,
    getServer = function(key) return { key = key, url = "http://" .. key .. "/opds" } end,
}

local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local OpdsCovers = dofile("lib/bookshelf_opds_covers.lua")
package.loaded["lib/bookshelf_opds_covers"] = OpdsCovers

local n_rec = 0
local function book(server, opts)
    n_rec = n_rec + 1
    opts = opts or {}
    local rec = {
        filepath  = "OPDS://" .. server .. "/book-" .. n_rec,
        is_remote = true,
        opds      = { image_url = "http://" .. server .. "/cover/" .. n_rec },
    }
    if opts.mtime then
        files[OpdsCovers.cachePath(rec)] = { mtime = opts.mtime, body = "old" }
        rec.cover_image_path = OpdsCovers.cachePath(rec)
    end
    return rec
end

-- ── stale detection ─────────────────────────────────────────────────────────

t.test("without a refresh a cover on disk is never stale", function()
    local rec = book("never", { mtime = 1 })
    eq(OpdsCovers.isStale(rec), false)
    eq(OpdsCovers.needsFetch(rec), false, "and costs no download")
end)

t.test("a refresh makes that catalog's older covers stale", function()
    local old = book("calA", { mtime = 900 })
    local same_second = book("calA", { mtime = 1000 })
    local newer = book("calA", { mtime = 1100 })
    OpdsCovers.noteRefresh("calA", 1000)
    eq(OpdsCovers.isStale(old), true, "downloaded before the refresh")
    eq(OpdsCovers.needsFetch(old), true, "so it is downloaded again")
    eq(OpdsCovers.isStale(same_second), false, "not older than the refresh")
    eq(OpdsCovers.isStale(newer), false, "downloaded after it")
    eq(OpdsCovers.needsFetch(newer), false)
end)

t.test("another catalog is not touched by the refresh", function()
    local other = book("calB", { mtime = 900 })
    OpdsCovers.noteRefresh("calA2", 1000)
    eq(OpdsCovers.isStale(other), false)
    eq(OpdsCovers.needsFetch(other), false)
end)

t.test("a missing cover is missing, not stale", function()
    local rec = book("calC")
    OpdsCovers.noteRefresh("calC", 1000)
    eq(OpdsCovers.isStale(rec), false)
    eq(OpdsCovers.needsFetch(rec), true, "still fetched, as it always was")
end)

t.test("a stale cover is fetched once per refresh", function()
    local rec = book("calD", { mtime = 900 })
    OpdsCovers.noteRefresh("calD", 1000)
    now = 1005
    local before = #downloads
    eq(OpdsCovers.fetchOne(rec, {}), true, "the new cover landed")
    eq(files[OpdsCovers.cachePath(rec)].body, "new", "over the old file, same path")
    eq(OpdsCovers.isStale(rec), false, "newer than the refresh now")
    OpdsCovers.fetchMissing({ rec })
    eq(#downloads, before + 1, "the next pass leaves it alone")
    -- The next refresh asks again.
    OpdsCovers.noteRefresh("calD", 1010)
    eq(OpdsCovers.isStale(rec), true, "a second refresh makes it stale again")
end)

t.test("a failed fetch keeps the old cover and is not retried until the next refresh", function()
    local rec = book("calE", { mtime = 900 })
    failing[rec.opds.image_url] = true
    OpdsCovers.noteRefresh("calE", 1000)
    now = 1005
    local before = #downloads
    eq(OpdsCovers.fetchOne(rec, {}), false, "offline: nothing landed")
    eq(files[OpdsCovers.cachePath(rec)].body, "old", "the old cover is still there")
    eq(files[OpdsCovers.cachePath(rec)].mtime, 900)
    eq(OpdsCovers.isStale(rec), false, "tried once for this refresh")
    eq(OpdsCovers.needsFetch(rec), false)
    OpdsCovers.fetchMissing({ rec, rec })
    eq(#downloads, before + 1, "no second attempt, however often the page is shown")
    failing[rec.opds.image_url] = nil
    OpdsCovers.noteRefresh("calE", 1010)
    eq(OpdsCovers.needsFetch(rec), true, "the next refresh tries again")
end)

t.test("a clock set back after the refresh cannot keep a fresh cover stale", function()
    local rec = book("calF", { mtime = 900 })
    OpdsCovers.noteRefresh("calF", 2000)
    now = 1500          -- the device clock was corrected after the swipe
    OpdsCovers.fetchOne(rec, {})
    eq(files[OpdsCovers.cachePath(rec)].mtime, 1500, "older than the refresh")
    eq(OpdsCovers.isStale(rec), false, "but already fetched for it")
end)

t.test("a refresh with no server key is ignored", function()
    OpdsCovers.noteRefresh(nil, 1000)
    OpdsCovers.noteRefresh("", 1000)
    eq(OpdsCovers.isStale({ filepath = "not-opds", opds = { image_url = "x" } }), false)
end)

-- ── the cover pass offers a stale record that has cover_image_path ──────────

local src = io.open("lib/bookshelf_widget_opds.lua"):read("*a")
local function extract(sig)
    local body = src:match("\nfunction BookshelfWidget:" .. sig .. "\n(.-)\nend\n")
    assert(body, "BookshelfWidget:" .. sig .. " not found in the widget")
    return body
end
local function compile(code, env)
    if _G.setfenv then
        local f = assert(_G.loadstring(code, "chunk"))
        _G.setfenv(f, env)
        return f
    end
    return assert(load(code, "chunk", "t", env))
end

local ensure_body = extract("_opdsEnsureCovers%(%)")

-- Runs the real pass over `records` and hands back the queue it gave the pool.
local function run_pass(records)
    local scheduled, handed
    local BookshelfWidget = {}
    local self_tbl = {
        _page_items         = records,
        _opdsEffectiveTab   = function() return { source = { kind = "opds" } } end,
        _opdsPrefsTab       = function() return {} end,
        _opdsLookaheadItem  = function() return nil end,
        _opdsCoverPool      = function(_s, queue) handed = queue end,
    }
    BookshelfWidget.live = self_tbl
    local env = {
        require = function(name)
            if name == "lib/bookshelf_opds_prefs" then
                return { autoCovers = function() return true end,
                         resolveNav = function() return false end,
                         concurrency = function() return 3 end }
            end
            if name == "lib/bookshelf_opds_covers" then return OpdsCovers end
            error("no " .. tostring(name))      -- the network manager: pcall'd
        end,
        UIManager = { scheduleIn = function(_u, _secs, fn) scheduled = fn end },
        BookshelfWidget = BookshelfWidget,
        _opdsNavResolveQueue = function() return {} end,
        ipairs = ipairs, pcall = pcall, table = table, type = type,
    }
    compile("local self = ... ; " .. ensure_body, env)(self_tbl)
    if scheduled then scheduled() end
    local ids = {}
    for _i, item in ipairs(handed or {}) do
        ids[#ids + 1] = item.rec and item.rec.filepath
    end
    return ids
end

t.test("the pass selects a stale record even though it has a cover", function()
    local stale = book("calG", { mtime = 900 })
    local fresh = book("calG", { mtime = 1200 })
    local missing = book("calG")
    OpdsCovers.noteRefresh("calG", 1000)
    assert(stale.cover_image_path and fresh.cover_image_path, "both have one attached")
    local ids = run_pass({ stale, fresh, missing })
    eq(ids, { stale.filepath, missing.filepath },
       "the stale one and the missing one, not the one fetched since")
    eq(stale.cover_image_path, OpdsCovers.cachePath(stale),
       "and the old picture stays attached while it downloads")
end)

t.test("without a refresh the pass leaves attached covers alone", function()
    local a = book("calH", { mtime = 900 })
    local b = book("calH")
    eq(run_pass({ a, b }), { b.filepath })
end)

-- ── only an explicit refresh notes one ──────────────────────────────────────

local refresh_body = extract("_opdsRefresh%(tab%)")

local function run_refresh(server_key, opts)
    opts = opts or {}
    local fetched
    local self_tbl = {
        _opdsDownloadBusy = function() return opts.busy end,
        _opdsBatchSize    = function() return 24 end,
        _opdsFetchMore    = function(_s, tab, n, replace) fetched = { tab, n, replace } end,
    }
    local env = {
        require = function(name)
            if name == "lib/bookshelf_opds_source" then
                return { getServer = function(k)
                    if opts.no_server then return nil end
                    return { key = k }
                end }
            end
            if name == "lib/bookshelf_opds_covers" then return OpdsCovers end
            if name == "ui/widget/notification" then return { new = function() return {} end } end
            error("unexpected require: " .. tostring(name))
        end,
        UIManager = { show = function() end },
        _ = function(s) return s end,
    }
    compile("local self, tab = ... ; " .. refresh_body, env)(
        self_tbl, { source = { kind = "opds", id = server_key } })
    return fetched
end

t.test("a swipe-down refresh marks that catalog's covers stale", function()
    local rec = book("calI", { mtime = os.time() - 60 })
    local other = book("calJ", { mtime = os.time() - 60 })
    local fetched = run_refresh("calI")
    eq(fetched and fetched[3], true, "and still replaces the feed window")
    eq(OpdsCovers.isStale(rec), true)
    eq(OpdsCovers.isStale(other), false, "only the catalog refreshed")
end)

t.test("a refresh refused while a download is busy notes nothing", function()
    local rec = book("calK", { mtime = os.time() - 60 })
    eq(run_refresh("calK", { busy = true }), nil, "no fetch")
    eq(OpdsCovers.isStale(rec), false)
    run_refresh("calK", { no_server = true })
    eq(OpdsCovers.isStale(rec), false, "nor for a catalog that is gone")
end)

t.test("nothing but _opdsRefresh notes a refresh", function()
    local n = select(2, src:gsub("noteRefresh%(", ""))
    eq(n, 1, "one call in the widget")
    assert(refresh_body:find("noteRefresh(", 1, true), "and it is _opdsRefresh's")
    -- The automatic paths share _opdsFetchMore(replace=true); they must not
    -- reach it through there.
    assert(not extract("_opdsFetchMore%(tab, want_count, replace, on_done%)")
        :find("noteRefresh", 1, true), "the fetch itself does not note one")
end)

-- ── the hero takes a replaced cover's new shape ─────────────────────────────
-- The previewed record is kept across rebuilds and _hydrateBook hands remote
-- records back as they are, so the cover_sizetag read when the page was sliced
-- stayed with the hero after its file was replaced, and the hero kept sizing
-- its cover to the old picture's shape.

local widget_src = io.open("lib/bookshelf_widget.lua"):read("*a")
local hydrate_body = assert(widget_src:match(
    "\nfunction BookshelfWidget:_hydrateBook%(book%)\n(.-)\nend\n"),
    "BookshelfWidget:_hydrateBook(book) not found in the widget")

-- Each file's "header": what imageSizeTag would read from it.
local shapes = {}
local function hydrate(rec)
    local built
    local self_tbl = {
        _isRemoteRecord = function(_s, b)
            return b.filepath:find("^OPDS://") ~= nil or b.filepath:find("^SRC://") ~= nil
        end,
    }
    local env = {
        require = function(name)
            if name == "lib/bookshelf_image_source" then
                return { imageSizeTag = function(path) return shapes[path] end }
            end
            error("unexpected require: " .. tostring(name))
        end,
        Repo = { buildBook = function(fp) built = fp; return { filepath = fp, built = true } end },
        pcall = pcall, type = type,
    }
    local out = compile("local self, book = ... ; " .. hydrate_body, env)(self_tbl, rec)
    return out, built
end

t.test("a replaced OPDS cover's new shape reaches the hero", function()
    local rec = book("calL", { mtime = 900 })
    shapes[rec.cover_image_path] = "100x150"
    rec.cover_sizetag = "100x150"
    -- The refresh fetched it again: same path, a wider picture.
    shapes[rec.cover_image_path] = "300x200"
    local out = hydrate(rec)
    eq(out == rec, true, "the same record, not a rebuilt one")
    eq(rec.cover_sizetag, "300x200", "sized to the new picture")
    shapes[rec.cover_image_path] = nil         -- a WebP, say: no header read
    hydrate(rec)
    eq(rec.cover_sizetag, nil, "the default shape, as the grid gives it")
end)

t.test("_hydrateBook leaves alone what the repo does not size", function()
    local placeholder = book("calL")
    placeholder.cover_sizetag = nil
    hydrate(placeholder)
    eq(placeholder.cover_sizetag, nil, "no cover yet: nothing to read")
    local tile = book("calL", { mtime = 900 })
    tile.cover_borrowed, tile.cover_sizetag = true, nil
    shapes[tile.cover_image_path] = "300x200"
    hydrate(tile)
    eq(tile.cover_sizetag, nil, "a borrowed cover is another record's")
    local src_rec = { filepath = "SRC://x/1", is_remote = true,
                      cover_image_path = "/c/x.jpg", cover_sizetag = "1x1" }
    shapes["/c/x.jpg"] = "300x200"
    hydrate(src_rec)
    eq(src_rec.cover_sizetag, "1x1", "another source's record is not OPDS's")
    local out, built = hydrate({ filepath = "/books/a.epub" })
    eq(built, "/books/a.epub", "a local book is still built by the repo")
    eq(out.built, true)
end)

t.test("the hero's previewed record goes through _hydrateBook", function()
    local hero = assert(widget_src:match(
        "\nfunction BookshelfWidget:_buildHero%(.-%)\n(.-)\nend\n"), "_buildHero moved")
    assert(hero:find("self:_hydrateBook(self._preview_book)", 1, true),
        "_buildHero must hydrate the previewed record on every build")
end)

-- ── Clear cover cache empties covers/opds ───────────────────────────────────

t.test("the cache dir is covers/opds", function()
    eq(OpdsCovers.cacheDir(), "/tmp/opds_refresh_test_data/cache/bookshelf/covers/opds")
end)

t.test("clearCache removes every cached cover and nothing else", function()
    local root = OpdsCovers.cacheDir()
    for k in pairs(files) do files[k] = nil end
    removed_dirs = {}
    files[root .. "/srv1/a.img"] = { mtime = 1 }
    files[root .. "/srv1/a.img.tmp"] = { mtime = 1 }
    files[root .. "/srv2/b.img"] = { mtime = 1 }
    local outside = "/tmp/opds_refresh_test_data/cache/bookshelf/covers/other/c.img"
    local too_deep = root .. "/srv2/sub/d.img"
    files[outside] = { mtime = 1 }
    files[too_deep] = { mtime = 1 }
    eq(OpdsCovers.clearCache(), 3, "three files under covers/opds/<server>/")
    eq(files[root .. "/srv1/a.img"], nil)
    eq(files[root .. "/srv2/b.img"], nil)
    eq(files[outside] ~= nil, true, "another cache's file is not this one's to touch")
    eq(files[too_deep] ~= nil, true, "nor one a level deeper than covers ever go")
    table.sort(removed_dirs)
    eq(removed_dirs, { root .. "/srv1", root .. "/srv2" }, "the server dirs go too")
end)

t.test("clearCache tolerates a cache that was never made", function()
    for k in pairs(files) do files[k] = nil end
    eq(OpdsCovers.clearCache(), 0)
end)

t.test("Settings > Clear cover cache clears the catalog covers too", function()
    local s = io.open("lib/bookshelf_settings.lua"):read("*a")
    local item = s:match('text = _%("Clear cover cache"%),(.-)_%("Cover cache cleared"%)')
    assert(item, "the Clear cover cache item moved or was renamed")
    assert(item:find('require("lib/bookshelf_opds_covers").clearCache()', 1, true),
        "the item empties covers/opds")
    assert(item:find("OPDS catalogs", 1, true), "and its help says so")
    assert(item:find("_opdsEnsureCovers", 1, true),
        "and a catalog's shelf fills its covers again rather than waiting for a page turn")
end)


t.test("the rebuild never hands _buildHero the preview record itself, which skips hydration", function()
    local W = io.open("lib/bookshelf_widget.lua"):read("*a")
    local probe = W:match("local strip_minimum, probe_book = self:_statusStripHeight%(content_w%)(.-)shelf_h = ")
    assert(probe, "the probe hand-off moved")
    assert(probe:find("probe_book ~= self._preview_book", 1, true),
        "the preview record is cached as built: a replaced OPDS cover keeps its old shape")
end)

t.done()
