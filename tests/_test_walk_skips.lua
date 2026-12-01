-- tests/_test_walk_skips.lua
-- Issue 590: with the home folder at the top of the device, the library walk
-- statted every file of KOReader's own installation, the system's folders
-- and every book's .sdr; and KOReader's settings live in its own folder
-- there, so each settings save moved a walked folder's mtime and the next
-- shelf walked the whole device again. The walk passes a .sdr or a plainly
-- non-book file by its name, and inside KOReader's data folder it skips
-- KOReader's own folders by name and never records the data folder's own
-- mtime (the settings saves move it). Books kept in a folder of their own
-- there -- KOReader's News downloader saves to koreader/news by default --
-- are still found: 6.4.0 skipped the whole data folder and lost them.
--
-- Drives the real walkBooks, lifted out of the repository by name, over a
-- fake file system that counts its stats.
package.path = "./?.lua;./?/init.lua;" .. package.path

local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local src = io.open("lib/bookshelf_book_repository.lua"):read("*a")

local WALK = assert(src:match("\nlocal function walkBooks%(root, depth, out, current_depth, dirs, listings%)\n(.-)\nend\n"),
    "walkBooks moved")
-- The real _skipDir and its alias table, over this file's SYSTEM_DIR_NAMES.
local ALIAS_SRC = assert(src:match("\nlocal ALIAS_DIRS = (%b{})"), "ALIAS_DIRS moved")
local SKIP_SRC = assert(src:match("\nlocal function _skipDir%(parent, entry%)\n(.-)\nend\n"), "_skipDir moved")
local function skipDir(system)
    local env = setmetatable({ SYSTEM_DIR_NAMES = system,
        ALIAS_DIRS = assert(load("return " .. ALIAS_SRC))() }, { __index = _G })
    local code = "return function(parent, entry)\n" .. SKIP_SRC .. "\nend"
    local f
    if setfenv then f = assert(loadstring(code)); setfenv(f, env)
    else f = assert(load(code, "skip", "t", env)) end
    return f()
end
local SUPPORTED = { epub = true, pdf = true, html = true, cbz = true }

