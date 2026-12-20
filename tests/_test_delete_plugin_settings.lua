-- tests/_test_delete_plugin_settings.lua
-- Bookshelf:deletePluginSettings (main.lua), run against a temp folder: what
-- the plugin manager's "delete settings" removes, and what it leaves.
package.path = "./?.lua;./?/init.lua;" .. package.path

local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

local TMP = os.tmpname()
os.remove(TMP)
local SDIR, CDIR, FLAT = TMP .. "/settings/bookshelf", TMP .. "/cache/bookshelf", TMP .. "/settings"

local function sh(cmd) os.execute(cmd) end
local function exists(p)
    local f = io.open(p, "rb")
    if f then f:close() return true end
    return false
end
local function write(p)
    sh("mkdir -p '" .. p:match("^(.*)/") .. "'")
    local f = assert(io.open(p, "wb")); f:write("x"); f:close()
end

package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["lib/bookshelf_paths"] = {
    settingsDir = function() return SDIR end,
    cacheDir = function() return CDIR end,
}
package.loaded["datastorage"] = { getSettingsDir = function() return FLAT end }
package.loaded["ffi/util"] = { purgeDir = function(d) sh("rm -rf '" .. d .. "'") end }
-- KOReader's lfs, as much as the function asks of it.
package.loaded["libs/libkoreader-lfs"] = {
    mkdir = function(p) sh("mkdir '" .. p .. "' 2>/dev/null") return true end,
    attributes = function(p, what)
        local ok = os.execute("test -d '" .. p .. "'")
        local isdir = ok == true or ok == 0
        if what == "mode" then return isdir and "directory" or (exists(p) and "file" or nil) end
    end,
    dir = function(p)
        local names = {}
        local h = io.popen("ls -a '" .. p .. "'")
        for line in h:lines() do names[#names + 1] = line end
        h:close()
        local i = 0
        return function() i = i + 1 return names[i] end
    end,
}
local deleted_keys = {}
G_reader_settings = { delSetting = function(_s, k) deleted_keys[#deleted_keys + 1] = k end }

local main = io.open("main.lua"):read("*a")
local body = assert(main:match("function Bookshelf:deletePluginSettings%(%)(.-)\nend\n"), "function not found")
local chunk = assert((loadstring or load)("local Bookshelf = {}\nfunction Bookshelf:deletePluginSettings()"
    .. body .. "\nend\nreturn Bookshelf"))
local Bookshelf = chunk()

t.test("MangaDex: the databases, the index files and the sign-in go; mangadex.txt stays", function()
    sh("rm -rf '" .. TMP .. "'")
    local gone = {
        SDIR .. "/mangadex.sqlite3", SDIR .. "/mangadex.sqlite3-wal", SDIR .. "/mangadex.sqlite3-shm",
        SDIR .. "/mangadex_downloads.lua", SDIR .. "/mangadex_downloads.lua.tmp",
        SDIR .. "/mangadex_downloads.lua.migrated",
        SDIR .. "/mangadex_account.lua", SDIR .. "/mangadex_pending.lua",
        CDIR .. "/mangadex/mangadex_cache.sqlite3", CDIR .. "/mangadex/levels/x.lua",
    }
    for _i, p in ipairs(gone) do write(p) end
    write(SDIR .. "/mangadex.txt")
    write(SDIR .. "/wallpapers/w.jpg")
    Bookshelf:deletePluginSettings()
    for _i, p in ipairs(gone) do eq(exists(p), false, p .. " was left") end
    eq(exists(SDIR .. "/mangadex.txt"), true, "the reader's own mangadex.txt went")
    eq(exists(SDIR .. "/wallpapers/w.jpg"), true, "the reader's content went")
end)

t.test("the cache database goes by name where the cache folder cannot be purged", function()
    sh("rm -rf '" .. TMP .. "'")
    local real = package.loaded["ffi/util"]
    package.loaded["ffi/util"] = {}
    write(CDIR .. "/mangadex/mangadex_cache.sqlite3")
    write(CDIR .. "/mangadex/mangadex_cache.sqlite3-wal")
    Bookshelf:deletePluginSettings()
    package.loaded["ffi/util"] = real
    eq(exists(CDIR .. "/mangadex/mangadex_cache.sqlite3"), false)
    eq(exists(CDIR .. "/mangadex/mangadex_cache.sqlite3-wal"), false)
end)

t.test("the settings and stores from before still go", function()
    sh("rm -rf '" .. TMP .. "'")
    write(SDIR .. "/settings.lua"); write(SDIR .. "/book_facts.sqlite3")
    Bookshelf:deletePluginSettings()
    eq(exists(SDIR .. "/settings.lua"), false)
    eq(exists(SDIR .. "/book_facts.sqlite3"), false)
end)

t.test("MangaDex: a job finishing after the delete writes nothing back", function()
    sh("rm -rf '" .. TMP .. "'")
    local Store = require("lib/bookshelf_mangadex_store")
    Store._reset()
    Store.downloadCount()                     -- loaded this session
    Bookshelf:deletePluginSettings()
    write(TMP .. "/book.cbz")
    Store.addDownload({ id = "c1", chapter = "1" }, { id = "m1", title = "T" }, TMP .. "/book.cbz")
    eq(exists(SDIR .. "/mangadex_downloads.lua"), false, "the index came back")
    eq(exists(SDIR .. "/mangadex.sqlite3"), false, "the database came back")
    Store._reset()
end)

t.test("exit, sleep and power off close every database", function()
    for _i, ev in ipairs({ "onExit", "onSuspend", "onPowerOff", "onReboot", "onRestart" }) do
        assert(main:find("Bookshelf." .. ev .. " =", 1, true) or main:find("function Bookshelf:" .. ev .. "()", 1, true),
            ev .. " is not handled")
    end
    local closed = 0
    local mods = { "lib/bookshelf_mangadex_store", "lib/bookshelf_book_facts_db", "lib/bookshelf_opds_db" }
    local saved = {}
    for _i, m in ipairs(mods) do
        saved[m] = package.loaded[m]
        package.loaded[m] = { close = function() closed = closed + 1 end }
    end
    local stubs = { "lib/bookshelf_reader_park", "lib/bookshelf_render_guard", "lib/bookshelf_start_guard" }
    for _i, m in ipairs(stubs) do
        saved[m] = package.loaded[m]
        package.loaded[m] = { noteExit = function() end, clear = function() end, settle = function() end }
    end
    for _i, ev in ipairs({ "onSuspend", "onExit" }) do
        closed = 0
        local body = assert(main:match("function Bookshelf:" .. ev .. "%(%)(.-)\nend\n"))
        local chunk = assert((loadstring or load)("local Bookshelf = {}\nfunction Bookshelf:" .. ev .. "()" .. body
            .. "\nend\nreturn Bookshelf"))
        local B = chunk()
        local ret
        if ev == "onSuspend" then ret = B:onSuspend() else ret = B:onExit() end
        eq(closed, 3, ev .. ": MangaDex, book facts and OPDS databases closed")
        eq(ret, nil, ev .. ": the event was consumed")
    end
    for _i, m in ipairs(mods) do package.loaded[m] = saved[m] end
    for _i, m in ipairs(stubs) do package.loaded[m] = saved[m] end
end)

sh("rm -rf '" .. TMP .. "'")
t.done()
