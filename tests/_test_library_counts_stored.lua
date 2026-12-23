-- tests/_test_library_counts_stored.lua
-- %books_read and %books_unread share one stored tally, so a launch does not
-- read every sidecar again (650 ms to 1 s for about 243 books on a PW5).
--
-- The unread count needs more care than the finished one. Finished only
-- changes with a status edit, which drops the stored tally. Unread also
-- changes when a book simply arrives, and nothing says so when it was copied
-- while KOReader was closed. The saved library walk notices that, from its
-- folders' modified times, so the tally asks the walk before it trusts what
-- was stored.
package.path = "./?.lua;./?/init.lua;" .. package.path

local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

H.install_hardcover_cache_fake()
package.loaded["hardcover/lib/hardcover_api"] = { query = function() return nil end }
package.loaded["readhistory"] = { hist = {} }
package.loaded["readcollection"] = { coll = { favorites = {} }, default_collection_name = "favorites" }
package.loaded["bookinfomanager"] = { getBookInfo = function() return nil end }
package.loaded["logger"] = { dbg = function() end, info = function() end, warn = function() end, err = function() end }
package.loaded["ui/data/isolanguage"] = { getLocalizedLanguage = function(_s, iso3) return iso3 end }
local i18n = { gettext = function(s) return s end,
               ngettext = function(s, p, n) return n == 1 and s or p end }
package.loaded["bookshelf_i18n"], package.loaded["lib/bookshelf_i18n"] = i18n, i18n
-- No finished-books record here: the tally is live sidecars only.
package.loaded["lib/bookshelf_finished_ledger"] = {
    seen = function() end, knownMd5 = function() end,
    counted = function(live) return live end,
}

local settings
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(key, default)
        local v = settings["bookshelf_" .. key]
        if v == nil then return default end
        return v
    end,
    save = function() end, delete = function() end, flush = function() end,
    generation = function() return 1 end,
    isTrue = function(key) return settings["bookshelf_" .. key] == true end,
    nilOrTrue = function(key) return settings["bookshelf_" .. key] ~= false end,
}
_G.G_reader_settings = {
    readSetting = function(_s, key) return settings[key] end,
    isTrue = function(_s, key) return settings[key] == true end,
}

-- Sidecars, with a count of how many were opened: what a stored tally saves.
local sidecars, opened
package.loaded["docsettings"] = {
    open = function(_s, fp)
        opened = opened + 1
        return { readSetting = function(_d, key) return sidecars[fp] and sidecars[fp][key] end }
    end,
    findCustomCoverFile = function() return nil end,
    hasSidecarFile = function(_s, fp) return sidecars[fp] ~= nil end,
}

-- One fake file per cache path, so the walk and the tally stay apart.
local disk
package.loaded["persist"] = {
    new = function(_s, opts)
        local name = opts.path:match("([^/]+)$")
        return {
            load   = function() return disk[name] end,
            save   = function(_p, v) disk[name] = v; return true end,
            delete = function() disk[name] = nil; return true end,
        }
    end,
}
package.loaded["datastorage"] = {
    getDataDir     = function() return "/tmp/bookshelf-counts-test" end,
    getSettingsDir = function() return "/tmp/bookshelf-counts-test" end,
}
local TALLY = "bookshelf.finishedcount"

local tree, mtimes
package.loaded["libs/libkoreader-lfs"] = {
    mkdir = function() end,
    dir = function(path)
        local names, i = tree[path] or {}, 0
        return function() i = i + 1; return names[i] end
    end,
    attributes = function(fp, key)
        if key == "modification" then return mtimes[fp] or 0 end
        if key == "mode" then return tree[fp] and "directory" or "file" end
    end,
}

-- A restart: a new module over the same disk.
local function launch()
    opened = 0
    return dofile("lib/bookshelf_book_repository.lua")
end

local kindle
local function setup()
    disk = {}
    settings = { home_dir = "/home", bookshelf_latest_walk_depth = 3,
                 bookshelf_tabs = { { id = "all", source = { kind = "all" } } } }
    mtimes = { ["/home"] = 10 }
    tree = { ["/home"] = { ".", "..", "new.epub", "reading.epub", "done.epub" } }
    sidecars = {
        ["/home/reading.epub"] = { summary = { status = "reading" } },
        ["/home/done.epub"]    = { summary = { status = "complete" } },
    }
    kindle = nil
    package.loaded["lib/bookshelf_kindle_source"] = nil
end

local function counts(Repo) return Repo.countFinishedBooks(), Repo.countUnreadBooks() end

t.test("a restart takes both counts from the store, opening no sidecar", function()
    setup()
    local read, unread = counts(launch())
    eq(read, 1); eq(unread, 1)
    assert(opened > 0, "the fixture never read a sidecar")
    read, unread = counts(launch())
    eq(read, 1); eq(unread, 1)
    eq(opened, 0, "the second launch read the sidecars again")
end)

t.test("one pass answers both counts", function()
    setup()
    local Repo = launch()
    Repo.countUnreadBooks()
    local after_one = opened
    sidecars["/home/done.epub"] = nil    -- unannounced: only a second pass would see it
    eq(Repo.countFinishedBooks(), 1, "the finished count was tallied separately")
    eq(opened, after_one)
end)

t.test("a book copied in while KOReader was closed is counted at the next launch", function()
    setup()
    counts(launch())
    table.insert(tree["/home"], "copied.epub")
    mtimes["/home"] = 11
    eq(launch().countUnreadBooks(), 2, "the stored count hid a new book")
end)

t.test("and one copied in while the shelf is open, once the walk sees it", function()
    setup()
    local Repo = launch()
    eq(Repo.countUnreadBooks(), 1)
    table.insert(tree["/home"], "copied.epub")
    mtimes["/home"] = 11
    Repo.getAllFilepaths()               -- any shelf build
    eq(Repo.countUnreadBooks(), 2)
end)

t.test("marking a book finished moves both counts, across a restart too", function()
    setup()
    local Repo = launch()
    counts(Repo)
    sidecars["/home/new.epub"] = { summary = { status = "complete" } }
    Repo.invalidateProgressCache("/home/new.epub")
    local read, unread = counts(launch())
    eq(read, 2); eq(unread, 0)
end)

t.test("a tally from another library folder or depth is not used", function()
    setup()
    counts(launch())
    settings.home_dir = "/other"
    tree["/other"] = { ".", "..", "x.epub", "y.epub", "z.epub" }
    eq(launch().countUnreadBooks(), 3)
end)

t.test("a finished count stored by an older version is counted afresh", function()
    setup()
    disk[TALLY] = { value = 99, saved_at = os.time() }
    local read, unread = counts(launch())
    eq(read, 1); eq(unread, 1)
end)

t.test("Kindle books are added on top and never stored", function()
    setup()
    settings.bookshelf_tabs[2] = { id = "kindle", source = { kind = "kindle" } }
    kindle = { { filepath = "/k/1.kfx", title = "K1", _status = "unread" } }
    package.loaded["lib/bookshelf_kindle_source"] = {
        isAvailable = function() return true end,
        listBooks = function() return kindle end,
    }
    eq(launch().countUnreadBooks(), 2)
    eq(disk[TALLY].unread, 1, "a Kindle book went into the stored count")
    kindle = {}
    eq(launch().countUnreadBooks(), 1)
end)

t.done()
