-- Open-crash breaker for the start menu.
--
-- Two responsibilities, both cheap:
--   * guard(fn): run a module render under pcall so a Lua error degrades to a
--     fallback row instead of taking down the whole build. NO disk writes -
--     this is the hot path (once per module per open) and flushing bookshelf.lua
--     here was the dominant cost of opening the menu on e-ink.
--   * armOpen/endOpen/openCrashed: a single persisted "open in progress" marker.
--     Armed before the menu is shown, cleared after the first paint. If still
--     set at the next open, the previous open crashed before painting (a paint
--     segfault, or a render hard-crash that safeText didn't prevent) -> open in
--     safe mode. This is the recovery layer; safeText is the prevention layer.
--     The marker is a 0-byte file: as a settings key, every open rewrote the
--     whole settings file twice.
--
-- The store is injected (read/save/delete) so this is unit-testable without
-- KOReader's LuaSettings; it only holds the key an earlier version kept.
package.path = "./?.lua;./?/init.lua;" .. package.path

local Breaker = dofile("lib/bookshelf_module_breaker.lua")
local helpers = dofile("tests/_helpers.lua")
local t, eq = helpers.runner(), helpers.eq

-- In-memory store that counts writes, so we can assert guard() touches no disk.
local function fakeStore()
    local data = {}
    local writes = 0
    return {
        _data = data,
        writes = function() return writes end,
        read = function(key, default)
            local v = data[key]
            if v == nil then return default end
            return v
        end,
        save = function(key, value) data[key] = value; writes = writes + 1 end,
        delete = function(key) data[key] = nil; writes = writes + 1 end,
    }
end

t.test("guard runs fn and returns its value", function()
    local ok, res = Breaker.guard(function() return "widget" end)
    assert(ok == true and res == "widget")
end)

t.test("guard catches a Lua error and reports failure", function()
    local ok, err = Breaker.guard(function() error("boom") end)
    assert(ok == false, "a thrown render must report failure")
    assert(tostring(err):find("boom"), "the error should be returned")
end)

t.test("guard performs NO store writes (hot path stays off disk)", function()
    local store = fakeStore()
    Breaker.guard(function() return "w" end)
    Breaker.guard(function() error("x") end)
    assert(store.writes() == 0,
        "guard must not flush settings; got " .. store.writes() .. " writes")
end)

-- The start menu's marker file, at a temp path (no DataStorage here).
local OPEN_MARK = os.tmpname()
os.remove(OPEN_MARK)

t.test("a clean open arms then ends; nothing looks crashed", function()
    local store = fakeStore()
    Breaker.armOpen(store, OPEN_MARK)
    assert(Breaker.openCrashed(store, OPEN_MARK) == true,
        "while armed and not ended, an open is in-flight")
    Breaker.endOpen(store, OPEN_MARK)
    assert(Breaker.openCrashed(store, OPEN_MARK) == false,
        "a completed paint clears the open marker")
end)

t.test("an open that armed but never ended is detected as crashed", function()
    local store = fakeStore()
    Breaker.armOpen(store, OPEN_MARK)
    -- ...paint segfaults before endOpen. Next open sees the stuck marker:
    assert(Breaker.openCrashed(store, OPEN_MARK) == true)
    Breaker.endOpen(store, OPEN_MARK)
end)

t.test("openCrashed is false on a fresh store", function()
    assert(Breaker.openCrashed(fakeStore(), OPEN_MARK) == false)
end)

t.test("an open writes nothing to the settings store", function()
    -- It was a key there: arming and clearing it rewrote the whole settings
    -- file twice per open (on a PW5, dump's sorted serialisation of every
    -- key, and LuaJIT compiling traces for it on each open).
    local store = fakeStore()
    for _i = 1, 3 do
        Breaker.openCrashed(store, OPEN_MARK)
        Breaker.armOpen(store, OPEN_MARK)
        Breaker.endOpen(store, OPEN_MARK)
    end
    assert(store.writes() == 0, "settings writes per open: " .. store.writes())
end)

t.test("a marker an earlier version left in the settings still means a crash, and goes once", function()
    local store = fakeStore()
    store._data[Breaker.OPEN_KEY] = true          -- crashed just before the upgrade
    assert(Breaker.openCrashed(store, OPEN_MARK) == true, "safe mode lost across the upgrade")
    Breaker.armOpen(store, OPEN_MARK)
    assert(store._data[Breaker.OPEN_KEY] == nil, "the old key stays and reads as a crash for ever")
    eq(store.writes(), 1)
    Breaker.endOpen(store, OPEN_MARK)
    Breaker.armOpen(store, OPEN_MARK)
    Breaker.endOpen(store, OPEN_MARK)
    eq(store.writes(), 1, "the old key removed again on a later open")
    assert(Breaker.openCrashed(store, OPEN_MARK) == false)
end)

t.test("arming after the cache folder was cleared makes the folder again", function()
    -- Paths makes a folder only on its first use, so once the cache was
    -- cleared mid-session every later arm failed quietly: no crash net.
    local real_lfs = package.loaded["libs/libkoreader-lfs"]
    package.loaded["libs/libkoreader-lfs"] = {
        attributes = function(p, what)
            local h = io.popen("test -d '" .. p .. "' && echo d || (test -e '" .. p .. "' && echo f)")
            local r = h:read("*l"); h:close()
            local mode = (r == "d" and "directory") or (r == "f" and "file") or nil
            if what == "mode" then return mode end
            return mode and { mode = mode } or nil
        end,
        mkdir = function(p) return os.execute("mkdir '" .. p .. "'") end,
    }
    local dir = os.tmpname(); os.remove(dir)
    os.execute("mkdir -p '" .. dir .. "/cache/bookshelf'")
    local mark = dir .. "/cache/bookshelf/start_menu_inflight"
    Breaker.armOpen(nil, mark)
    assert(Breaker.fileCrashed(mark), "first arm")
    Breaker.endOpen(nil, mark)
    os.execute("rm -rf '" .. dir .. "/cache'")          -- the cache cleared
    Breaker.armOpen(nil, mark)
    local ok = Breaker.fileCrashed(mark)
    os.execute("rm -rf '" .. dir .. "'")
    package.loaded["libs/libkoreader-lfs"] = real_lfs
    assert(ok, "the marker was not made: the start menu has no crash net")
end)

-- File-marker variant for the home-screen hero (lib/bookshelf_widget). The hero
-- repaints far more often than the menu opens, so its marker is a 0-byte
-- sentinel FILE (a directory-entry write) rather than a settings-store flush.
-- Same arm/clear/crashed semantics, exercised against a real temp path.
local HERO_MARK = os.tmpname()
os.remove(HERO_MARK) -- tmpname creates the file; start from "not armed"

t.test("fileCrashed is false before arming", function()
    assert(Breaker.fileCrashed(HERO_MARK) == false)
end)

t.test("a clean hero paint arms then ends; nothing looks crashed", function()
    Breaker.armFile(HERO_MARK)
    assert(Breaker.fileCrashed(HERO_MARK) == true,
        "while armed and not ended, a hero paint is in-flight")
    Breaker.endFile(HERO_MARK)
    assert(Breaker.fileCrashed(HERO_MARK) == false,
        "a survived paint clears the sentinel")
end)

t.test("an armed-but-never-ended hero paint is detected as crashed", function()
    Breaker.armFile(HERO_MARK)
    -- ...paint segfaults before endFile. Next launch sees the stuck sentinel:
    assert(Breaker.fileCrashed(HERO_MARK) == true)
    Breaker.endFile(HERO_MARK) -- cleanup
end)

t.test("file-marker calls tolerate a nil path (DataStorage unavailable)", function()
    -- heroMarkerPath returns nil under the standalone runner; the helpers must
    -- no-op rather than error so the widget's pcall-wrapped calls stay quiet.
    Breaker.armFile(nil)
    Breaker.endFile(nil)
    assert(Breaker.fileCrashed(nil) == false)
end)

t.done()
