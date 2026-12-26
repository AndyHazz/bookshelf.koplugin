-- Unit test for lib/bookshelf_pack_zip.lua: the entry checks that gate an
-- uploaded shop zip, and the image header reader.
package.path = "./?.lua;./?/init.lua;" .. package.path
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }

local PackZip = dofile("lib/bookshelf_pack_zip.lua")
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

local function F(path, size) return { path = path, mode = "file", size = size or 10 } end
local function D(path) return { path = path, mode = "directory", size = 0 } end

t.test("a single pack zip", function()
    local plan = assert(PackZip.check({
        D("Autumn/"), D("Autumn/theme/"), F("Autumn/theme/theme.json"),
        F("Autumn/Owl.png"), F("Instructions.txt"),
    }))
    assert(#plan.pack_names == 1 and plan.pack_names[1] == "Autumn")
    local owl
    for _, f in ipairs(plan.packs.Autumn) do if f.path == "Autumn/Owl.png" then owl = f end end
    assert(owl and owl.rel == "Owl.png")
    -- The shop's own instructions beside the pack: not worth a "Skipped" line.
    assert(plan.skipped["Instructions.txt"] == nil)
end)

t.test("loose readme files are left out of skipped, other loose files are not", function()
    local plan = assert(PackZip.check({
        F("Autumn/theme/theme.json"), F("README.md"), F("Guide.PDF"), F("read me.html"),
        F("notes.rtf"), F("Halloween.zip"), F("cover.png"),
    }))
    for _, n in ipairs({ "README.md", "Guide.PDF", "read me.html", "notes.rtf" }) do
        assert(plan.skipped[n] == nil, n)
    end
    assert(plan.skipped["Halloween.zip"] == "Not in a folder")
    assert(plan.skipped["cover.png"] == "Not in a folder")
end)

t.test("a bundle: packs, sleep screens, instructions", function()
    local plan = assert(PackZip.check({
        F("Halloween/theme/theme.json"), F("Planks/theme/plank.png"),
        F("Screensavers/Orbital screensaver.png"), F("Screensaver/Mistwood screensaver.png"),
        F("Pack instructions/a.txt"), F("Pack instructions/Read me.PDF"),
    }))
    assert(#plan.pack_names == 2)
    assert(#plan.sleep == 2)
    -- The bundle's own instructions folder: readmes only, so no "Skipped" line.
    assert(plan.skipped["Pack instructions"] == nil)
end)

t.test("a folder without theme/ holding anything besides readmes is still skipped", function()
    local plan = assert(PackZip.check({ F("Notes/a.txt"), F("Notes/b.png"), D("Empty/") }))
    assert(plan.skipped["Notes"] == "No theme folder")
    assert(plan.skipped["Empty"] == "No theme folder")
end)

t.test("a folder without theme/ is skipped, not installed", function()
    local plan = assert(PackZip.check({ F("Loose/a.png"), F("Loose/b.json") }))
    assert(#plan.pack_names == 0 and plan.packs.Loose == nil)
    assert(plan.skipped["Loose"])
end)

t.test("rejects .. , absolute, backslash, control chars", function()
    for _, p in ipairs({ "../x.png", "/etc/x", "A\\b.png", "A/b\1.png", "A/./b.png" }) do
        local plan, reason = PackZip.check({ F(p) })
        assert(plan == nil, p)
        assert(reason and reason:find(p, 1, true), "reason names " .. p .. ": " .. tostring(reason))
    end
end)

t.test("rejects links and devices", function()
    for _, m in ipairs({ "link", "block" }) do
        assert(PackZip.check({ { path = "A/theme/x.png", mode = m, size = 1 } }) == nil, m)
    end
end)

t.test("rejects case-insensitive duplicates", function()
    assert(PackZip.check({ F("A/theme/x.png"), F("A/theme/X.PNG") }) == nil)
end)

t.test("rejects too many entries, too big, too long, too deep", function()
    local many = {}
    for i = 1, 2001 do many[i] = F("A/theme/f" .. i .. ".png") end
    assert(PackZip.check(many) == nil)
    local ok = {}
    for i = 1, 2000 do ok[i] = F("A/theme/f" .. i .. ".png") end
    assert(PackZip.check(ok))
    assert(PackZip.check({ F("A/theme/x.png", 40 * 2^20 + 1) }) == nil)
    assert(PackZip.check({ F("A/theme/x.png", 40 * 2^20) }))
    assert(PackZip.check({ F("Zz/theme/\0z.png") }) == nil, "NUL")
    assert(PackZip.check({ F("Zz/theme/zebra.png") }), "z is fine")
    local big = {}
    for i = 1, 11 do big[i] = F("A/theme/b" .. i .. ".png", 40 * 2^20) end
    assert(PackZip.check(big) == nil, "total 440 MB")
    assert(PackZip.check({ F("A/theme/" .. string.rep("x", 256)) }) == nil)
    assert(PackZip.check({ F("A/theme/a/b/c/x.png") }) == nil, "depth 4")
    assert(PackZip.check({ F("A/theme/a/b/x.png") }), "depth 3")
    -- 10 x 40 MB is exactly 400 MB and passes; one more byte tips it over
    local tot = {}
    for i = 1, 10 do tot[i] = F("A/theme/b" .. i .. ".png", 40 * 2^20) end
    assert(PackZip.check(tot))
    tot[11] = F("A/theme/c.png", 1)
    assert(PackZip.check(tot) == nil)
end)

t.test("a size that isn't a non-negative number rejects", function()
    for _, s in ipairs({ -1, 0 / 0, math.huge }) do
        assert(PackZip.check({ { path = "A/theme/x.png", mode = "file", size = s } }) == nil)
    end
    assert(PackZip.check({ { path = "A/theme/x.png", mode = "file", size = "5" } }) == nil)
    assert(PackZip.check({ { path = "A/theme/x.png", mode = "file" } }) == nil)
end)

t.test("other file types inside a pack are skipped, never kept", function()
    local plan = assert(PackZip.check({
        F("A/theme/theme.json"), F("A/run.lua"), F("A/x.sh"),
    }))
    assert(#plan.packs.A == 1 and plan.packs.A[1].rel == "theme/theme.json")
    assert(plan.skipped_files == 2)
end)

t.test("only images directly in the sleep screen folder", function()
    local plan = assert(PackZip.check({
        F("Screensavers/sub/x.png"), F("Screensavers/x.txt"), F("Screensavers/ok.JPG"),
    }))
    assert(#plan.sleep == 1 and plan.sleep[1].name == "ok.JPG")
end)

t.test("names with spaces, accents and quotes pass", function()
    local plan = assert(PackZip.check({
        F("Totally 80s/theme/theme.json"), F("Macabre/D'Orbigny \195\169.png"),
        F("Macabre/theme/theme.json"),
    }))
    assert(plan.packs["Totally 80s"] and plan.packs.Macabre)
    local found
    for _, f in ipairs(plan.packs.Macabre) do
        if f.rel == "D'Orbigny \195\169.png" then found = true end
    end
    assert(found)
end)

t.test("reserved and dot pack names reject", function()
    -- A dot folder at the top is skipped, never a pack.
    local hp = assert(PackZip.check({ F(".hidden/theme/theme.json") }))
    assert(#hp.pack_names == 0 and hp.skipped[".hidden"])
    local saved = PackZip._tp
    PackZip._tp = { isReserved = function(n) return n == "Plain" end }
    assert(PackZip.check({ F("Plain/theme/theme.json") }) == nil)
    assert(PackZip.check({ F("Other/theme/theme.json") }))
    -- The reader's own file in the packs folder, in any case.
    assert(PackZip.check({ F("ornaments.json/theme/theme.json") }) == nil)
    assert(PackZip.check({ F("Ornaments.JSON/theme/theme.json") }) == nil)
    assert(PackZip.check({ F("Ornaments/theme/theme.json") }))
    PackZip._tp = saved
end)

t.test("imageSize reads PNG and JPEG", function()
    local function be32(n)
        return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
            math.floor(n / 256) % 256, n % 256)
    end
    local png = "\137PNG\r\n\26\n" .. be32(13) .. "IHDR" .. be32(1440) .. be32(1920)
    local w, h = PackZip.imageSize(png)
    assert(w == 1440 and h == 1920)
    local function be16(n) return string.char(math.floor(n / 256), n % 256) end
    local jpg = "\255\216\255\224" .. be16(16) .. string.rep("\0", 14)
        .. "\255\192" .. be16(17) .. "\8" .. be16(600) .. be16(800) .. string.rep("\0", 10)
    w, h = PackZip.imageSize(jpg)
    assert(w == 800 and h == 600, tostring(w) .. "x" .. tostring(h))
    assert(PackZip.imageSize("garbage") == nil)
    assert(PackZip.imageSize("") == nil)
    assert(PackZip.imageSize(nil) == nil)
end)

t.test("collisions through folders, case and trailing dots reject", function()
    local function bad(list, name)
        local plan, reason = PackZip.check(list)
        assert(plan == nil, name)
        assert(reason, name)
    end
    bad({ F("Autumn/theme/a.png"), F("autumn/theme/b.png") }, "top case")
    bad({ F("A./theme/a.png"), F("A/theme/a.png") }, "trailing dot")
    bad({ F("A/theme/a.png "), F("A/theme/a.png") }, "trailing space")
    bad({ F("A/theme/X/y.png"), F("A/theme/x") }, "file vs folder case")
    bad({ F("A/theme/x.png"), F("A/theme/x.png/y.png") }, "file under file")
    bad({ F("A/theme/x.png/y.png"), F("A/theme/x.png") }, "file under file, reversed")
end)

t.test("a __MACOSX folder is skipped, not rejected", function()
    local plan = assert(PackZip.check({
        F("Autumn/theme/theme.json"), F("__MACOSX/Autumn/._Owl.png"), F("__macosx/._x"),
    }))
    assert(#plan.pack_names == 1 and plan.pack_names[1] == "Autumn")
    assert(plan.skipped["__MACOSX"] and plan.skipped["__macosx"])
end)

t.test("hidden files are skipped, never extracted; . and .. still reject", function()
    local plan = assert(PackZip.check({
        D("Autumn/"), F("Autumn/theme/theme.json"), F("Autumn/.DS_Store"),
        F("Autumn/theme/._x.png"), D("Autumn/.git/"), F("Autumn/.git/config"),
        F(".DS_Store"), F(".trash/theme/theme.json"),
    }))
    eq(plan.pack_names, { "Autumn" })
    eq(#plan.packs.Autumn, 1)
    eq(plan.packs.Autumn[1].path, "Autumn/theme/theme.json")
    eq(plan.skipped_files, 3)
    assert(plan.skipped[".DS_Store"] and plan.skipped[".trash"])
    for _, p in ipairs({ "Autumn/./x.png", "Autumn/../x.png", "Autumn/.git/../../x.png", ".." }) do
        local bad, reason = PackZip.check({ F("Autumn/theme/theme.json"), F(p) })
        assert(bad == nil, p)
        assert(reason:find("Unsafe path", 1, true), p .. ": " .. tostring(reason))
    end
    -- Destinations stay strict.
    assert(not PackZip.safeName(".DS_Store"))
end)

t.test("names FAT storage refuses are refused by name", function()
    for _, c in ipairs({ ":", "*", "?", '"', "<", ">", "|" }) do
        local p = "Autumn/theme/a" .. c .. "b.png"
        local plan, reason = PackZip.check({ F("Autumn/theme/theme.json"), F(p) })
        assert(plan == nil, p)
        eq(reason, "Name not allowed on e-reader storage: " .. p)
        local ok, kind = PackZip.safeName("a" .. c .. "b")
        assert(ok == false and kind == "storage", c)
    end
end)

t.test("jpeg walk is strict", function()
    local function be16(n) return string.char(math.floor(n / 256), n % 256) end
    local function sof(w, h, m)
        return "\255" .. string.char(m or 0xC0) .. be16(17) .. "\8" .. be16(h) .. be16(w) .. "\3" .. string.rep("\0", 9)
    end
    local SOI = "\255\216"
    local w, h = PackZip.imageSize(SOI .. sof(100, 50))
    assert(w == 100 and h == 50)
    w, h = PackZip.imageSize(SOI .. "\255\255\255" .. sof(7, 8, 0xC2))
    assert(w == 7 and h == 8, "fill bytes")
    -- decoy: FF 00 hides a big SOF-looking body ahead of a small real one
    local fake = sof(20000, 20000):sub(2)
    assert(PackZip.imageSize(SOI .. "\255\0" .. fake .. sof(100, 100)) == nil, "FF 00")
    assert(PackZip.imageSize(SOI .. "\255\16" .. be16(4) .. "xx" .. sof(100, 100)) == nil, "reserved")
    assert(PackZip.imageSize(SOI .. "\255\218" .. be16(4) .. "xx" .. sof(100, 100)) == nil, "SOS first")
    assert(PackZip.imageSize(SOI .. "\255\217" .. sof(100, 100)) == nil, "EOI first")
    assert(PackZip.imageSize(SOI .. SOI .. sof(100, 100)) == nil, "second SOI")
    assert(PackZip.imageSize(SOI .. "x" .. sof(100, 100)) == nil, "junk where a marker goes")
    w = PackZip.imageSize(SOI .. "\255\225" .. be16(6) .. "abcd" .. sof(9, 9))
    assert(w == 9, "APP segment skipped")
end)

t.done()
