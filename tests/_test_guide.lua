-- tests/_test_guide.lua
-- Online tools > Bookshelf guide: the docs site's offline bundle, fetched
-- only when asked, unpacked beside the guide already there and swapped in
-- whole; a failed or hostile download leaves the old guide as it was.
--
-- A real temp folder; lfs is a few shell calls (the module makes few), the
-- zip reader a fake that hands out entries from a table.
--
-- Usage (from plugin root): lua tests/_test_guide.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local function sh(cmd) local r = os.execute(cmd); return r == true or r == 0 end
local root = os.tmpname()
os.remove(root)
sh("mkdir -p " .. q(root))

package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(p, what)
        local mode = sh("test -d " .. q(p)) and "directory" or (sh("test -f " .. q(p)) and "file") or nil
        if not mode then return nil end
        if what == "mode" then return mode end
        if what == "size" then
            local f = io.open(p, "rb"); local n = f:seek("end"); f:close(); return n
        end
        return { mode = mode }
    end,
    mkdir = function(p) return sh("mkdir " .. q(p)) end,
    rmdir = function(p) return sh("rmdir " .. q(p)) end,
    dir = function(p)
        local h = io.popen("ls -A " .. q(p)); local names = {}
        for l in h:lines() do names[#names + 1] = l end
        h:close()
        local i = 0
        return function() i = i + 1; return names[i] end, nil
    end,
}
package.loaded["lib/bookshelf_paths"] = { cacheDir = function() return root .. "/cache" end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ffi/util"] = { template = function(s, ...)
    local a = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
end }
local json = {}
function json.encode(v)
    local function enc(x)
        if type(x) == "table" then
            if #x > 0 or next(x) == nil then
                local o = {}; for _i, y in ipairs(x) do o[#o + 1] = enc(y) end
                return "[" .. table.concat(o, ",") .. "]"
            end
            local o = {}; for k, y in pairs(x) do o[#o + 1] = string.format("%q:%s", k, enc(y)) end
            return "{" .. table.concat(o, ",") .. "}"
        elseif type(x) == "string" then return string.format("%q", x)
        else return tostring(x) end
    end
    return enc(v)
end
-- The bundle's guide.json is only ever written by these tests, so a decoder
-- that reads back what json.encode wrote is enough.
local stored = {}
function json.decode(s)
    if stored[s] then return stored[s] end
    error("not json")
end
package.loaded["json"] = json

-- The fake network: guide.json at the site, and the zip it names.
local remote_head, zips, fetched = nil, {}, {}
package.loaded["lib/bookshelf_http"] = {
    getJSON = function(url) fetched[#fetched + 1] = url; return remote_head end,
    downloadFile = function(url, path)
        fetched[#fetched + 1] = url
        local z = zips.current
        if not z then return false, "HTTP 404" end
        local f = io.open(path, "wb")
        f:write("PK\3\4" .. z.marker .. string.rep("x", z.size - 4 - #z.marker))
        f:close()
        return true
    end,
}

local G = dofile("lib/bookshelf_guide.lua")
G._base = "http://docs.test/"

-- A zip reader over a table: { {path=, mode=, data=, link=} }.
G._open = function(path)
    local f = io.open(path, "rb"); local s = f:read("*a"); f:close()
    local z
    for _k, v in pairs(zips) do if s:find(v.marker, 1, true) then z = v end end
    local entries, i = z.entries, 0
    local r = {}
    function r:iterate()
        i = 0
        return function()
            i = i + 1
            local e = entries[i]
            if not e then return nil end
            r.left = e.data
            return { path = e.path, mode = e.mode or "file", link = e.link }
        end
    end
    function r:read(max)
        local out = (r.left or ""):sub(1, max); r.left = (r.left or ""):sub(max + 1); return out
    end
    function r:close() end
    return r
end

local function guideJson(id, extra)
    local g = { format = 1, id = id, home = "index.html", date = "2026-12-15T23:29:29Z",
        nav = { { title = "Home", page = "index.html" } }, pages = { ["index.html"] = { title = "Home", toc = {} } } }
    for k, v in pairs(extra or {}) do g[k] = v end
    local s = json.encode(g)
    stored[s] = g
    return s
end

local function makeZip(id, entries)
    local z = { marker = "<" .. id .. ">", size = 1000, entries = entries }
    zips[id] = z
    return z
end

local function goodZip(id)
    return makeZip(id, {
        { path = "guide.json", data = guideJson(id) },
        { path = "style.css", data = "body{}" },
        { path = "pages/", mode = "directory" },
        { path = "pages/index.html", data = "<h1>" .. id .. "</h1>" },
        { path = "img/a1.jpg", data = "jpg" },
    })
end

local function read(p) local f = io.open(p, "rb"); if not f then return nil end; local s = f:read("*a"); f:close(); return s end

t.test("nothing is on the device until asked, and nothing is fetched by looking", function()
    fetched = {}
    eq(G.installed(), nil)
    local rows = G.menuItems()
    eq(rows[1].enabled_func(), false, "Read is greyed")
    eq(rows[2].text_func(), "Download the guide")
    eq(rows[3].enabled_func(), false, "Delete is greyed")
    eq(rows[1].text_func(), "Read the guide")
    eq(#fetched, 0, "building the menu goes nowhere")
end)

t.test("a download unpacks the bundle and reads back", function()
    zips.current = goodZip("aaa")
    remote_head = { format = 1, id = "aaa", size = 1000, zip = "bookshelf-guide.zip", date = "2026-12-15T23:29:29Z" }
    local head = G.remote()
    eq(head.id, "aaa")
    eq(G.install(head), true)
    eq(G.installed().id, "aaa")
    eq(read(G.dir() .. "/pages/index.html"), "<h1>aaa</h1>")
    eq(read(G.dir() .. "/img/a1.jpg"), "jpg")
    eq(fetched[#fetched], "http://docs.test/offline/bookshelf-guide.zip")
    eq(G.menuItems()[1].text_func(), "Read the guide (15 Dec 2026)")
    eq(G.menuItems()[2].text_func(), "Check for a newer guide")
end)

t.test("a newer guide replaces the old one whole", function()
    zips.current = goodZip("bbb")
    eq(G.install({ format = 1, id = "bbb", size = 1000 }), true)
    eq(G.installed().id, "bbb")
    eq(read(G.dir() .. "/pages/index.html"), "<h1>bbb</h1>")
    eq(package.loaded["libs/libkoreader-lfs"].attributes(G.dir() .. ".new", "mode"), nil, "no staging left")
    eq(package.loaded["libs/libkoreader-lfs"].attributes(G.dir() .. ".old", "mode"), nil, "no old copy left")
end)

t.test("a short, broken or incomplete download leaves the guide that was there", function()
    zips.current = goodZip("ccc")
    eq(select(2, G.install({ format = 1, id = "ccc", size = 999 })), "size", "size mismatch")
    eq(G.installed().id, "bbb")
    zips.current = makeZip("ddd", { { path = "style.css", data = "x" } })
    eq(select(2, G.install({ format = 1, id = "ddd", size = 1000 })), "incomplete", "no guide.json")
    eq(G.installed().id, "bbb")
    zips.current = nil
    eq(select(2, G.install({ format = 1, id = "eee", size = 1000 })), "HTTP 404")
    eq(G.installed().id, "bbb")
    eq(read(G.dir() .. "/pages/index.html"), "<h1>bbb</h1>")
end)

t.test("an unzip that raises is a failed download, not a crash", function()
    -- Issue 661: on Android a missing library function raised from the timer
    -- the download runs in, and KOReader went down with it.
    zips.current = goodZip("eee")
    local open = G._open
    G._open = function() error("undefined symbol: archive_read_support_format_zip") end
    local ok, done, reason = pcall(G.install, { format = 1, id = "eee", size = 1000 })
    G._open = open
    assert(ok, "raised: " .. tostring(done))
    eq(done, false)
    eq(reason, "undefined symbol: archive_read_support_format_zip")
    eq(G.installed().id, "bbb", "the guide that was there is gone")
    eq(package.loaded["libs/libkoreader-lfs"].attributes(G.dir() .. ".new", "mode"), nil, "staging left")
    eq(io.open(G.dir():match("^(.*)/[^/]+$") .. "/guide-download.zip"), nil, "the zip is left")
end)

t.test("only the bundle's own names are written; links and escapes are skipped", function()
    zips.current = makeZip("fff", {
        { path = "guide.json", data = guideJson("fff") },
        { path = "pages/index.html", data = "ok" },
        { path = "../escape.txt", data = "no" },
        { path = "pages/../../escape2.txt", data = "no" },
        { path = "/etc/evil", data = "no" },
        { path = "pages/link.html", data = "no", link = true },
        { path = "other/thing.txt", data = "no" },
        { path = "pages/a b.html", data = "no" },
    })
    eq(G.install({ format = 1, id = "fff", size = 1000 }), true)
    eq(read(G.dir() .. "/pages/index.html"), "ok")
    eq(read(G.dir() .. "/pages/link.html"), nil)
    eq(read(G.dir() .. "/other/thing.txt"), nil)
    eq(read(root .. "/cache/escape.txt"), nil)
    eq(read(root .. "/escape2.txt"), nil)
    eq(G.safeName("pages/use/x.html"), true)
    eq(G.safeName("img/abc.png"), true)
    eq(G.safeName("pages/.."), false)
    eq(G.safeName("guide.json/"), false)
end)

t.test("the site's answer is checked before anything is fetched", function()
    remote_head = nil
    eq(select(2, G.remote()), "unreachable")
    remote_head = { format = 2, id = "x", size = 10 }
    eq(select(2, G.remote()), "format", "a newer bundle format is not ours to read")
    remote_head = { format = 1, id = "x", size = 500 * 1024 * 1024 }
    eq(select(2, G.remote()), "size", "an absurd size is refused")
    remote_head = { format = 1, id = "x" }
    eq(select(2, G.remote()), "size")
end)

t.test("a guide.json of another format on the device is not offered to read", function()
    local p = G.dir() .. "/guide.json"
    local keep = read(p)
    -- Rewritten behind the module's back, at the same size in the same
    -- second, which the time-and-size cache can't see; only install writes
    -- this file, and it drops the cache. Dropped here by hand.
    local f = io.open(p, "wb"); f:write(guideJson("ggg", { format = 9 })); f:close()
    G._cache = nil
    eq(G.installed(), nil)
    f = io.open(p, "wb"); f:write(keep); f:close()
    G._cache = nil
    eq(G.installed().id, "fff")
end)

t.test("delete removes it all", function()
    G.remove()
    eq(G.installed(), nil)
    eq(package.loaded["libs/libkoreader-lfs"].attributes(G.dir(), "mode"), nil)
end)

t.test("dates and sizes read as people write them", function()
    eq(G.dateText({ date = "2026-03-05T10:00:00Z" }), "5 Mar 2026")
    eq(G.dateText({ date = "soon" }), nil)
    eq(G.dateText(nil), nil)
    eq(G.sizeText(12.3 * 1024 * 1024), "12\u{00A0}MB", "no-break space")
    eq(G.sizeText(10), "1\u{00A0}MB", "never 0 MB")
end)

t.test("a write that fails (a full disk) leaves the guide that was there", function()
    zips.current = goodZip("ggg")
    eq(G.install({ format = 1, id = "ggg", size = 1000 }), true)
    zips.current = goodZip("full")
    G._fopen = function(path, mode)
        if mode == "wb" and path:find("/pages/", 1, true) then
            return { write = function() return nil, "No space left on device" end, close = function() return true end }
        end
        return io.open(path, mode)
    end
    local ok, reason = G.install({ format = 1, id = "full", size = 1000 })
    G._fopen = nil
    eq(ok, false)
    eq(reason, "write")
    eq(G.installed().id, "ggg")
    eq(read(G.dir() .. "/pages/index.html"), "<h1>ggg</h1>")
end)

t.test("menu rows read guide.json once, not once per row", function()
    local reads = 0
    G._fopen = function(path, mode)
        if path:find("guide.json", 1, true) then reads = reads + 1 end
        return io.open(path, mode)
    end
    G._cache = nil
    local rows = G.menuItems()
    for _r = 1, 3 do
        for _i, row in ipairs(rows) do
            if row.text_func then row.text_func() end
            if row.enabled_func then row.enabled_func() end
        end
    end
    G._fopen = nil
    eq(reads, 1, "one read while the file is unchanged")
end)

-- On Kobo KOReader's data folder is ".", so the cache folder is a relative
-- path. Folders must be made where that path points, not from "/".
t.test("a relative cache folder (Kobo) unpacks where it points", function()
    local rel = "./.test_guide_rel_" .. tostring(os.time()) .. tostring(math.random(1e6))
    package.loaded["lib/bookshelf_paths"] = { cacheDir = function() return rel .. "/cache" end }
    local ok, err = pcall(function()
        zips.current = goodZip("rrr")
        eq(G.install({ format = 1, id = "rrr", size = 1000 }), true)
        eq(read(rel .. "/cache/guide/pages/index.html"), "<h1>rrr</h1>")
        eq(G.installed().id, "rrr")
    end)
    sh("rm -rf " .. q(rel))
    package.loaded["lib/bookshelf_paths"] = { cacheDir = function() return root .. "/cache" end }
    if not ok then error(err, 0) end
end)

t.test("the download prompt says the guide is in English, unless the reader is", function()
    local I = package.loaded["lib/bookshelf_i18n"]
    local lang = "de"
    I.getLang = function() return lang end
    eq(G._langNote(), "The guide is in English.")
    for _i, l in ipairs({ "en", "en_US", "en_GB" }) do
        lang = l
        eq(G._langNote(), nil, l)
    end
    lang = nil
    eq(G._langNote(), nil, "unknown language: no note")
    I.getLang = nil
    eq(G._langNote(), nil, "no getLang: no note")
end)

sh("rm -rf " .. q(root))
t.done()
