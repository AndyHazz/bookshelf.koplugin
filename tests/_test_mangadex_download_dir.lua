-- tests/_test_mangadex_download_dir.lua
-- A MangaDex download makes its folders itself (the download folder, the
-- title's folder, a hidden work folder for the pages). One that could not
-- be made said only "Could not create the download folder.": a PocketBook
-- reader downloading to the SD card (/mnt/ext2) got that, and nothing said
-- which folder or why. mkdir now names the first folder it could not make
-- and the system's reason, and a download hands both back with "no_dir".
package.path = "./?.lua;./?/init.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, dbg = function() end }
local helpers = dofile("tests/_helpers.lua")
local t, eq = helpers.runner(), helpers.eq

-- A filesystem of folders only: dirs holds the ones there; refuse[path]
-- makes that folder's mkdir fail with the reason given, as lfs.mkdir does
-- (nil, the system's message, errno). A folder whose parent is missing
-- fails as the system would, and so does an empty path. Paths are read as
-- the system reads them: a doubled slash is one, and a trailing slash names
-- the same folder.
local dirs, refuse, made = {}, {}, {}
local function sys(p)
    return (p:gsub("/+", "/"):gsub("(.)/$", "%1"))
end
local LFS = {
    attributes = function(p, what)
        p = sys(p)
        if dirs[p] then return what == "mode" and "directory" or { mode = "directory" } end
        return nil, p .. ": No such file or directory"
    end,
    mkdir = function(asked)
        made[#made + 1] = asked
        local p = sys(asked)
        if p == "" then return nil, "No such file or directory", 2 end
        if refuse[p] then
            if type(refuse[p]) == "function" then return refuse[p](p) end
            return nil, refuse[p], 30
        end
        if dirs[p] then return nil, "File exists", 17 end
        local parent = p:match("^(.*)/[^/]+$")
        if parent and parent ~= "" and not dirs[parent] then return nil, "No such file or directory", 2 end
        dirs[p] = true
        return true
    end,
}
package.loaded["libs/libkoreader-lfs"] = LFS

local Work = require("lib/bookshelf_mangadex_work")

local function fs(list)
    dirs, refuse, made = {}, {}, {}
    for _i, p in ipairs(list) do dirs[p] = true end
end

local CARD = "/mnt/ext2/eBooks/MangaDex"
local TITLE = CARD .. "/Solo Leveling"

t.test("a folder already there is made, and nothing is asked of the system", function()
    fs({ "/mnt", "/mnt/ext2", "/mnt/ext2/eBooks", CARD, TITLE })
    eq(Work._mkdir(TITLE), true)
    eq(#made, 0)
end)

t.test("missing folders are made from the top down, as before", function()
    fs({ "/mnt", "/mnt/ext2", "/mnt/ext2/eBooks" })
    eq(Work._mkdir(TITLE), true)
    eq(made, { CARD, TITLE })
    assert(dirs[TITLE], "made")
end)

t.test("a folder that cannot be made names itself and the system's reason", function()
    fs({ "/mnt", "/mnt/ext2", "/mnt/ext2/eBooks", CARD })
    refuse[TITLE] = "Permission denied"
    local ok, dir, why = Work._mkdir(TITLE)
    eq(ok, nil)
    eq(dir, TITLE)
    eq(why, "Permission denied")
end)

-- The card not mounted, or mounted read-only: the first folder that could
-- not be made is named, not the title folder that failed after it for want
-- of a parent.
t.test("a parent that cannot be made is the one named, not the folder asked for", function()
    fs({ "/mnt" })
    refuse["/mnt/ext2"] = "Read-only file system"
    local ok, dir, why = Work._mkdir(TITLE)
    eq(ok, nil)
    eq(dir, "/mnt/ext2")
    eq(why, "Read-only file system")
end)

t.test("a parent the system refused but that is there after all does not count", function()
    -- Another task made it between the look and the mkdir: "File exists".
    fs({ "/mnt", "/mnt/ext2", "/mnt/ext2/eBooks" })
    refuse[CARD] = function(p) dirs[p] = true return nil, "File exists", 17 end
    refuse[TITLE] = "No space left on device"
    local ok, dir, why = Work._mkdir(TITLE)
    eq(ok, nil)
    eq(dir, TITLE)
    eq(why, "No space left on device")
    refuse[TITLE] = function(p) dirs[p] = true return nil, "File exists", 17 end
    eq(Work._mkdir(TITLE), true)
end)

t.test("a parent that fails does not stop the folder asked for from being tried", function()
    -- As before: what the climb meets on its way up does not decide, the
    -- folder's own mkdir does.
    fs({ "/mnt", "/mnt/ext2", "/mnt/ext2/eBooks" })
    refuse[CARD] = "Operation not permitted"
    local real = LFS.mkdir
    LFS.mkdir = function(p)
        if p == TITLE then made[#made + 1] = p; dirs[p] = true; return true end
        return real(p)
    end
    local ok = Work._mkdir(TITLE)
    LFS.mkdir = real
    eq(ok, true)
end)

-- A home folder set by hand can end in a slash, so the default download
-- folder ("<home>/MangaDex") holds a "//". The climb must carry on past it
-- to the first folder missing, here the card's mount point, not stop at the
-- level that ends in the slash.
t.test("a doubled slash does not stop the climb short of the first folder missing", function()
    fs({ "/mnt" })
    refuse["/mnt/ext2"] = "Read-only file system"
    local ok, dir, why = Work._mkdir("/mnt/ext2/eBooks//MangaDex/Solo Leveling")
    eq(ok, nil)
    eq(dir, "/mnt/ext2")
    eq(why, "Read-only file system")
    ok, dir, why = Work._mkdir("/mnt/ext2/eBooks/")
    eq(ok, nil)
    eq(dir, "/mnt/ext2", "a trailing slash climbs as well")
    eq(why, "Read-only file system")
end)

t.test("doubled and trailing slashes still make every folder, and the root is there", function()
    fs({ "/", "/mnt", "/mnt/ext2" })
    eq(Work._mkdir("/mnt/ext2//eBooks//MangaDex/"), true)
    assert(dirs["/mnt/ext2/eBooks"] and dirs["/mnt/ext2/eBooks/MangaDex"], "made")
    eq(Work._mkdir("/mnt/ext2/eBooks/MangaDex//"), true)
    -- The root keeps its slash: stripped to "", it would be no folder at all.
    made = {}
    eq(Work._mkdir("/"), true)
    eq(Work._mkdir("//"), true)
    eq(made, {}, "the system was asked to make the root")
end)

t.test("without lfs, the folder asked for is named, with no reason", function()
    package.loaded["libs/libkoreader-lfs"] = nil
    package.preload["libs/libkoreader-lfs"] = function() error("no lfs here") end
    local real_exec = os.execute
    local ran
    os.execute = function(cmd) ran = cmd; return nil, "exit", 1 end
    local ok, dir, why = Work._mkdir(TITLE)
    os.execute = function(cmd) ran = cmd; return 0 end
    local ok2 = Work._mkdir(TITLE)
    os.execute = real_exec
    package.preload["libs/libkoreader-lfs"] = nil
    package.loaded["libs/libkoreader-lfs"] = LFS
    eq(ok, nil)
    eq(dir, TITLE)
    eq(why, nil)
    eq(ok2, true)
    assert(ran and ran:find("mkdir -p", 1, true) and ran:find(TITLE, 1, true), tostring(ran))
end)

t.test("a chapter whose folder cannot be made says no_dir, which folder and why", function()
    fs({ "/mnt" })
    refuse["/mnt/ext2"] = "Read-only file system"
    local res, err, detail = Work.download({ chapter = { id = "c1" }, manga = {}, dir = TITLE,
                                             file_name = "x.cbz" })
    eq(res, nil)
    eq(err, "no_dir")
    eq(detail, { dir = "/mnt/ext2", reason = "Read-only file system" })
end)

t.test("a chapter whose hidden work folder cannot be made names that folder", function()
    fs({ "/mnt", "/mnt/ext2", "/mnt/ext2/eBooks", CARD, TITLE })
    local work = TITLE .. "/.mangadex-c1.part"
    refuse[work] = "Too many open files"
    local res, err, detail = Work.download({ chapter = { id = "c1" }, manga = {}, dir = TITLE,
                                             file_name = "x.cbz" })
    eq(res, nil)
    eq(err, "no_dir")
    eq(detail, { dir = work, reason = "Too many open files" })
end)

t.test("a volume whose folder or work folder cannot be made says which and why", function()
    local args = { chapters = { { id = "c1", pages = 3 } }, manga = { id = "m1" }, volume = "2",
                   dir = TITLE, file_name = "v.cbz" }
    fs({ "/mnt", "/mnt/ext2", "/mnt/ext2/eBooks" })
    refuse[CARD] = "Permission denied"
    local res, err, detail = Work.download_volume(args)
    eq(res, nil)
    eq(err, "no_dir")
    eq(detail, { dir = CARD, reason = "Permission denied" })
    fs({ "/mnt", "/mnt/ext2", "/mnt/ext2/eBooks", CARD, TITLE })
    local work = TITLE .. "/.mangadex-vol-m1-2.part"
    refuse[work] = "Read-only file system"
    res, err, detail = Work.download_volume(args)
    eq(err, "no_dir")
    eq(detail, { dir = work, reason = "Read-only file system" })
end)

t.done()
