-- tests/_test_gallery_hidden.lua
-- On Android, Bookshelf's cache and settings folders sit in shared storage,
-- where the media scanner lists every folder of images in the gallery and in
-- every app's photo picker. The MangaDex cover cache (a folder per title,
-- named by its id) filled the picker on the maintainer's phone. A .nomedia
-- file hides a folder and everything under it; Paths.hideFromGallery() puts
-- one in each of Bookshelf's two folders, on Android only, and never in a
-- folder of the reader's own (books, downloads).
--
-- Usage (from plugin root): lua tests/_test_gallery_hidden.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local TMP = os.tmpname()
os.remove(TMP)
os.execute("mkdir -p '" .. TMP .. "'")

-- KOReader's lfs, on the real file system.
local function isDir(p) return os.execute("test -d '" .. p .. "'") == true or os.execute("test -d '" .. p .. "'") == 0 end
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(p, what)
        if isDir(p) then return (what == "mode") and "directory" or { mode = "directory" } end
        local f = io.open(p, "r")
        if f then f:close(); return (what == "mode") and "file" or { mode = "file" } end
        return nil
    end,
    mkdir = function(p) os.execute("mkdir '" .. p .. "' 2>/dev/null"); return true end,
}
package.loaded["datastorage"] = {
    getSettingsDir = function() return TMP .. "/koreader/settings" end,
    getDataDir = function() return TMP .. "/koreader" end,
}
local android = true
package.loaded["device"] = { isAndroid = function() return android end }
local warned = {}
package.loaded["logger"] = { warn = function(...) warned[#warned + 1] = table.concat({ ... }, " ") end,
                             info = function() end, dbg = function() end }
-- Every .nomedia anywhere under the fake KOReader folder.
local function allNomedia()
    local out, p = {}, io.popen("find '" .. TMP .. "' -name .nomedia | sort")
    for line in p:lines() do out[#out + 1] = line:sub(#TMP + 2) end
    p:close()
    return out
end

local function fresh()
    package.loaded["lib/bookshelf_paths"] = nil
    return require("lib/bookshelf_paths")
end
local function exists(p)
    local f = io.open(p, "r")
    if f then f:close() return true end
    return false
end
local function wipe() os.execute("rm -rf '" .. TMP .. "/koreader'") end

t.test("Android: a .nomedia in the cache and settings folders, made if need be", function()
    wipe(); android = true
    local P = fresh()
    P.hideFromGallery()
    -- Those two and nothing else: not KOReader's folders above them, not a
    -- folder of books or downloads.
    eq(table.concat(allNomedia(), " "), "koreader/cache/bookshelf/.nomedia koreader/settings/bookshelf/.nomedia")
end)

t.test("once a session: KOReader starts the plugin again for every book", function()
    wipe(); android = true
    local P = fresh()
    P.hideFromGallery()
    os.remove(TMP .. "/koreader/cache/bookshelf/.nomedia")
    P.hideFromGallery()
    assert(not exists(TMP .. "/koreader/cache/bookshelf/.nomedia"), "it ran again in the same session")
end)

t.test("Android: one already there is left as it is", function()
    wipe(); android = true
    os.execute("mkdir -p '" .. TMP .. "/koreader/cache/bookshelf'")
    local f = io.open(TMP .. "/koreader/cache/bookshelf/.nomedia", "w"); f:write("mine"); f:close()
    fresh().hideFromGallery()
    local g = io.open(TMP .. "/koreader/cache/bookshelf/.nomedia", "r")
    eq(g:read("*a"), "mine", "an existing .nomedia was rewritten")
    g:close()
    assert(exists(TMP .. "/koreader/settings/bookshelf/.nomedia"))
end)

t.test("not Android: nothing is written", function()
    wipe(); android = false
    fresh().hideFromGallery()
    assert(not exists(TMP .. "/koreader/cache/bookshelf/.nomedia"), "a .nomedia off Android")
    assert(not exists(TMP .. "/koreader/settings/bookshelf/.nomedia"))
end)

t.test("a folder that cannot be made is passed over, said in the log, and the other still hidden", function()
    for _i, case in ipairs({
        { blocked = "/koreader/cache/bookshelf", other = "/koreader/settings/bookshelf/.nomedia" },
        { blocked = "/koreader/settings/bookshelf", other = "/koreader/cache/bookshelf/.nomedia" },
    }) do
        wipe(); android = true; warned = {}
        -- A file where the folder should be.
        os.execute("mkdir -p '" .. TMP .. case.blocked:match("^(.*)/[^/]+$") .. "'")
        local f = io.open(TMP .. case.blocked, "w"); f:write("x"); f:close()
        local ok, err = pcall(function() fresh().hideFromGallery() end)
        assert(ok, tostring(err))
        assert(exists(TMP .. case.other), case.blocked .. " blocked, and the other folder went unhidden")
        assert(warned[1] and warned[1]:find(case.blocked .. "/.nomedia", 1, true), "a failed write left no trace")
    end
end)

t.test("the plugin's init calls it", function()
    local main = io.open("main.lua"):read("*a")
    local init = main:match("\nfunction Bookshelf:init%(%)\n(.-)\nend\n")
    assert(init, "Bookshelf:init moved")
    -- Comments out, so a commented-out call does not count.
    init = init:gsub("%-%-[^\n]*", "")
    assert(init:find('pcall(function() require("lib/bookshelf_paths").hideFromGallery() end)', 1, true),
        "Bookshelf:init does not hide the folders from the gallery")
end)

t.test("the plugin's own pictures ship with a .nomedia beside them", function()
    assert(exists("assets/.nomedia"), "assets/.nomedia is missing")
    local ga = io.open(".gitattributes"):read("*a")
    assert(ga:find("\nassets/%.nomedia%s+%-export%-ignore"), "the release zip leaves assets/.nomedia out")
end)

t.done()
os.execute("rm -rf '" .. TMP .. "'")
