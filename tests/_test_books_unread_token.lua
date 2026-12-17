-- tests/_test_books_unread_token.lua
-- Issue 652: %books_unread library-wide unread count token.
-- Covers token catalogue/expansion, CoverLabel.namesClock, Repo.countUnreadBooks
-- (walked + Kindle share, cache invalidation), and lazy device-state lookup.
--
-- Usage (from plugin root): lua tests/_test_books_unread_token.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local hccache = H.install_hardcover_cache_fake()
package.loaded["hardcover/lib/hardcover_api"] = { query = function() return nil end }
package.loaded["readhistory"] = { hist = {} }
package.loaded["readcollection"] = { coll = { favorites = {} }, default_collection_name = "favorites" }
package.loaded["bookinfomanager"] = {
    getBookInfo = function(_self, fp)
        return _G._test_bim_data and _G._test_bim_data[fp] or nil
    end,
}
package.loaded["docsettings"] = {
    open = function(_self, fp)
        return setmetatable({}, { __index = function(_, k)
            if k == "readSetting" then
                return function(_, key)
                    return _G._test_docsettings_data and _G._test_docsettings_data[fp]
                        and _G._test_docsettings_data[fp][key]
                end
            end
        end })
    end,
    findCustomCoverFile = function() return nil end,
    hasSidecarFile = function(_self, fp)
        return _G._test_docsettings_data and _G._test_docsettings_data[fp] ~= nil or false
    end,
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(fp, key)
        if key == "modification" then return _G._test_mtime and _G._test_mtime[fp] or 0 end
    end,
}
package.loaded["logger"] = { dbg = function() end, info = function() end, warn = function() end, err = function() end }
package.loaded["ui/data/isolanguage"] = {
    getLocalizedLanguage = function(_self, iso3) return iso3 end,
}
local _i18n = {
    gettext = function(s) return s end,
    ngettext = function(s, p, n) return n == 1 and s or p end,
}
package.loaded["bookshelf_i18n"] = _i18n
package.loaded["lib/bookshelf_i18n"] = _i18n
package.loaded["device"] = {
    getPowerDevice = function() return nil end,
    isKindle = function() return false end,
    hasNaturalLight = function() return false end,
    home_dir = "/",
}
package.loaded["datetime"] = {
    secondsToClockDuration = function(_fmt, s) return s and tostring(s) or "" end,
}
local _store_gen = 1
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(key, default)
        local v = _G._test_settings and _G._test_settings["bookshelf_" .. key]
        if v == nil then return default end
        return v
    end,
    save = function(key, value)
        _G._test_settings = _G._test_settings or {}
        _G._test_settings["bookshelf_" .. key] = value
        _store_gen = _store_gen + 1
    end,
    delete = function(key)
        if _G._test_settings then _G._test_settings["bookshelf_" .. key] = nil end
        _store_gen = _store_gen + 1
    end,
    flush = function() end,
    generation = function() return _store_gen end,
    isTrue = function(key) return _G._test_settings and _G._test_settings["bookshelf_" .. key] == true end,
    nilOrTrue = function(key)
        if not _G._test_settings then return true end
        local v = _G._test_settings["bookshelf_" .. key]
        return v == nil or v == true
    end,
}
_G.G_reader_settings = setmetatable({}, {
    __index = function(_, k)
        if k == "readSetting" then
            return function(_, key) return _G._test_settings and _G._test_settings[key] end
        end
        if k == "isTrue" then
            return function(_, key) return _G._test_settings and _G._test_settings[key] == true end
        end
        return nil
    end,
})

local Tokens = dofile("lib/bookshelf_tokens.lua")
local CoverLabel = dofile("lib/bookshelf_cover_label.lua")
local Repo = dofile("lib/bookshelf_book_repository.lua")

local function bookFixture()
    return {
        title = "Dune",
        author = "Frank Herbert",
        filepath = "/lib/dune.epub",
    }
end

