-- tests/_test_cover_fetch_replace.lua
-- CoverFetch.download replaces a file by writing the new one beside it and
-- renaming it over, never by removing the old one first.
--
-- Issue 637: an OPDS refresh downloads a catalog's covers again into the
-- files the shelf is drawing. The old picture has to stay until the new one
-- is whole: a download that fails or dies part way (offline, a page turn
-- killing the forked worker) must leave it alone, and a shelf repainting while
-- a worker writes must find either picture, never no file at all. Removing the
-- old file before the rename opened exactly that gap.
--
-- And a 200 that is not a picture (a sign-in or error page) must not replace
-- it either: every caller wants an image, so the download checks the first
-- bytes and leaves the old file when they are not one.
--
-- Real files in /tmp; the network is a stub.
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

package.loaded["logger"] = { dbg = function() end, info = function() end,
                             warn = function() end, err = function() end }
package.loaded["datastorage"] = { getSettingsDir = function() return "/tmp" end,
                                  getDataDir = function() return "/tmp" end }
-- The download's destination, a real file; its folder is the one directory
-- the lfs stub knows about.
local dest = os.tmpname()
local dest_dir = dest:match("^(.*)/[^/]+$")
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, key)
        if path == dest_dir then return key and "directory" or { mode = "directory" } end
        local f = io.open(path, "rb")
        if not f then return nil end
        f:close()
        return key and "file" or { mode = "file" }
    end,
    mkdir = function() return true end,
}
package.loaded["socketutil"] = {
    LARGE_BLOCK_TIMEOUT = 10, LARGE_TOTAL_TIMEOUT = 30,
    set_timeout = function() end, reset_timeout = function() end,
}
package.loaded["socket"] = { skip = function(n, ...) return select(n + 1, ...) end }
package.loaded["ltn12"] = { sink = {
    file = function(file)
        return function(chunk)
            if chunk then return file:write(chunk) end
            file:close()
            return 1
        end
    end,
} }

-- What the next request does: write `body` in `chunks` and answer `code`, or
-- raise part way through (`raise`). `during` runs mid-body, while the old
-- file is still the one on disk.
local next_response
package.loaded["socket.http"] = { request = function(req)
    local r = next_response
    for _i, chunk in ipairs(r.chunks or {}) do
        req.sink(chunk)
        if r.during then r.during() end
    end
    if r.raise then error("connection reset") end
    req.sink(nil)
    return 1, r.code or 200, {}, "status"
end }

local CoverFetch = dofile("lib/bookshelf_cover_fetch.lua")

local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end
local function write(path, s)
    local f = assert(io.open(path, "wb"))
    f:write(s)
    f:close()
end

