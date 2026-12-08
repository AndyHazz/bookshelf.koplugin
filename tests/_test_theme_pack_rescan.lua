-- tests/_test_theme_pack_rescan.lua
-- Once the scan TTL lapses, a pack's theme folder is not listed again while
-- nothing it holds has changed: the folder's mtime and every file the scan
-- read are statted instead (Ornaments.listAll does the same for its
-- folders). A change to any of them, or a scan older than WINDOW_TTL,
-- lists the folder again.
package.path = "./?.lua;./?/init.lua;" .. package.path
package.loaded["logger"] = { dbg = function() end, info = function() end,
                             warn = function() end, err = function() end }
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

-- An in-memory folder tree: path -> { mode, mtime }.
local function memfs()
    local nodes, listings = {}, 0
    local fs = {}
    function fs.set(p, mode, mtime) nodes[p] = { mode = mode, mtime = mtime } end
    function fs.rm(p) nodes[p] = nil end
    function fs.listings() return listings end
    fs.attributes = function(p, attr)
        local n = nodes[p]
        if not n then return nil end
        if attr == "mode" then return n.mode end
        if attr == "modification" then return n.mtime end
        return nil
    end
    fs.dir = function(d)
        listings = listings + 1
        local names = { ".", ".." }
        for p in pairs(nodes) do
            local parent, name = p:match("^(.*)/([^/]+)$")
            if parent == d then names[#names + 1] = name end
        end
        local i = 0
        return function() i = i + 1; return names[i] end
    end
    return fs
end

local function setup()
    local fs = memfs()
    fs.set("/o", "directory", 1)
    fs.set("/o/A", "directory", 1)
    fs.set("/o/A/theme", "directory", 1)
    fs.set("/o/A/theme/wallpaper.png", "file", 1)
    fs.set("/o/A/theme/plank.middle.png", "file", 1)
    fs.set("/o/A/theme/colours.json", "file", 1)
    package.loaded["lib/bookshelf_theme_pack"] = nil
    local TP = dofile("lib/bookshelf_theme_pack.lua")
    TP._lfs = fs
    TP._orn = { dir = function() return "/o" end, listAll = function() return {}, { "A" } end,
                isPackOff = function() return false end, isOff = function() return false end,
                list = function() return {} end, listFor = function() return {} end }
    TP._decode = function() return {} end
    TP._store = { read = function() end, save = function() end, flush = function() end }
    local now = 100
    TP._clock = function() return now end
    TP.SCAN_TTL, TP.WINDOW_TTL = 15, 600
    local function at(s) now = s end
    TP.theme("A")
    eq(fs.listings(), 1, "the first read lists the folder")
    return TP, fs, at
end

t.test("within the scan TTL: no stat, no listing", function()
    local TP, fs, at = setup()
    at(110); TP.theme("A")
    eq(fs.listings(), 1)
end)

t.test("after the TTL, nothing changed: the last scan stands", function()
    local TP, fs, at = setup()
    local v = TP.theme("A")
    at(120); eq(TP.theme("A"), v, "the same answer")
    at(300); TP.theme("A")
    eq(fs.listings(), 1, "no listing while nothing changed")
end)

t.test("a stand restarts the scan TTL: no stats until it lapses again", function()
    local TP, fs, at = setup()
    at(120); TP.theme("A")
    local stats = 0
    local real = fs.attributes
    fs.attributes = function(...) stats = stats + 1; return real(...) end
    at(130); TP.theme("A")
    fs.attributes = real
    eq(stats, 0)
end)

t.test("a file the scan read with a new mtime: listed again", function()
    local TP, fs, at = setup()
    fs.set("/o/A/theme/colours.json", "file", 50)
    at(120); TP.theme("A")
    eq(fs.listings(), 2)
end)

t.test("a file deleted (no folder mtime change, as on Kindle FUSE): listed again", function()
    local TP, fs, at = setup()
    fs.rm("/o/A/theme/plank.middle.png")
    at(120); local v = TP.theme("A")
    eq(fs.listings(), 2); eq(#v.planks, 0)
end)

t.test("a file added (the folder's mtime moves): listed again", function()
    local TP, fs, at = setup()
    fs.set("/o/A/theme/wallpaper.dark.png", "file", 60)
    fs.set("/o/A/theme", "directory", 60)
    at(120); local v = TP.theme("A")
    eq(fs.listings(), 2); eq(v.wallpaper.dark, "wallpaper.dark.png")
end)

t.test("the theme folder's mtime changes: listed again", function()
    local TP, fs, at = setup()
    fs.set("/o/A/theme", "directory", 70)
    at(120); TP.theme("A")
    eq(fs.listings(), 2)
end)

t.test("a theme folder made after the scan: listed", function()
    local TP, fs, at = setup()
    fs.set("/o/B", "directory", 1)
    TP.theme("B")
    local n = fs.listings()
    fs.set("/o/B/theme", "directory", 80); fs.set("/o/B", "directory", 80)
    fs.set("/o/B/theme/wallpaper.png", "file", 80)
    at(120); local v = TP.theme("B")
    eq(fs.listings(), n + 1); eq(v.wallpaper.base, "wallpaper.png")
end)

t.test("outside the window: always listed again", function()
    local TP, fs, at = setup()
    at(120); TP.theme("A"); eq(fs.listings(), 1)
    at(100 + 600); TP.theme("A")
    eq(fs.listings(), 2, "600 s after the scan, even with nothing changed")
end)

t.test("a file changed in the scan's own second is not trusted", function()
    local TP, fs, at = setup()
    fs.set("/o/A/theme/colours.json", "file", 200)
    at(200); TP.invalidate(); TP.theme("A"); eq(fs.listings(), 2)
    at(220); TP.theme("A")
    eq(fs.listings(), 3, "an mtime the same second as the scan could hide a later write")
end)

t.test("FAT's 2 s mtimes: a file stamped one second before the scan is not trusted", function()
    local TP, fs, at = setup()
    -- A scan at odd second 201; colours.json reads 200 (FAT rounds down to
    -- an even second), and a second file arrives later in the same 2 s step:
    -- the folder's mtime stays 200 too.
    fs.set("/o/A/theme", "directory", 200)
    fs.set("/o/A/theme/colours.json", "file", 200)
    at(201); TP.invalidate(); TP.theme("A"); eq(fs.listings(), 2)
    fs.set("/o/A/theme/theme.json", "file", 200)
    at(220); TP.theme("A")
    eq(fs.listings(), 3, "the folder is listed again, so the new file is seen")
end)

t.test("invalidate() still forces a listing", function()
    local TP, fs, at = setup()
    TP.invalidate()
    at(101); TP.theme("A")
    eq(fs.listings(), 2)
end)

t.test("SCAN_TTL 0 (the tests' setting): every read lists", function()
    local TP, fs = setup()
    TP.SCAN_TTL = 0
    TP.theme("A"); TP.theme("A")
    eq(fs.listings(), 3)
end)

t.done()