local _walk_prev
local function setupWalk(files, docsettings_map, kindle_books)
    Repo.invalidateWalkCache()
    Repo.invalidateProgressCache()
    _G._test_bim_data = {}
    for _i, name in ipairs(files) do
        _G._test_bim_data["/lib/" .. name] = { title = name }
    end
    _G._test_settings = {
        home_dir = "/lib",
        bookshelf_latest_walk_depth = 1,
        bookshelf_tabs = kindle_books
            and { { id = "all", source = { kind = "all" } },
                  { id = "kindle", source = { kind = "kindle" } } }
            or  { { id = "all", source = { kind = "all" } } },
    }
    _G._test_docsettings_data = {}
    for name, val in pairs(docsettings_map or {}) do
        local fp = (name:sub(1, 1) == "/") and name or ("/lib/" .. name)
        _G._test_docsettings_data[fp] = val
    end
    if kindle_books then
        package.loaded["lib/bookshelf_kindle_source"] = {
            isAvailable = function() return true end,
            listBooks = function() return kindle_books end,
        }
    else
        package.loaded["lib/bookshelf_kindle_source"] = nil
    end
    local lfs_stub = package.loaded["libs/libkoreader-lfs"]
    _walk_prev = {
        dir = lfs_stub.dir,
        attributes = lfs_stub.attributes,
        sidecar = package.loaded["docsettings"].hasSidecarFile,
    }
    lfs_stub.dir = function(path)
        local entries = { ".", ".." }
        if path == "/lib" then
            for _i, name in ipairs(files) do entries[#entries + 1] = name end
        end
        local i = 0
        return function() i = i + 1; return entries[i] end
    end
    lfs_stub.attributes = function(_fp, key)
        if key == "mode" then return "file" end
        if key == "modification" then return 0 end
    end
    package.loaded["docsettings"].hasSidecarFile = function(_self, fp)
        return _G._test_docsettings_data[fp] ~= nil
    end
end

local function teardownWalk()
    local lfs_stub = package.loaded["libs/libkoreader-lfs"]
    lfs_stub.dir, lfs_stub.attributes = _walk_prev.dir, _walk_prev.attributes
    package.loaded["docsettings"].hasSidecarFile = _walk_prev.sidecar
    package.loaded["lib/bookshelf_kindle_source"] = nil
    _G._test_settings = {}
    _G._test_docsettings_data = nil
    _G._test_bim_data = nil
    Repo.invalidateWalkCache()
    Repo.invalidateProgressCache()
    hccache.clear()
end

t.test("%books_unread expands count, zero, nil, and conditionals; existing tokens unchanged", function()
    eq(Tokens.expand("%books_unread", bookFixture()), "")
    eq(Tokens.expand("%books_unread", bookFixture(), {}), "")
    eq(Tokens.expand("%books_unread", bookFixture(), { books_unread = 12 }), "12")
    eq(Tokens.expand("%books_unread", bookFixture(), { books_unread = 0 }), "0")
    eq(Tokens.expand("[if:books_unread]%books_unread unread[/if]", bookFixture(),
        { books_unread = 12 }), "12 unread")
    eq(Tokens.expand("[if:books_unread]%books_unread unread[/if]", bookFixture()), "")

    -- Negative / non-regression on sibling library counters
    local st = { books_read = 24, books_started = 30, books_unread = 12 }
    eq(Tokens.expand("%books_read|%books_finished|%books_started", bookFixture(), st), "24|24|30")
end)

t.test("%books_unread is in CATALOGUE under Progress and in CoverLabel.CLOCK_TOKENS", function()
    local found
    for _i, entry in ipairs(Tokens.CATALOGUE) do
        if entry.token == "%books_unread" then found = entry break end
    end
    assert(found, "%books_unread missing from Tokens.CATALOGUE")
    eq(found.category, "Progress")
    assert(CoverLabel.namesClock("%books_unread"), "%books_unread must be in CoverLabel.CLOCK_TOKENS")
    assert(CoverLabel.namesClock("[if:books_unread]x[/if]"), "conditional %books_unread must match namesClock")
end)

t.test("Repo.countUnreadBooks counts unread books + Kindle share and ignores other statuses", function()
    setupWalk({
        "unopened.epub",
        "marked_new.epub",
        "marked_unread.epub",
        "empty_sidecar.epub",
        "progress_no_status.epub",
        "reading.epub",
        "on_hold.epub",
        "abandoned.epub",
        "finished.epub",
        "complete.epub",
    }, {
        ["marked_new.epub"]         = { summary = { status = "new" } },
        ["marked_unread.epub"]      = { summary = { status = "unread" } },
        ["empty_sidecar.epub"]      = {},
        ["progress_no_status.epub"] = { percent_finished = 0.25 },
        ["reading.epub"]            = { summary = { status = "reading" } },
        ["on_hold.epub"]            = { summary = { status = "on_hold" } },
        ["abandoned.epub"]          = { summary = { status = "abandoned" } },
        ["finished.epub"]           = { summary = { status = "finished" } },
        ["complete.epub"]           = { summary = { status = "complete" } },
    }, {
        { filepath = "/k/k1.kfx", title = "K1", _status = "unread" },
        { filepath = "/k/k2.kfx", title = "K2" }, -- defaults to unread in _librarySourceStatusCounts
        { filepath = "/k/k3.kfx", title = "K3", _status = "reading" },
        { filepath = "/k/k4.kfx", title = "K4", _status = "finished" },
    })

    -- Walked unread: unopened + marked_new + marked_unread + empty_sidecar = 4
    -- (progress_no_status is treated as reading by readProgress)
    -- Kindle unread: k1 + k2 = 2
    eq(Repo.countUnreadBooks(), 6, "expected 4 walked + 2 Kindle unread books")
    eq(Repo.countFinishedBooks(), 3, "countFinishedBooks must stay 2 walked + 1 Kindle")
    teardownWalk()
end)

t.test("Repo.countUnreadBooks caches walked count until invalidated, but reflects Kindle changes immediately", function()
    setupWalk({ "a.epub", "b.epub" }, {
        ["a.epub"] = { summary = { status = "reading" } },
    }, {
        { filepath = "/k/k1.kfx", title = "K1", _status = "unread" },
    })
    eq(Repo.countUnreadBooks(), 2, "1 walked + 1 Kindle")

    -- Mutate walked book without invalidating: walked TTL cache stays 1
    _G._test_docsettings_data["/lib/b.epub"] = { summary = { status = "reading" } }
    eq(Repo.countUnreadBooks(), 2, "walked unread count must stay cached until invalidated")

    -- Mutate Kindle catalogue without invalidating: Kindle share updates at once
    package.loaded["lib/bookshelf_kindle_source"] = {
        isAvailable = function() return true end,
        listBooks = function() return {} end,
    }
    eq(Repo.countUnreadBooks(), 1, "Kindle share must be computed per call, not cached")

    -- Invalidate progress cache -> recomputes walked count to 0
    Repo.invalidateProgressCache("/lib/b.epub")
    eq(Repo.countUnreadBooks(), 0, "invalidateProgressCache must drop unread count cache")

    -- Add a new unopened file + invalidate walk cache -> counts new book
    setupWalk({ "a.epub", "b.epub", "c.epub" }, {
        ["a.epub"] = { summary = { status = "reading" } },
        ["b.epub"] = { summary = { status = "reading" } },
    })
    eq(Repo.countUnreadBooks(), 1, "walk invalidation must recount newly added unread book")
    teardownWalk()
end)

t.test("BookshelfWidget LAZY device state resolves books_unread only when accessed", function()
    local widget_src = assert(io.open("lib/bookshelf_widget.lua")):read("*a")
    local lazy_block = widget_src:match("(local LAZY = %b{})")
    assert(lazy_block, "LAZY table not found in lib/bookshelf_widget.lua")
    local fn = assert((_G.loadstring or load)(lazy_block .. "\nreturn LAZY", "lazy"))
    local LAZY = fn()
    eq(LAZY.books_unread, "countUnreadBooks", "LAZY.books_unread must map to countUnreadBooks")

    local unread_calls, read_calls = 0, 0
    local fake_repo = {
        countUnreadBooks = function() unread_calls = unread_calls + 1; return 9 end,
        countFinishedBooks = function() read_calls = read_calls + 1; return 4 end,
    }
    local state = {}
    setmetatable(state, { __index = function(tbl, k)
        local m = LAZY[k]
        if not m then return nil end
        local v = fake_repo[m]()
        if v ~= nil then rawset(tbl, k, v) end
        return v
    end })

    -- Negative: template without %books_unread must NOT touch countUnreadBooks
    eq(Tokens.expand("%title — %books_read", bookFixture(), state), "Dune — 4")
    eq(read_calls, 1)
    eq(unread_calls, 0, "countUnreadBooks must stay lazy when %books_unread is unused")

    -- Positive: accessing %books_unread computes once and caches on state
    eq(Tokens.expand("%books_unread unread", bookFixture(), state), "9 unread")
    eq(Tokens.expand("%books_unread", bookFixture(), state), "9")
    eq(unread_calls, 1, "countUnreadBooks should compute once and cache on state")
end)

t.done()
