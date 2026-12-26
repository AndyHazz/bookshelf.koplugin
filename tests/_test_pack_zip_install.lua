-- Unit test for PackZip.install: unpack to staging, verify, swap into place.
-- A fake archive and a fake filesystem stand in for libarchive and lfs.
package.path = "./?.lua;./?/init.lua;" .. package.path
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }

local PackZip = dofile("lib/bookshelf_pack_zip.lua")
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

local PACKS, SLEEP, WORK = "/data/ornaments", "/data/screensavers", "/data/cache/upload"

local function png(w, h)
    local function be32(n)
        return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
            math.floor(n / 256) % 256, n % 256)
    end
    return "\137PNG\r\n\26\n" .. be32(13) .. "IHDR" .. be32(w) .. be32(h) .. string.rep("\0", 20)
end

-- Fake filesystem: files and dirs by full path; rename moves a whole subtree.
local function newFs(opts)
    opts = opts or {}
    local fs = { files = {}, dirs = { ["/"] = true }, seen = {}, fail_rename = opts.fail_rename }
    local function see(p) fs.seen[#fs.seen + 1] = p end
    local function parentOf(p) return p:match("^(.*)/[^/]+$") end
    function fs.mkdirs(p)
        while p and p ~= "" do fs.dirs[p] = true; p = parentOf(p) end
    end
    function fs.put(p, data) fs.mkdirs(parentOf(p)); fs.files[p] = data end
    local lfs = {}
    function lfs.attributes(p, what)
        if fs.dirs[p] then return what == "mode" and "directory" or {} end
        if fs.files[p] then
            if what == "size" then return #fs.files[p] end
            return what == "mode" and "file" or {}
        end
        return nil
    end
    function lfs.mkdir(p)
        see(p)
        if not fs.dirs[parentOf(p)] then return nil, "no parent" end
        fs.dirs[p] = true
        return true
    end
    function lfs.dir(p)
        local names, seen = {}, {}
        local prefix = p .. "/"
        local function scan(tbl)
            for k in pairs(tbl) do
                if k:sub(1, #prefix) == prefix then
                    local n = k:sub(#prefix + 1):match("^[^/]+")
                    if not seen[n] then seen[n] = true; names[#names + 1] = n end
                end
            end
        end
        scan(fs.files); scan(fs.dirs)
        local i = 0
        return function() i = i + 1; return names[i] end, {}
    end
    function lfs.rmdir(p) see(p); fs.dirs[p] = nil; return true end
    fs.lfs = lfs
    fs.io = { open = function(p, mode)
        if mode:find("w") then
            see(p)
            if not fs.dirs[parentOf(p)] then return nil end
            local buf = {}
            return { write = function(_, d) buf[#buf + 1] = d; return true end,
                     close = function() fs.files[p] = table.concat(buf) end }
        end
        local d = fs.files[p]
        if not d then return nil end
        return { read = function(_, n) if n == "*a" then return d end return d:sub(1, n) end,
                 close = function() end }
    end }
    function fs.remove(p) see(p); fs.files[p] = nil; return true end
    function fs.rename(a, b)
        see(a); see(b)
        if fs.fail_rename and fs.fail_rename(a, b) then return nil, "boom" end
        if fs.dirs[b] or fs.files[b] then return nil, "exists" end
        local moved = false
        local function mv(tbl)
            local add = {}
            for k, v in pairs(tbl) do
                if k == a or k:sub(1, #a + 1) == a .. "/" then
                    add[b .. k:sub(#a + 1)] = v; tbl[k] = nil; moved = true
                end
            end
            for k, v in pairs(add) do tbl[k] = v end
        end
        mv(fs.files); mv(fs.dirs)
        fs.mkdirs(parentOf(b))
        return moved or nil
    end
    return fs
end

-- Fake archive: list of {path, content} (content nil = directory).
local function newZip(items, hooks)
    hooks = hooks or {}
    local z = { extracted = {}, closed = false }
    local content = {}
    for _, it in ipairs(items) do content[it[1]] = it[2] end
    PackZip._open = function()
        return {
            iterate = function()
                local i = 0
                return function()
                    i = i + 1
                    local it = items[i]
                    if not it then return nil end
                    local size = it[2] and #it[2] or 0
                    if hooks.declared and hooks.declared[it[1]] then size = hooks.declared[it[1]] end
                    if hooks.box then size = hooks.box(size) end
                    local link = hooks.links and hooks.links[it[1]] or nil
                    return { path = it[1], mode = it[2] and "file" or "directory", size = size, link = link }
                end
            end,
            -- As ZipReader's: seek to an entry, then its data in chunks.
            seek = function(self, p)
                if content[p] == nil then return false end
                z.extracted[#z.extracted + 1] = p
                self.cur, self.pos = content[p], 1
                return true
            end,
            read = function(self, max)
                if hooks.read_error then return nil end
                local d = self.cur:sub(self.pos, self.pos + max - 1)
                self.pos = self.pos + #d
                z.reads = (z.reads or 0) + 1
                return d
            end,
            close = function() z.closed = true end,
            err = hooks.err,
        }
    end
    return z
end

local function setup(files, opts)
    local fs = newFs(opts)
    fs.mkdirs("/data/cache")
    PackZip._fs, PackZip._io, PackZip._rename, PackZip._remove = fs.lfs, fs.io, fs.rename, fs.remove
    PackZip._decode = function(s)
        if s:sub(1, 1) ~= "{" then return nil, "Invalid value" end
        return {}
    end
    fs.put("/in.zip", "PK\3\4rest")
    local rescans = { n = 0 }
    PackZip._rescan = function() rescans.n = rescans.n + 1 end
    PackZip._invalidate = function() rescans.n = rescans.n + 1 end
    for p, d in pairs(files or {}) do fs.put(p, d) end
    return fs, rescans
end

local function run(opts)
    return PackZip.install("/in.zip", opts or { packs_dir = PACKS, sleep_dir = SLEEP, work_dir = WORK })
end

local function autumn(extra)
    local items = {
        { "Autumn/" }, { "Autumn/theme/" },
        { "Autumn/theme/theme.json", '{"a":1}' },
        { "Autumn/Owl.png", png(100, 100) },
    }
    for _, it in ipairs(extra or {}) do items[#items + 1] = it end
    return items
end

t.test("installs a pack under packs_dir and a sleep screen under sleep_dir", function()
    local fs, rescans = setup()
    newZip(autumn({ { "Screensavers/Mist.png", png(10, 10) }, { "notes.txt", "hi" }, { "extra.zip", "PK" } }))
    local progress = {}
    local r = assert(PackZip.install("/in.zip", { packs_dir = PACKS, sleep_dir = SLEEP, work_dir = WORK,
        on_progress = function(d, n) progress[#progress + 1] = d .. "/" .. n end }))
    assert(fs.files[PACKS .. "/Autumn/theme/theme.json"] == '{"a":1}')
    assert(fs.files[PACKS .. "/Autumn/Owl.png"] == png(100, 100))
    assert(fs.files[SLEEP .. "/Mist.png"] == png(10, 10))
    assert(#r.installed == 1 and r.installed[1] == "Autumn" and #r.replaced == 0)
    assert(#r.sleep == 1 and r.sleep[1] == "Mist.png")
    assert(r.skipped["notes.txt"] == nil and r.skipped["extra.zip"])
    assert(next(r.bad) == nil)
    assert(progress[#progress] == "3/3", progress[#progress])
    assert(rescans.n == 2)
end)

t.test("reinstall replaces the folder and reports it as replaced", function()
    local fs = setup({ [PACKS .. "/Autumn/extra.png"] = "old", [PACKS .. "/Autumn/theme/old.json"] = "{}" })
    newZip(autumn())
    local r = assert(run())
    assert(fs.files[PACKS .. "/Autumn/extra.png"] == nil, "old extra gone")
    assert(fs.files[PACKS .. "/Autumn/theme/old.json"] == nil)
    assert(fs.files[PACKS .. "/Autumn/Owl.png"])
    assert(#r.replaced == 1 and r.replaced[1] == "Autumn")
    assert(#r.installed == 1)
end)

t.test("a file longer than its declared size is refused", function()
    local fs = setup()
    newZip(autumn(), { declared = { ["Autumn/Owl.png"] = 50 } })
    local r = assert(run())
    assert(r.bad.Autumn and #r.installed == 0)
    for p in pairs(fs.files) do assert(not p:find("^" .. PACKS), p) end
    assert(not fs.dirs[PACKS .. "/Autumn"])
end)

t.test("a short read is refused", function()
    local fs = setup()
    newZip(autumn(), { declared = { ["Autumn/Owl.png"] = 100000 } })
    local r = assert(run())
    assert(r.bad.Autumn and #r.installed == 0)
    for p in pairs(fs.files) do assert(not p:find("^" .. PACKS), p) end
end)

t.test("bad JSON skips that pack only", function()
    local fs = setup()
    newZip({
        { "Bad/theme/theme.json", "not json" },
        { "Good/theme/theme.json", "{}" },
    })
    local r = assert(run())
    assert(r.bad.Bad and #r.installed == 1 and r.installed[1] == "Good")
    assert(fs.files[PACKS .. "/Good/theme/theme.json"])
    assert(not fs.dirs[PACKS .. "/Bad"])
end)

t.test("an image over 4096 px skips that pack", function()
    local fs = setup()
    newZip({ { "Big/theme/a.json", "{}" }, { "Big/huge.png", png(20000, 20000) } })
    local r = assert(run())
    assert(r.bad.Big and #r.installed == 0)
    assert(not fs.dirs[PACKS .. "/Big"])
end)

t.test("a pack with no usable files does not replace an existing pack", function()
    local fs = setup({ [PACKS .. "/Autumn/keep.png"] = "keep" })
    newZip({ { "Autumn/theme/readme.txt", "x" } })
    local r = assert(run())
    assert(r.bad.Autumn and r.bad.Autumn:find("No usable files"), tostring(r.bad.Autumn))
    assert(fs.files[PACKS .. "/Autumn/keep.png"] == "keep")
    assert(#r.installed == 0 and #r.replaced == 0)
end)

t.test("a failed rename puts the old pack back", function()
    local fs = setup({ [PACKS .. "/Autumn/extra.png"] = "old" }, {
        fail_rename = function(a, b) return a:find("^" .. WORK .. "/staging") and b == PACKS .. "/Autumn" end,
    })
    newZip(autumn())
    local r = assert(run())
    assert(r.bad.Autumn and #r.installed == 0)
    assert(fs.files[PACKS .. "/Autumn/extra.png"] == "old", "old pack is back")
    for _, d in ipairs({ "staging", "sleep", "old", "old_sleep" }) do
        assert(not fs.dirs[WORK .. "/" .. d], d .. " removed")
    end
end)

t.test("staging folders are removed after success and after failure", function()
    local function clean(fs)
        for _, d in ipairs({ "staging", "sleep", "old", "old_sleep" }) do
            assert(not fs.dirs[WORK .. "/" .. d], d)
        end
        for p in pairs(fs.files) do
            if p ~= "/in.zip" then assert(not p:find("^" .. WORK), p) end
        end
    end
    local fs = setup()
    newZip(autumn())
    assert(run())
    clean(fs)
    fs = setup()
    newZip(autumn(), { declared = { ["Autumn/Owl.png"] = 50 } })
    assert(run())
    clean(fs)
end)

t.test("a zip inside work_dir is left alone", function()
    local fs = setup()
    fs.put(WORK .. "/upload.zip", "PK\3\4data")
    newZip(autumn())
    local r = PackZip.install(WORK .. "/upload.zip", { packs_dir = PACKS, sleep_dir = SLEEP, work_dir = WORK })
    assert(r and #r.installed == 1)
    assert(fs.files[WORK .. "/upload.zip"] == "PK\3\4data")
end)

t.test("int64 sizes from the real archiver are accepted", function()
    local ok, ffi = pcall(require, "ffi")
    if not ok then return end
    setup()
    newZip(autumn(), { box = function(n) return ffi.new("int64_t", n) end })
    local r, why = run()
    assert(r, why)
    assert(#r.installed == 1)
end)

t.test("a decoder that returns nil rejects the pack", function()
    setup()
    newZip({ { "Bad/theme/theme.json", "nope" } })
    local r = assert(run())
    assert(r.bad.Bad and r.bad.Bad:find("Bad JSON"))
end)

local function jpeg(w, h, pad)
    local function be16(n) return string.char(math.floor(n / 256), n % 256) end
    local app = ""
    -- A segment holds at most 65533 bytes, so a big preamble is several.
    while pad and pad > 0 do
        local n = math.min(pad, 60000)
        app = app .. "\255\225" .. be16(n + 2) .. string.rep("x", n)
        pad = pad - n
    end
    return "\255\216" .. app .. "\255\192" .. be16(17) .. "\8" .. be16(h) .. be16(w)
        .. "\3" .. string.rep("\0", 9) .. "\255\217"
end

t.test("a jpeg is judged past a 70 KB APP1 segment", function()
    local fs = setup()
    newZip({ { "Big/theme/a.json", "{}" }, { "Big/huge.jpg", jpeg(20000, 20000, 70000) } })
    local r = assert(run())
    assert(r.bad.Big and r.bad.Big:find("too large"), tostring(r.bad.Big))
    newZip({ { "Ok/theme/a.json", "{}" }, { "Ok/small.jpg", jpeg(100, 100, 70000) } })
    r = assert(run())
    assert(r.installed[1] == "Ok", tostring(r.bad.Ok))
end)

t.test("an image with an unreadable header rejects the pack", function()
    setup()
    newZip({ { "G/theme/a.json", "{}" }, { "G/x.png", "garbage garbage garbage garbage" } })
    local r = assert(run())
    assert(r.bad.G and r.bad.G:find("unreadable"), tostring(r.bad.G))
    newZip({ { "H/theme/a.json", "{}" }, { "H/x.jpg", "garbage" } })
    r = assert(run())
    assert(r.bad.H)
end)

t.test("a bad sleep screen is not installed and is reported", function()
    local fs = setup()
    newZip(autumn({ { "Screensavers/Huge.png", png(20000, 20000) }, { "Screensavers/Bad.jpg", "junk" },
        { "Screensavers/Good.png", png(10, 10) } }))
    local r = assert(run())
    assert(#r.sleep == 1 and r.sleep[1] == "Good.png")
    assert(r.sleep_bad["Huge.png"] and r.sleep_bad["Bad.jpg"])
    assert(not fs.files[SLEEP .. "/Huge.png"] and not fs.files[SLEEP .. "/Bad.jpg"])
end)

t.test("a reader error after listing refuses the zip", function()
    local fs = setup()
    local z = newZip(autumn(), { err = "corrupt header" })
    local r, why = run()
    assert(r == nil and why == "Could not read the zip")
    assert(z.closed and #z.extracted == 0)
end)

t.test("listing stops past the entry limit", function()
    setup()
    local items, yielded = {}, 0
    for i = 1, 5000 do items[i] = { "A/theme/f" .. i .. ".json", "{}" } end
    newZip(items)
    local open = PackZip._open
    PackZip._open = function(...)
        local r = open(...)
        local it = r.iterate
        r.iterate = function(...)
            local f = it(...)
            return function() yielded = yielded + 1; return f() end
        end
        return r
    end
    local r, why = run()
    assert(r == nil and why:find("Too many files"), tostring(why))
    assert(yielded <= PackZip.LIMITS.entries + 1, yielded)
end)

t.test("a file that is not a zip is refused before opening", function()
    local fs = setup()
    fs.put("/in.zip", "<html>nope")
    local opened = false
    newZip(autumn())
    local open = PackZip._open
    PackZip._open = function(...) opened = true; return open(...) end
    local r, why = run()
    assert(r == nil and why == "Not a zip file" and not opened)
end)

t.test("a failed rename-back keeps the old copy and says where", function()
    local fs = setup({ [PACKS .. "/Autumn/extra.png"] = "old" }, {
        fail_rename = function(a, b)
            return (a:find("^" .. WORK .. "/staging") and b == PACKS .. "/Autumn")
                or (a:find("^" .. WORK .. "/old/") and b == PACKS .. "/Autumn")
        end,
    })
    newZip(autumn())
    local r = assert(run())
    assert(r.bad.Autumn and r.bad.Autumn:find(WORK .. "/old/Autumn", 1, true), tostring(r.bad.Autumn))
    assert(fs.files[WORK .. "/old/Autumn/extra.png"] == "old", "old copy kept")
    -- A later install of another pack leaves the kept copy alone.
    fs.fail_rename = nil
    newZip({ { "Other/theme/a.json", "{}" } })
    local r2 = assert(run())
    assert(r2.installed[1] == "Other")
    assert(fs.files[WORK .. "/old/Autumn/extra.png"] == "old", "kept copy survives the next install")
    -- Reinstalling the same pack is not blocked by its kept copy, twice over.
    for round = 1, 2 do
        newZip(autumn())
        local r3 = assert(run())
        assert(r3.installed[1] == "Autumn" and #r3.replaced == round - 1, "reinstall " .. round .. ": " .. tostring(r3.bad.Autumn))
        assert(fs.files[WORK .. "/old/Autumn/extra.png"] == "old", "kept copy still there")
        assert(not fs.dirs[WORK .. "/old/Autumn.1"], "own backup removed")
    end
end)

t.test("a kept sleep screen copy does not block a later swap", function()
    local fs = setup({ [SLEEP .. "/Mist.png"] = "old" }, {
        fail_rename = function(a, b)
            return (a:find("^" .. WORK .. "/sleep") and b == SLEEP .. "/Mist.png")
                or (a:find("^" .. WORK .. "/old_sleep/") and b == SLEEP .. "/Mist.png")
        end,
    })
    newZip({ { "Screensavers/Mist.png", png(10, 10) } })
    local r = assert(run())
    assert(r.sleep_bad["Mist.png"] and r.sleep_bad["Mist.png"]:find("kept at"), tostring(r.sleep_bad["Mist.png"]))
    assert(fs.files[WORK .. "/old_sleep/Mist.png"] == "old")
    fs.fail_rename = nil
    newZip({ { "Screensavers/Mist.png", png(10, 10) } })
    r = assert(run())
    assert(r.sleep[1] == "Mist.png", tostring(r.sleep_bad["Mist.png"]))
    assert(fs.files[SLEEP .. "/Mist.png"] == png(10, 10))
    assert(fs.files[WORK .. "/old_sleep/Mist.png"] == "old", "kept copy still there")
end)

t.test("a zip the check refuses writes nothing and returns the reason", function()
    local fs = setup()
    local z = newZip({ { "../evil.png", "x" } })
    local r, reason = run()
    assert(r == nil and reason and reason:find("evil"))
    assert(z.closed and #z.extracted == 0 and #fs.seen == 0)
end)

t.test("only planned paths are extracted", function()
    setup()
    local z = newZip(autumn({ { "Autumn/notes.txt", "x" }, { "readme.txt", "x" } }))
    assert(run())
    for _, p in ipairs(z.extracted) do
        assert(p ~= "Autumn/notes.txt" and p ~= "readme.txt", p)
    end
    assert(#z.extracted == 2)
end)

t.test("no file is written outside the three dirs", function()
    local fs = setup()
    newZip(autumn({ { "Screensaver/Mist.png", png(10, 10) } }))
    assert(run())
    for _, p in ipairs(fs.seen) do
        local ok = false
        for _, d in ipairs({ PACKS, SLEEP, WORK }) do
            if p == d or p:sub(1, #d + 1) == d .. "/" then ok = true end
        end
        -- Parent folders of the three dirs may be created on the way.
        if not ok then ok = (PACKS .. "/"):sub(1, #p + 1) == p .. "/" or (WORK .. "/"):sub(1, #p + 1) == p .. "/"
            or (SLEEP .. "/"):sub(1, #p + 1) == p .. "/" end
        assert(ok, "outside: " .. p)
    end
end)

t.test("Bookshelf never runs code from a pack folder", function()
    for _, f in ipairs({ "lib/bookshelf_theme_pack.lua", "lib/bookshelf_ornaments.lua" }) do
        local h = assert(io.open(f, "rb"))
        local src = h:read("*a"); h:close()
        for _, bad in ipairs({ "dofile", "loadfile", "loadstring" }) do
            assert(not src:find(bad, 1, true), f .. " uses " .. bad)
        end
    end
end)


-- The stepwise install --------------------------------------------------------

local OPTS = { packs_dir = PACKS, sleep_dir = SLEEP, work_dir = WORK }

local function two()
    return {
        { "Autumn/theme/theme.json", '{"a":1}' }, { "Autumn/Owl.png", png(100, 100) },
        { "Winter/theme/theme.json", '{"w":1}' }, { "Winter/Fox.png", png(50, 50) },
        { "Screensavers/Mist.png", png(10, 10) },
    }
end

t.test("installSteps: one file per step, the UI gets a turn between files", function()
    local fs = setup()
    local z = newZip(two())
    local job = PackZip.installSteps("/in.zip", OPTS)
    local steps, per_step = 0, {}
    while true do
        local before = #z.extracted
        local finished, r = job.step()
        steps = steps + 1
        per_step[#per_step + 1] = #z.extracted - before
        if finished then
            assert(r and #r.installed == 2, "both installed")
            break
        end
        assert(steps < 100, "ends")
    end
    for i, n in ipairs(per_step) do assert(n <= 1, "step " .. i .. " extracted " .. n) end
    assert(job.total == 5 and job.done == 5, job.done .. "/" .. job.total)
    -- listing, check, 5 files, 4 verify reads, 2 swaps, 1 sleep screen, the end.
    assert(steps >= 13, "steps: " .. steps)
    assert(fs.files[PACKS .. "/Winter/Fox.png"] and fs.files[SLEEP .. "/Mist.png"])
    -- Finished stays finished.
    local again, r2 = job.step()
    assert(again and r2 and #r2.installed == 2)
end)

t.test("installSteps: a cancel mid-unpack leaves no pack and no staging", function()
    local fs, rescans = setup()
    local z = newZip(two())
    local job = PackZip.installSteps("/in.zip", OPTS)
    job.step(); job.step(); job.step(); job.step()   -- the listing, the check and two files
    assert(#z.extracted == 2)
    local finished, r, why = job.cancel()
    assert(finished and r == nil and why == "Cancelled", tostring(why))
    assert(z.closed, "reader closed")
    assert(not fs.dirs[WORK .. "/staging"] and not fs.dirs[WORK .. "/sleep"], "staging cleared")
    for p in pairs(fs.files) do assert(not p:find("^" .. PACKS), p) end
    assert(rescans.n == 0)
    assert(#z.extracted == 2, "nothing more extracted")
    local f2, r2, why2 = job.step()
    assert(f2 and r2 == nil and why2 == "Cancelled")
end)

t.test("installSteps: a cancel between swaps keeps the swapped pack whole, never half", function()
    local fs, rescans = setup({ [WORK .. "/old/Kept/x.png"] = "kept",
        [PACKS .. "/Winter/theme/old.json"] = "{}" })
    local z = newZip(two())
    local job = PackZip.installSteps("/in.zip", OPTS)
    local n = 0
    while not fs.files[PACKS .. "/Autumn/Owl.png"] do
        assert(not job.step(), "not finished yet")
        n = n + 1
        assert(n < 50)
    end
    assert(job.cancel())
    -- Autumn complete; Winter's old copy untouched, not half replaced.
    assert(fs.files[PACKS .. "/Autumn/theme/theme.json"] == '{"a":1}')
    assert(fs.files[PACKS .. "/Autumn/Owl.png"])
    assert(fs.files[PACKS .. "/Winter/theme/old.json"] == "{}", "old Winter kept")
    assert(not fs.files[PACKS .. "/Winter/Fox.png"], "new Winter not swapped in")
    assert(not fs.dirs[WORK .. "/staging"] and not fs.dirs[WORK .. "/sleep"], "staging cleared")
    assert(fs.files[WORK .. "/old/Kept/x.png"] == "kept", "old/ never cleared")
    assert(z.closed)
    assert(rescans.n == 2, "the pack that did go in is announced")
end)

t.test("installSteps: a cancel before the first step does nothing", function()
    setup()
    local z = newZip(two())
    local job = PackZip.installSteps("/in.zip", OPTS)
    local f, r, why = job.cancel()
    assert(f and r == nil and why == "Cancelled")
    assert(#z.extracted == 0)
end)

t.test("installSteps: an error inside closes the reader, clears staging, and raises", function()
    local fs = setup()
    local z = newZip(two())
    local job = PackZip.installSteps("/in.zip", OPTS)
    job.step(); job.step(); job.step()
    assert(fs.dirs[WORK .. "/staging"], "something staged")
    PackZip._io = { open = function() error("disk gone") end }
    local ok, err = pcall(job.step)
    PackZip._io = fs.io
    assert(not ok and tostring(err):find("disk gone"), tostring(err))
    assert(z.closed)
    assert(job.finished)
    assert(not fs.dirs[WORK .. "/staging"], "staging cleared")
end)

t.test("installSteps: files go straight to disk, no collection is forced", function()
    setup()
    local big = png(10, 10) .. string.rep("\0", 2 * 1024 * 1024)
    newZip({ { "A/theme/theme.json", "{}" }, { "A/a.png", big }, { "A/b.png", png(5, 5) } })
    local n = 0
    local real = collectgarbage
    collectgarbage = function(opt, ...)
        if opt == nil or opt == "collect" then n = n + 1 end
        return real(opt, ...)
    end
    local ok, r = pcall(PackZip.install, "/in.zip", OPTS)
    collectgarbage = real
    assert(ok, r)
    assert(r and #r.installed == 1)
    assert(n == 0, "full collections: " .. n)
    local src = io.open("lib/bookshelf_pack_zip.lua"):read("*a")
    assert(not src:find("extractToMemory(", 1, true), "a whole-file buffer again")
    assert(not src:find("extractToPath(", 1, true), "the archive's metadata handed to a disk writer")
    assert(not src:find("collectgarbage(", 1, true), "a forced collection again")
    -- The reader takes zip only, and reuses one buffer. Every format only
    -- where KOReader has no zip-only call (Android, issue 661).
    assert(src:find("if zip_only then zip_only(a) else lib.archive_read_support_format_all(a) end", 1, true), "not zip only")
    local _s, all = src:gsub("support_format_all%(", "")
    assert(all == 1 and not src:find("support_filter_all(", 1, true), "every format or filter opened")
    assert(src:find('self.buf = self.buf or ffi.new("uint8_t[?]", PackZip.CHUNK)', 1, true), "no reusable buffer")
end)

t.test("installSteps: a step of its own for the listing, then progress through both phases", function()
    setup()
    newZip(two())
    local job = PackZip.installSteps("/in.zip", OPTS)
    job.step()
    assert(job.phase == "list" and job.total == 0, "the listing shares a step: " .. tostring(job.phase))
    job.step()
    assert(job.phase == "extract" and job.total == 5, tostring(job.phase))
    -- Autumn: 2 reads + swap; Winter: 2 reads + swap; 1 sleep screen.
    assert(job.check_total == 7, "check_total " .. job.check_total)
    local seen, last = {}, -1
    while true do
        local finished = job.step()
        if job.phase == "check" then
            assert(job.checked >= last, "went back")
            last = job.checked
            seen[#seen + 1] = job.checked
        end
        if finished then break end
    end
    assert(last == 7, "ended at " .. last)
    assert(#seen >= 6, "the check phase moved in steps: " .. #seen)
end)

t.test("installSteps: a raise after a swap still announces and hands back what went in", function()
    local fs, rescans = setup()
    newZip(two())
    local job = PackZip.installSteps("/in.zip", OPTS)
    while not fs.files[PACKS .. "/Autumn/Owl.png"] do job.step() end
    PackZip._io = { open = function() error("disk gone") end }
    local ok = pcall(function() while not job.step() do end end)
    PackZip._io = fs.io
    assert(not ok, "no raise")
    assert(rescans.n == 2, "not announced")
    assert(job.partial and job.partial.installed[1] == "Autumn", "not handed back")
end)

t.test("a link entry, hard or symbolic, refuses the zip with nothing written", function()
    for _, mode in ipairs({ "file", "link" }) do
        local fs = setup()
        newZip(autumn({ { "Autumn/evil.png", png(1, 1) } }), { links = { ["Autumn/evil.png"] = true } })
        if mode == "link" then
            -- As the reader reports a symlink entry.
            local open = PackZip._open
            PackZip._open = function(p)
                local r = open(p)
                local it = r.iterate
                r.iterate = function(self)
                    local f = it(self)
                    return function()
                        local e = f()
                        if e and e.path == "Autumn/evil.png" then e.mode, e.link = "link", true end
                        return e
                    end
                end
                return r
            end
        end
        local r, why = run()
        assert(r == nil and why:find("Not a plain file or folder: Autumn/evil.png", 1, true), tostring(why))
        for p in pairs(fs.files) do assert(not p:find("^" .. WORK .. "/staging") and not p:find("^" .. PACKS), p) end
    end
end)

t.test("an entry with no size set refuses the zip", function()
    setup()
    newZip(autumn(), { box = function() return nil end })
    local r, why = run()
    assert(r == nil and why:find("Bad size", 1, true), tostring(why))
end)

t.test("a lying entry stops at its declared size, the partial file removed", function()
    local fs = setup()
    local huge = png(10, 10) .. string.rep("\0", 10 * PackZip.CHUNK)
    local z = newZip({ { "Autumn/theme/theme.json", "{}" }, { "Autumn/big.png", huge } },
        { declared = { ["Autumn/big.png"] = 100 } })
    local r = assert(run())
    assert(r.bad.Autumn and r.bad.Autumn:find("Size mismatch", 1, true), tostring(r.bad.Autumn))
    assert(z.reads <= 3, "read on past the cap: " .. z.reads)
    for p in pairs(fs.files) do assert(not p:find("big.png", 1, true), "partial kept: " .. p) end
    assert(not fs.dirs[PACKS .. "/Autumn"])
end)

t.test("the running total is capped at LIMITS.total", function()
    local fs = setup()
    local saved = PackZip.LIMITS.total
    newZip({ { "A/theme/theme.json", "{}" }, { "A/a.png", png(1, 1) .. string.rep("x", 200) },
        { "A/b.png", png(1, 1) .. string.rep("x", 200) } })
    -- Declared sizes pass the check (it runs with the real limit), the
    -- bytes written then trip the lowered one.
    local check = PackZip.check
    PackZip.check = function(e) local p, w = check(e); PackZip.LIMITS.total = 300; return p, w end
    local r, why = run()
    PackZip.check, PackZip.LIMITS.total = check, saved
    assert(r == nil and why == "Zip unpacks to too much data", tostring(why))
    assert(not fs.dirs[WORK .. "/staging"], "staging kept")
end)

t.test("a big file yields between chunks", function()
    setup()
    local saved = PackZip.STEP_BYTES
    PackZip.STEP_BYTES = PackZip.CHUNK
    local big = png(10, 10) .. string.rep("\0", 4 * PackZip.CHUNK)
    local z = newZip({ { "A/theme/theme.json", "{}" }, { "A/big.png", big } })
    local job = PackZip.installSteps("/in.zip", OPTS)
    local max_reads = 0
    while true do
        local before = z.reads or 0
        local finished = job.step()
        max_reads = math.max(max_reads, (z.reads or 0) - before)
        if finished then break end
    end
    PackZip.STEP_BYTES = saved
    assert(max_reads <= 2, "a whole big file in one step: " .. max_reads .. " reads")
    assert(job.result and #job.result.installed == 1)
end)

local function many(n)
    local items = { { "A/theme/theme.json", "{}" } }
    for i = 2, n do items[i] = { "A/theme/f" .. i .. ".json", "{}" } end
    return items
end

t.test("the listing yields every LIST_BATCH entries", function()
    setup()
    newZip(many(60))
    local job = PackZip.installSteps("/in.zip", OPTS)
    local listed = {}
    repeat
        job.step()
        if job.phase == "list" then listed[#listed + 1] = job.listed end
    until job.phase ~= "list"
    eq(listed, { 25, 50, 60 })
    while not job.step() do end
    assert(job.result and #job.result.installed == 1)
end)

t.test("the listing yields once LIST_BUDGET has passed, whatever the count", function()
    setup()
    newZip(many(20))
    local tick = 0
    PackZip._clock = function() tick = tick + 0.03; return tick end
    local job = PackZip.installSteps("/in.zip", OPTS)
    job.step()
    local first = job.listed
    PackZip._clock = nil
    assert(first and first <= 2, "listed " .. tostring(first) .. " past the budget")
    job.cancel()
end)

t.test("a cancel during the listing closes the reader", function()
    setup()
    local z = newZip(many(60))
    local job = PackZip.installSteps("/in.zip", OPTS)
    job.step()
    local f, r, why = job.cancel()
    assert(f and r == nil and why == "Cancelled")
    assert(z.closed)
end)

t.test("a raise mid-file closes the open output file", function()
    local fs = setup()
    local big = png(10, 10) .. string.rep("\0", 3 * PackZip.CHUNK)
    newZip({ { "A/theme/theme.json", "{}" }, { "A/big.png", big } })
    local saved = PackZip.STEP_BYTES
    PackZip.STEP_BYTES = PackZip.CHUNK
    local job = PackZip.installSteps("/in.zip", OPTS)
    local handle
    PackZip._io = { open = function(p, mode)
        local f = fs.io.open(p, mode)
        if f and p:find("big.png", 1, true) then
            local w, c = f.write, f.close
            handle = { closed = false }
            f.close = function(...) handle.closed = true; return c(...) end
            local n = 0
            f.write = function(...)
                n = n + 1
                if n == 2 then error("disk gone") end
                return w(...)
            end
        end
        return f
    end }
    local ok = pcall(function() while not job.step() do end end)
    PackZip._io, PackZip.STEP_BYTES = fs.io, saved
    assert(not ok, "no raise")
    assert(handle and handle.closed, "the output file was left open")
end)

t.test("the real reader frees at once and seeks from the start after the listing", function()
    local src = io.open("lib/bookshelf_pack_zip.lua"):read("*a")
    local close = src:match("function ZipReader:_closeArchive%(%)(.-)\nend\n")
    assert(close and close:find("ffi.gc(a, nil)", 1, true) and close:find("lib.archive_free(a)", 1, true),
        "the archive waits for its finaliser")
    local seek = src:match("function ZipReader:seek%(path%)(.-)\nend\n")
    assert(seek and seek:find("if not self.at_end and self:_scan(path)", 1, true),
        "a seek at the end scans forward first")
end)

t.test("a pack folder never replaces a file, nor a sleep screen a folder", function()
    -- Another spelling of the same name on FAT storage is the same file, so
    -- the swap itself looks at what is there, whatever the name check said.
    local fs = setup({ [PACKS .. "/Autumn"] = "the reader's file", [SLEEP .. "/Mist.png/keep.txt"] = "kept" })
    newZip(autumn({ { "Screensavers/Mist.png", png(10, 10) } }))
    local r = assert(run())
    eq(fs.files[PACKS .. "/Autumn"], "the reader's file")
    eq(fs.files[SLEEP .. "/Mist.png/keep.txt"], "kept")
    assert(r.bad.Autumn and #r.installed == 0 and #r.replaced == 0)
    assert(r.sleep_bad["Mist.png"] and #r.sleep == 0)
end)

t.test("a zip can't put a folder over the reader's ornaments.json", function()
    for _, there in ipairs({ true, false }) do
        local path = PACKS .. "/ornaments.json"
        local fs = setup(there and { [path] = '{"mine":1}' } or nil)
        newZip({ { "ornaments.json/theme/theme.json", '{"a":1}' } })
        local r, why = run()
        assert(r == nil and why:find("Reserved pack name", 1, true), tostring(why))
        eq(fs.files[path], there and '{"mine":1}' or nil)
        assert(not fs.dirs[path])
    end
end)

-- ── The real reader on Android (issue 661) ──────────────────────────────────
-- KOReader's Android build links its libraries into one that offers only the
-- functions in KOReader's own headers. Asking for any other raises, and that
-- took KOReader down when the guide was downloaded.
local function fakeArchive(entries, missing)
    local pos, calls = 0, {}
    local fns = {
        ARCHIVE_OK = 0, ARCHIVE_EOF = 1,
        archive_read_new = function() return {} end, archive_free = function() end,
        archive_read_close = function() end, archive_entry_free = function() end,
        archive_entry_new = function() return {} end,
        archive_read_support_format_zip = function() end, archive_read_support_format_all = function() end,
        archive_read_open_filename = function() pos = 0; return 0 end,
        archive_read_next_header2 = function() pos = pos + 1; return entries[pos] and 0 or 1 end,
        archive_entry_pathname = function() return entries[pos].path end,
        archive_entry_filetype = function() return entries[pos].type end,
        archive_entry_size = function() return #(entries[pos].data or "") end,
        archive_entry_size_is_set = function() return 1 end,
        archive_entry_hardlink = function() return entries[pos].hard end,
        archive_entry_symlink = function() return entries[pos].sym end,
        archive_read_data = function(_a, buf) buf.s = entries[pos].data; entries[pos].data = ""; return #buf.s end,
    }
    local lib = setmetatable({}, { __index = function(_l, k)
        calls[k] = true
        if missing[k] then error("undefined symbol: " .. k, 2) end
        return assert(fns[k], k)
    end })
    local ffi = { gc = function(x) return x end, new = function() return {} end,
                  string = function(x) return type(x) == "table" and x.s or x end }
    return function() return lib, ffi end, calls
end
local ANDROID = { archive_read_support_format_zip = true, archive_entry_hardlink = true,
                  archive_entry_symlink = true, archive_entry_size_is_set = true }
local function someEntries()
    return { { path = "pages/", type = 16384 }, { path = "pages/a.html", type = 32768, data = "hello" },
             { path = "bad", type = 40960, sym = "/etc" } }
end

t.test("the reader works with only the functions KOReader's Android build has", function()
    local lib, calls = fakeArchive(someEntries(), ANDROID)
    PackZip._lib = lib
    local r = assert(PackZip.ZipReader.open("/x.zip"))
    local seen = {}
    local nxt = r:iterate()
    while true do
        local e = nxt()
        if not e then break end
        seen[#seen + 1] = e.path .. ":" .. e.mode .. ":" .. tostring(e.size)
        if e.mode == "file" then eq(r:read(), "hello") end
    end
    r:close()
    eq(table.concat(seen, " "), "pages/:directory:0 pages/a.html:file:5 bad:link:0")
    assert(calls.archive_read_support_format_all, "no format was asked for")
    PackZip._lib = nil
end)

t.test("elsewhere it still opens zips only, and sees links", function()
    local es = someEntries(); es[2].hard = "other"
    local lib, calls = fakeArchive(es, {})
    PackZip._lib = lib
    local r = assert(PackZip.ZipReader.open("/x.zip"))
    local nxt = r:iterate(); nxt()
    eq(nxt().link, true)
    eq(nxt().link, true)
    r:close()
    assert(calls.archive_read_support_format_zip and not calls.archive_read_support_format_all)
    PackZip._lib = nil
end)

t.done()