-- tree: path -> { names } for folders; anything else is a file.
local function fs(tree)
    local stats = {}
    local lfs = {
        dir = function(p)
            local names = tree[p]
            if not names then error("not a folder: " .. p) end
            local i = 0
            return function() i = i + 1; return names[i] end, {}
        end,
        attributes = function(p, key)
            stats[#stats + 1] = p
            local mode = tree[p] and "directory" or "file"
            if key then return key == "mode" and mode or 0 end
            return { mode = mode, modification = 1, size = 1 }
        end,
    }
    return lfs, stats
end

local function walk(tree, root, data_dir, depth)
    local lfs, stats = fs(tree)
    local Repo = {
        _NOT_BOOK_EXT = assert(load("return " .. assert(src:match("Repo%._NOT_BOOK_EXT = (%b{})"))))(),
        _KO_OWN_DIRS = assert(load("return " .. assert(src:match("Repo%._KO_OWN_DIRS = (%b{})"))))(),
        _koreaderDataDir = function() return data_dir end,
    }
    local env = setmetatable({
        Repo = Repo,
        SYSTEM_DIR_NAMES = { proc = true },
        _skipDir = skipDir({ proc = true }),
        _joinPath = function(a, b) return a .. "/" .. b end,
        _supportedExt = function(name)
            local e = name:match("%.([^.]+)$")
            return e and SUPPORTED[e:lower()] and e:lower() or nil
        end,
        walkBooks = nil,
        logger = { warn = function() end },
        require = function(n) if n == "libs/libkoreader-lfs" then return lfs end return require(n) end,
    }, { __index = _G })
    local f
    if setfenv then
        f = assert(loadstring("return function(root, depth, out, current_depth, dirs, listings)\n" .. WALK .. "\nend"))
        setfenv(f, env)
    else
        f = assert(load("return function(root, depth, out, current_depth, dirs, listings)\n" .. WALK .. "\nend", "walk", "t", env))
    end
    local fn = f()
    env.walkBooks = fn
    local out, dirs = {}, {}
    fn(root, depth or 5, out, 0, dirs, {})
    local found = {}
    for _i, b in ipairs(out) do found[#found + 1] = b.fp end
    table.sort(found)
    return found, stats, dirs
end

local DEVICE = {
    ["/r"] = { "Books", "applications", "Photos.jpg" },
    ["/r/Books"] = { "A.epub", "A.sdr", "cover.jpg", "metadata.opf", "B.pdf", "Vol.2" },
    ["/r/Books/A.sdr"] = { "metadata.epub.lua" },
    ["/r/Books/Vol.2"] = { "C.epub" },
    ["/r/applications"] = { "koreader", "other" },
    ["/r/applications/koreader"] = { "settings", "reader.lua", "libs", "news", "books", "plugins", "cache", "docsettings" },
    ["/r/applications/koreader/settings"] = { "settings.reader.lua", "old.epub" },
    ["/r/applications/koreader/libs"] = { "libz.so" },
    ["/r/applications/koreader/news"] = { "Feed.epub" },
    ["/r/applications/koreader/books"] = { "Mine.epub" },
    ["/r/applications/koreader/plugins"] = { "x.koplugin" },
    ["/r/applications/koreader/plugins/x.koplugin"] = { "help.html" },
    ["/r/applications/koreader/cache"] = { "page.html" },
    ["/r/applications/koreader/docsettings"] = { "r" },
    ["/r/applications/koreader/docsettings/r"] = { "Books" },
    ["/r/applications/koreader/docsettings/r/Books"] = { "A.sdr" },
    ["/r/applications/other"] = { "manual.pdf" },
}

t.test("books in KOReader's folder are found; KOReader's own folders are never opened", function()
    local found, stats = walk(DEVICE, "/r", "/r/applications/koreader")
    eq(table.concat(found, " "), "/r/Books/A.epub /r/Books/B.pdf /r/Books/Vol.2/C.epub "
        .. "/r/applications/koreader/books/Mine.epub /r/applications/koreader/news/Feed.epub "
        .. "/r/applications/other/manual.pdf")
    for _i, own in ipairs({ "settings", "libs", "plugins", "cache", "docsettings" }) do
        local p = "/r/applications/koreader/" .. own
        for _j, s in ipairs(stats) do
            assert(s ~= p and not s:find(p .. "/", 1, true), "walked into KOReader's " .. own .. ": " .. s)
        end
    end
end)

t.test("a settings save in KOReader's folder does not make the walk stale", function()
    local _found, _stats, dirs = walk(DEVICE, "/r", "/r/applications/koreader")
    eq(dirs["/r/applications/koreader"], nil)
    assert(dirs["/r/applications/koreader/news"], "a new article in koreader/news would go unseen")
    assert(dirs["/r/Books"], "the ordinary folders are still tracked")
end)

t.test("a .sdr and a plainly non-book file cost no stat; a folder with a dot in its name still does", function()
    local _found, stats = walk(DEVICE, "/r", "/r/applications/koreader")
    local seen = {}
    for _i, p in ipairs(stats) do seen[p] = true end
    for _i, p in ipairs({ "/r/Books/A.sdr", "/r/Books/cover.jpg", "/r/Books/metadata.opf", "/r/Photos.jpg" }) do
        assert(not seen[p], "statted " .. p)
    end
    assert(seen["/r/Books/Vol.2"], "a folder named with a dot was passed over")
end)

t.test("a home folder that IS KOReader's folder: its mtime is not tracked, its books are found", function()
    local cw = assert(src:match("\nlocal function cachedWalk%(home, depth%)\n(.-)\nend\n"), "cachedWalk moved")
    assert(cw:find("if root_m and not (ko_dir and home:gsub(\"/+$\", \"\") == ko_dir) then", 1, true),
        "home = KOReader's folder records its mtime, so every settings save re-walks")
    local tree = {
        ["/k"] = { "news", "settings" },
        ["/k/news"] = { "F.epub" },
        ["/k/settings"] = { "x.epub" },
    }
    local found = walk(tree, "/k", "/k")
    eq(table.concat(found, " "), "/k/news/F.epub")
end)

t.test("a home folder inside KOReader's still walks its books", function()
    local tree = {
        ["/k"] = { "books" },
        ["/k/books"] = { "D.epub" },
    }
    local found = walk(tree, "/k/books", "/k")
    eq(found[1], "/k/books/D.epub")
end)

t.test("a never-opened book is answered from the folder listings, and a close drops its folder's", function()
    local R = src
    local has = assert(R:match("\nlocal function _hasSidecar%(filepath%)\n(.-)\nend\n"))
    assert(has:find("if Repo._historyDirAbsent() and not _customMetaPossible(filepath) then", 1, true),
        "every never-opened book is statted in each metadata location")
    assert(R:find("            _dir_entry_cache[parent] = nil", 1, true),
        "a book opened for the first time keeps reading as never opened (its folder's listing is stale)")
end)

t.test("a home folder of /mnt on a Kindle finds each book once, not again under base-us (619)", function()
    local tree = {
        ["/mnt"] = { "us", "base-us", "proc" },
        ["/mnt/us"] = { "documents" },
        ["/mnt/us/documents"] = { "a.epub" },
        ["/mnt/base-us"] = { "documents" },
        ["/mnt/base-us/documents"] = { "a.epub" },
        ["/mnt/proc"] = {},
    }
    local found = walk(tree, "/mnt")
    eq(#found, 1); eq(found[1], "/mnt/us/documents/a.epub")
    local skip = skipDir({})
    eq(skip("/mnt/", "base-us"), true, "a trailing slash on the parent too")
    eq(skip("/", "base-us"), false)
    -- Only that exact folder: a base-us anywhere else is someone's own.
    local mine = { ["/books"] = { "base-us" }, ["/books/base-us"] = { "b.epub" } }
    eq(#walk(mine, "/books"), 1)
end)

-- GitHub issue 632: a Folder shelf on Spines takes its books from the
-- library's walk when its folder is inside the library, and the walk never
-- reaches some folders there: KOReader's own (Tomedown exports highlights to
-- koreader/clipboard/tomedown), hidden ones (Kobo's .adds), deeper ones. The
-- shelf came up empty. _walkReaches says whether the walk gets there, and it
-- must agree with the walk itself.
local REACH = assert(src:match("\nfunction Repo%._walkReaches%(lib_root, root, depth%)\n(.-)\nend\n"),
    "Repo._walkReaches moved")
local function reaches(lib_root, root, depth, data_dir)
    local env = setmetatable({
        _skipDir = skipDir({ proc = true }),
        Repo = { _KO_OWN_DIRS = assert(load("return " .. assert(src:match("Repo%._KO_OWN_DIRS = (%b{})"))))(),
                 _koreaderDataDir = function() return data_dir end },
    }, { __index = _G })
    local code = "return function(lib_root, root, depth)\n" .. REACH .. "\nend"
    local f
    if setfenv then f = assert(loadstring(code)); setfenv(f, env)
    else f = assert(load(code, "reach", "t", env)) end
    return f()(lib_root, root, depth)
end

t.test("a folder the library walk passes over is walked for itself (632)", function()
    local tree = {
        ["/m"] = { "koreader", ".adds", "Books" },
        ["/m/koreader"] = { "clipboard", "news" },
        ["/m/koreader/clipboard"] = { "tomedown" },
        ["/m/koreader/clipboard/tomedown"] = { "a.html" },
        ["/m/koreader/news"] = { "n.html" },
        ["/m/.adds"] = { "x" },
        ["/m/.adds/x"] = { "h.epub" },
        ["/m/Books"] = { "Deep" },
        ["/m/Books/Deep"] = { "Deeper", "c.epub" },
        ["/m/Books/Deep/Deeper"] = { "d.epub" },
    }
    local found = {}
    for _i, fp in ipairs(walk(tree, "/m", "/m/koreader", 2)) do found[fp] = true end
    local cases = {
        { "/m/koreader/clipboard/tomedown", "/m/koreader/clipboard/tomedown/a.html" },
        { "/m/koreader/news", "/m/koreader/news/n.html" },
        { "/m/.adds/x", "/m/.adds/x/h.epub" },
        { "/m/Books/Deep", "/m/Books/Deep/c.epub" },
        { "/m/Books/Deep/Deeper", "/m/Books/Deep/Deeper/d.epub" },
    }
    for _i, c in ipairs(cases) do
        eq(reaches("/m", c[1], 2, "/m/koreader"), found[c[2]] == true, c[1])
    end
    eq(reaches("/m", "/m/koreader/clipboard/tomedown", 2, "/m/koreader"), false, "Tomedown's folder")
    eq(reaches("/m", "/m/koreader/news", 2, "/m/koreader"), true, "the News folder is walked")
    eq(reaches("/m", "/m/koreader/clipboard", 5, nil), true, "outside the data folder a clipboard is anyone's")
    local fs_src = src:match("\nfunction Repo%.getFolderSections%(.-\nend\n")
    assert(fs_src:find("and Repo._walkReaches(lr, root, depth) then", 1, true),
        "a Folder shelf still takes the library walk wherever its folder is")
end)

t.done()
