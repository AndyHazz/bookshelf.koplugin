-- tests/_test_book_kv_db.lua
-- The per-book settings keys (lib/bookshelf_book_kv: opds_downloads,
-- cover_choices and the rest) as rows in REAL SQLite, and the settings
-- store's move of them out of a real settings file.
--
-- Stubbing the database would prove nothing: the claims worth making here are
-- about what SQLite does (upsert merging, a batched IN read, NULLing one
-- column and leaving its neighbours), so a fake would only assert my own
-- assumptions back at me.
--
-- Needs KOReader's tree for ljsqlite3, and ffi/loadlib must be required FIRST.
-- Skips cleanly under a plain interpreter so run.sh stays green:
--   /usr/lib/koreader/luajit tests/_test_book_kv_db.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local KO = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
local function have_koreader()
    local f = io.open(KO .. "/common/lua-ljsqlite3/init.lua", "r")
    if f then f:close(); return true end
    return false
end
if not have_koreader() then
    print("SKIP: no KOReader tree at " .. KO .. " (set KOREADER_DIR); needs real sqlite")
    os.exit(0)
end
package.path  = KO .. "/frontend/?.lua;" .. KO .. "/common/?.lua;"
             .. KO .. "/common/?/init.lua;" .. KO .. "/?.lua;" .. package.path
package.cpath = KO .. "/common/?.so;" .. KO .. "/libs/?.so;"
             .. KO .. "/?.so;" .. package.cpath
if not pcall(require, "ffi/loadlib") then
    print("SKIP: ffi/loadlib unavailable"); os.exit(0)
end
if not pcall(require, "lua-ljsqlite3/init") then
    print("SKIP: ljsqlite3 will not load here"); os.exit(0)
end

package.loaded["logger"] = { dbg=function() end, info=function() end,
                             warn=function() end, err=function() end }
local TMPDIR = os.getenv("TMPDIR") or "/tmp"
local DBDIR = TMPDIR .. "/bookshelf_book_kv_test"
-- The store lives in settings/bookshelf/ (lib/bookshelf_paths), which the
-- paths module makes once per session; a test that wipes it makes it again.
os.execute("rm -rf '" .. DBDIR .. "' && mkdir -p '" .. DBDIR .. "/bookshelf'")
package.loaded["datastorage"] = { getSettingsDir = function() return DBDIR end }



local Facts = require("lib/bookshelf_book_facts_db")
local KV = require("lib/bookshelf_book_kv")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1 else
        fail = fail + 1
        io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n")
    end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. " got " .. tostring(a) .. " want " .. tostring(b), 2) end
end
local function fresh()
    Facts.close()
    os.execute("rm -rf '" .. DBDIR .. "' && mkdir -p '" .. DBDIR .. "/bookshelf'")
    Facts.forgetMemo()
    KV._reset()
end
local function reopen() Facts.close(); KV._reset() end
local function rows(kind)
    local d = Facts.open()
    return tonumber(d:prepare("SELECT COUNT(*) FROM book_kv WHERE kind = ?"):reset():bind(kind):step()[1])
end

test("values of each kind survive a new session", function()
    fresh()
    eq(KV.available(), true)
    eq(KV.read("cover_choices"), nil, "empty reads as an unset key")
    eq(KV.save("cover_choices", { ["/a.epub"] = { label = "Apple Books" }, ["/b.epub"] = {} }), true)
    KV.save("page_count_skip_v2", { ["/c.pdf"] = 123456, ["/d.pdf"] = -1 })
    KV.save("genre_source", { ["/a.epub"] = "calibre" })
    KV.save("opds_descriptions", { ["/a.epub"] = "A blurb, with \"quotes\" and\nlines." })
    reopen()
    eq(KV.read("cover_choices")["/a.epub"].label, "Apple Books")
    eq(type(KV.read("cover_choices")["/b.epub"]), "table")
    eq(KV.read("page_count_skip_v2")["/c.pdf"], 123456)
    eq(KV.read("page_count_skip_v2")["/d.pdf"], -1)
    eq(KV.read("genre_source")["/a.epub"], "calibre")
    eq(KV.read("opds_descriptions")["/a.epub"], "A blurb, with \"quotes\" and\nlines.")
end)

