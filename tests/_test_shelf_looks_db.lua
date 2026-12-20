-- tests/_test_shelf_looks_db.lua
-- Arrange's per-book looks and Sizes (lib/bookshelf_shelf_looks), driven
-- against REAL SQLite, and their move out of the settings file.
--
-- Stubbing the database would prove nothing: the claims worth making here are
-- about what SQLite does (upsert merging, a batched IN read, NULLing one
-- column and leaving its neighbours), so a fake would only assert my own
-- assumptions back at me.
--
-- Needs KOReader's tree for ljsqlite3, and ffi/loadlib must be required FIRST.
-- Skips cleanly under a plain interpreter so run.sh stays green:
--   /usr/lib/koreader/luajit tests/_test_shelf_looks_db.lua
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
local DBDIR = TMPDIR .. "/bookshelf_shelf_looks_test"
-- The store lives in settings/bookshelf/ (lib/bookshelf_paths), which the
-- paths module makes once per session; a test that wipes it makes it again.
os.execute("rm -rf '" .. DBDIR .. "' && mkdir -p '" .. DBDIR .. "/bookshelf'")
package.loaded["datastorage"] = { getSettingsDir = function() return DBDIR end }


-- The shelves, as the settings file holds them.
local tabs, saves = {}, 0
package.loaded["lib/bookshelf_tab_model"] = {
    load = function() return tabs end,
    save = function(t) tabs = t; saves = saves + 1 end,
    saveDeferred = function(t) tabs = t end,
    getById = function(id) for _i, t in ipairs(tabs) do if t.id == id then return t end end end,
    _generation = 0,
}
local bumps = 0
package.loaded["lib/bookshelf_settings_store"] = { bump = function() bumps = bumps + 1 end }

local Facts = require("lib/bookshelf_book_facts_db")
local L = require("lib/bookshelf_shelf_looks")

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
local function fresh(t)
    Facts.close()
    os.execute("rm -rf '" .. DBDIR .. "' && mkdir -p '" .. DBDIR .. "/bookshelf'")
    Facts.forgetMemo()
    L._reset()
    tabs, saves = t or { { id = "home" } }, 0
end
-- reopen(): a new session, reading off disk.
local function reopen()
    Facts.close()
    L._reset()
end

test("a look and a Size survive a new session, one row per book", function()
    fresh()
    L.setPose("home", "/b/a.epub", "flat")
    L.setSize("home", "/b/a.epub", 85)
    L.setSize("home", "/b/c.epub", 120)
    reopen()
    eq(L.poses("home")["/b/a.epub"], "flat")
    eq(L.sizes("home")["/b/a.epub"], 85)
    eq(L.sizes("home")["/b/c.epub"], 120)
    eq(L.poses("home")["/b/c.epub"], nil)
    eq(saves, 0, "the settings file was not written")
    assert(bumps > 0, "the caches keyed on the settings generation were not told")
end)

test("back to usual: the row goes; shelves are kept apart", function()
    fresh({ { id = "home" }, { id = "custom_1" } })
    L.setPose("home", "/b/a.epub", "out")
    L.setPose("custom_1", "/b/a.epub", "spine")
    L.setPose("home", "/b/a.epub", nil)
    L.setSize("custom_1", "/b/a.epub", 100)
    reopen()
    eq(L.poses("home"), nil)
    eq(L.poses("custom_1")["/b/a.epub"], "spine")
    eq(L.sizes("custom_1"), nil, "100 is the usual size: nothing stored")
    local d = Facts.open()
    local n = d:prepare("SELECT COUNT(*) FROM shelf_looks"):reset():step()[1]
    eq(tonumber(n), 1)
end)

test("dropBook, clearPoses (Sizes stay) and dropShelf", function()
    fresh({ { id = "home" }, { id = "custom_1" } })
    L.setPose("home", "/b/a.epub", "out"); L.setSize("home", "/b/a.epub", 90)
    L.setPose("home", "/b/b.epub", "flat"); L.setSize("home", "/b/b.epub", 110)
    L.dropBook("home", "/b/a.epub")
    L.clearPoses("home")
    L.setPose("custom_1", "/b/z.epub", "flat")
    L.dropShelf("custom_1")
    reopen()
    eq(L.poses("home"), nil)
    eq(L.sizes("home")["/b/a.epub"], nil)
    eq(L.sizes("home")["/b/b.epub"], 110)
    eq(L.poses("custom_1"), nil, "a new shelf given the id starts clean")
end)

test("moved out of the settings: maps and a Choose for each book shelf's sets", function()
    fresh({
        { id = "home", spine_poses = { ["/b/a.epub"] = "out", ["/b/x.epub"] = "bogus" },
          spine_sizes = { ["/b/a.epub"] = 80, ["/b/b.epub"] = 125 } },
        { id = "custom_1", spine_face_out = { chosen = true,
            spine = { ["/b/s.epub"] = true }, flat = { ["/b/f.epub"] = true, ["/b/g.epub"] = false } },
          spine_poses = { ["/b/f.epub"] = "out" } },
        { id = "custom_2", label = "untouched" },
    })
    eq(L.poses("home")["/b/a.epub"], "out")
    eq(L.poses("home")["/b/x.epub"], nil, "only real looks move")
    eq(L.sizes("home")["/b/b.epub"], 125)
    local p1 = L.poses("custom_1")
    eq(p1["/b/s.epub"], "spine"); eq(p1["/b/f.epub"], "out", "the map wins over the old set")
    eq(p1["/b/g.epub"], nil)
    eq(saves, 1, "the shelves saved once, without the maps")
    eq(tabs[1].spine_poses, nil); eq(tabs[1].spine_sizes, nil)
    eq(tabs[2].spine_face_out, "all", "a Choose for each book shelf is All books with its looks")
    eq(tabs[3].label, "untouched")
    reopen()
    eq(L.poses("custom_1")["/b/s.epub"], "spine", "on disk")
    eq(saves, 1, "nothing left to move: no second save")
end)

test("a move cut short before the save repeats without harm", function()
    local before = {
        { id = "home", spine_poses = { ["/b/a.epub"] = "flat" }, spine_sizes = { ["/b/a.epub"] = 75 } },
    }
    fresh(before)
    -- The rows are written, then the save never lands (KOReader killed).
    package.loaded["lib/bookshelf_tab_model"].save = function() error("killed") end
    eq(L.poses("home")["/b/a.epub"], "flat")
    package.loaded["lib/bookshelf_tab_model"].save = function(t) tabs = t; saves = saves + 1 end
    tabs = { { id = "home", spine_poses = { ["/b/a.epub"] = "flat" }, spine_sizes = { ["/b/a.epub"] = 75 } } }
    reopen()
    eq(L.poses("home")["/b/a.epub"], "flat")
    eq(L.sizes("home")["/b/a.epub"], 75)
    eq(tabs[1].spine_poses, nil, "moved this time")
end)

io.write(string.format("PASS %d  FAIL %d\n", pass, fail))
os.exit(fail == 0 and 0 or 1)