-- Every os.remove of the destination, so a test can see the old file was
-- never taken away before the new one was in place.
local real_remove, real_rename = os.remove, os.rename
local removed = {}
os.remove = function(path)                        -- luacheck: ignore
    removed[#removed + 1] = path
    return real_remove(path)
end

local function fresh()
    write(dest, "OLD")
    real_remove(dest .. ".tmp")
    removed = {}
    os.rename = real_rename                       -- luacheck: ignore
end
local function removed_dest()
    for _i, p in ipairs(removed) do if p == dest then return true end end
    return false
end

-- What a cover looks like on the wire: the first bytes are what the download
-- checks, the rest is filler.
local JPEG = "\255\216\255\224" .. "NEW JPEG"
local PNG  = "\137PNG\r\n\26\n" .. "NEW PNG"

t.test("a landed download replaces the old file by renaming over it", function()
    fresh()
    local seen_mid
    -- Split inside the first bytes, so the check has to put them together.
    next_response = { chunks = { JPEG:sub(1, 2), JPEG:sub(3) },
                      during = function() seen_mid = read(dest) end }
    eq(CoverFetch.download("http://srv/cover/1", dest), dest)
    eq(read(dest), JPEG)
    eq(seen_mid, "OLD", "the old picture is what is there while it downloads")
    eq(removed_dest(), false, "the old file was never removed first")
    eq(read(dest .. ".tmp"), nil, "and no temporary file is left")
end)

t.test("a PNG replaces the old file too", function()
    fresh()
    next_response = { chunks = { PNG } }
    eq(CoverFetch.download("http://srv/cover/1", dest), dest)
    eq(read(dest), PNG)
end)

t.test("a 200 that is an HTML page leaves the old file as it was", function()
    fresh()
    -- A catalog behind a login answering the cover url with its sign-in page.
    next_response = { chunks = { "<!DOCTYPE html>\n<html><body>Sign in</body></html>" } }
    local got, err = CoverFetch.download("http://srv/cover/1", dest)
    eq(got, nil)
    eq(err, "not an image")
    eq(read(dest), "OLD", "the old picture stays")
    eq(removed_dest(), false)
    eq(read(dest .. ".tmp"), nil, "and the page is not left behind")
end)

t.test("an empty 200 leaves the old file as it was", function()
    fresh()
    next_response = { chunks = {} }
    local got, err = CoverFetch.download("http://srv/cover/1", dest)
    eq(got, nil)
    eq(err, "not an image")
    eq(read(dest), "OLD")
    eq(read(dest .. ".tmp"), nil)
end)

t.test("a failed download leaves the old file as it was", function()
    fresh()
    next_response = { chunks = { "error page" }, code = 500 }
    eq(CoverFetch.download("http://srv/cover/1", dest), nil)
    eq(read(dest), "OLD")
    eq(read(dest .. ".tmp"), nil)
end)

t.test("a download cut off part way leaves the old file as it was", function()
    fresh()
    next_response = { chunks = { JPEG:sub(1, 5) }, raise = true }
    eq(CoverFetch.download("http://srv/cover/1", dest), nil)
    eq(read(dest), "OLD")
    eq(read(dest .. ".tmp"), nil)
end)

t.test("a rate-limited download leaves the old file and says why", function()
    fresh()
    next_response = { chunks = {}, code = 429 }
    local got, err = CoverFetch.download("http://srv/cover/1", dest)
    eq(got, nil)
    eq(err, "ratelimited")
    eq(read(dest), "OLD")
end)

t.test("an inline data: cover still lands, renamed over the old file", function()
    fresh()
    -- A one-pixel PNG, the way Gutenberg's feeds embed their thumbnails.
    local uri = "data:image/png;base64,"
        .. "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    eq(CoverFetch.download(uri, dest), dest)
    local got = read(dest)
    eq(got and got:sub(1, 8), "\137PNG\r\n\26\n")
    eq(removed_dest(), false)
    eq(read(dest .. ".tmp"), nil)
end)

t.test("where a rename will not replace a file, the old one goes and it retries", function()
    fresh()
    -- Windows: rename fails while the destination exists.
    os.rename = function(from, to)                -- luacheck: ignore
        if read(to) ~= nil then return nil, "file exists" end
        return real_rename(from, to)
    end
    next_response = { chunks = { JPEG } }
    eq(CoverFetch.download("http://srv/cover/1", dest), dest)
    eq(read(dest), JPEG)
    eq(read(dest .. ".tmp"), nil)
end)

t.test("a rename that cannot happen at all cleans up after itself", function()
    fresh()
    os.rename = function() return nil, "read-only" end   -- luacheck: ignore
    next_response = { chunks = { JPEG } }
    local got, err = CoverFetch.download("http://srv/cover/1", dest)
    eq(got, nil)
    eq(err, "rename failed")
    eq(read(dest .. ".tmp"), nil, "no temporary file is left behind")
end)

t.test("a failed rename with no file in the way removes nothing else", function()
    fresh()
    real_remove(dest)                             -- a first download
    os.rename = function() return nil, "read-only" end   -- luacheck: ignore
    next_response = { chunks = { JPEG } }
    eq(CoverFetch.download("http://srv/cover/1", dest), nil)
    eq(removed_dest(), false, "nothing to delete, so no delete and no second try")
    eq(read(dest .. ".tmp"), nil)
end)

t.test("_imageKind knows the formats the shelf can draw, and nothing else", function()
    local K = CoverFetch._imageKind
    eq(K(JPEG), "jpg")
    eq(K(PNG), "png")
    eq(K("GIF89a\1\0\1\0"), "gif")
    eq(K("GIF87a\1\0\1\0"), "gif")
    eq(K("RIFF\0\0\0\0WEBPVP8 "), "webp")
    eq(K("BM\0\0\0\0\0\0\0\0\54\0"), "bmp")
    eq(K("II*\0\8\0\0\0"), "tiff")
    eq(K("MM\0*\0\0\0\8"), "tiff")
    eq(K("RIFF\0\0\0\0WAVEfmt "), nil, "a RIFF that is not WebP")
    eq(K("<!DOCTYPE html>"), nil)
    eq(K("<svg xmlns="), nil, "SVG is not drawn from a cover file")
    eq(K("{\"error\":1}"), nil)
    eq(K(""), nil)
    eq(K(nil), nil)
end)

os.rename = real_rename                           -- luacheck: ignore
real_remove(dest)
real_remove(dest .. ".tmp")
t.done()