test("a save writes only what changed; read hands out the live map", function()
    fresh()
    local m = {}
    for i = 1, 300 do m["/b/" .. i .. ".epub"] = "/dl/" .. i .. ".epub" end
    KV.save("opds_downloads", m)
    eq(rows("opds_downloads"), 300)
    local live = KV.read("opds_downloads")
    eq(live, m, "the same table: no copy per read")
    live["/b/1.epub"] = nil
    live["/b/new.epub"] = "/dl/new.epub"
    KV.save("opds_downloads", live)
    reopen()
    local back = KV.read("opds_downloads")
    eq(back["/b/1.epub"], nil); eq(back["/b/new.epub"], "/dl/new.epub"); eq(back["/b/2.epub"], "/dl/2.epub")
    eq(rows("opds_downloads"), 300)
    KV.delete("opds_downloads")
    eq(rows("opds_downloads"), 0)
    eq(KV.read("opds_downloads"), nil)
end)

-- The settings store, with KOReader's own LuaSettings writing the file.
local SF = DBDIR .. "/bookshelf/settings.lua"
local function writeMain(t)
    os.execute("mkdir -p '" .. DBDIR .. "/bookshelf'")
    local f = assert(io.open(SF, "w"))
    f:write("return " .. require("dump")(t) .. "\n"); f:close()
end
local function readMain() return dofile(SF) end
-- KOReader's own settings, which the store's first open looks into.
_G.G_reader_settings = { readSetting = function() return nil end, delSetting = function() end }
local function openStore()
    for k in pairs(package.loaded) do
        if k:match("^lib/bookshelf_") and k ~= "lib/bookshelf_book_facts_db" then package.loaded[k] = nil end
    end
    reopen()
    package.loaded["lib/bookshelf_book_kv"] = nil
    KV = require("lib/bookshelf_book_kv")
    return require("lib/bookshelf_settings_store")
end

test("the settings store moves the per-book keys out of the file, once", function()
    fresh()
    writeMain({ aux_data_relocated_v3 = true, chip_font_scale = 110,
        cover_choices = { ["/a.epub"] = { label = "Google Books" } },
        genre_source = { ["/a.epub"] = "embedded" },
        page_count_skip_v2 = { ["/big.pdf"] = 99 },
        opds_downloads = { ["opds://x"] = "/books/x.epub" },
        opds_descriptions = { ["/books/x.epub"] = "Desc" } })
    local Store = openStore()
    eq(Store.read("cover_choices")["/a.epub"].label, "Google Books")
    eq(Store.genreSource("/a.epub"), "embedded")
    eq(Store.read("page_count_skip_v2")["/big.pdf"], 99)
    local main = readMain()
    for _i, k in ipairs({ "cover_choices", "genre_source", "page_count_skip_v2", "opds_downloads", "opds_descriptions" }) do
        eq(main[k], nil, k .. " left in the settings file")
        eq(rows(k), 1, k .. " rows")
    end
    eq(main.aux_data_relocated_v4, true); eq(main.aux_data_relocated_v3, nil)
    eq(main.chip_font_scale, 110, "other settings untouched")
    Store.setGenreSource("/b.epub", "hardcover")
    eq(readMain().genre_source, nil, "a new value goes to the database, not the file")
    eq(rows("genre_source"), 2)
end)

test("a key written to the file while the database was away is taken over", function()
    -- (continues from the moved state above)
    local main = readMain()
    main.cover_choices = { ["/z.epub"] = { label = "Open Library" } }
    writeMain(main)
    local Store = openStore()
    eq(Store.read("cover_choices")["/z.epub"].label, "Open Library")
    eq(Store.read("cover_choices")["/a.epub"].label, "Google Books", "what the database held is kept")
    eq(readMain().cover_choices, nil)
end)

io.write(string.format("PASS %d  FAIL %d\n", pass, fail))
os.exit(fail == 0 and 0 or 1)
