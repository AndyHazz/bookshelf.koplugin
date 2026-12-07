-- tests/_test_position_store.lua
-- The shelf's place has a file of its own.
--
-- Which shelf, which page, the drill and the ornament deal of that page are
-- saved after every bout of paging. In the main settings file each of those
-- saves rewrote all of it (48 KB on a PW5, written twice with its backup),
-- for a few numbers. They live in settings/bookshelf/position.lua, and the
-- paging save flushes only that, plus the main file when a deferred main key
-- is waiting (a pinch's columns ride the same save).
package.path = "./?.lua;./?/init.lua;" .. package.path

local MAIN = "/tmp/bs-pos-test/bookshelf/settings.lua"
local files, flushes = {}, {}
local FLUSH_FAILS = false
os.execute("rm -rf /tmp/bs-pos-test")
package.loaded["datastorage"] = {
    getDataDir = function() return "/tmp/bs-pos-test-data" end,
    getSettingsDir = function() return "/tmp/bs-pos-test" end,
}
package.loaded["logger"] = { dbg = function() end, info = function() end, warn = function() end, err = function() end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }
package.loaded["luasettings"] = {
    open = function(_self, path)
        files[path] = files[path] or {}
        local data = files[path]
        return {
            readSetting = function(_, k) return data[k] end,
            saveSetting = function(_, k, v) data[k] = v end,
            delSetting  = function(_, k) data[k] = nil end,
            isTrue      = function(_, k) return data[k] == true end,
            nilOrTrue   = function(_, k) return data[k] == nil or data[k] == true end,
            -- Writes the file as LuaSettings does (its tail is what the store
            -- checks); FLUSH_FAILS cuts it short, as a full disk would.
            flush       = function()
                flushes[path] = (flushes[path] or 0) + 1
                os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'")
                local f = io.open(path, "wb")
                if f then
                    f:write(FLUSH_FAILS and "-- x\nreturn {\n    [\"a" or "-- x\nreturn {\n}\n")
                    f:close()
                end
            end,
        }
    end,
}
_G.G_reader_settings = { readSetting = function() end, delSetting = function() end, flush = function() end }
files[MAIN] = { migrated = true, reader_keys_moved = true, aux_data_relocated_v2 = true,
                active_chip = "series", active_cursor = 41,     -- an upgrade: still in the main file
                home_expanded = true }

local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
package.loaded["lib/bookshelf_settings_store"] = nil
local Store = dofile("lib/bookshelf_settings_store.lua")
local POS
for p in pairs(files) do if p ~= MAIN then POS = p end end

local function posPath()
    for p in pairs(files) do if p:find("position.lua", 1, true) then return p end end
end

t.test("an upgrade keeps its place: read from the main file until the first save", function()
    eq(Store.read("active_chip"), "series")
    eq(Store.read("active_cursor"), 41)
end)

t.test("an upgrade keeps full screen: isTrue reads the main file's copy until the first save", function()
    -- The shelf reads it with isTrue at startup; read() fell back to the old
    -- place and isTrue did not, so a shelf left full screen opened collapsed.
    eq(Store.isTrue("home_expanded"), true)
    eq(Store.nilOrTrue("home_expanded"), true)
end)

t.test("full screen is part of the place: saved to the small file", function()
    -- Swiping up or down saved it to the main file: a whole-file rewrite at
    -- the next pause (128-1116 ms on a PW5) for one boolean.
    Store.saveDeferred("home_expanded", false)
    local P = assert(posPath(), "no position file")
    eq(files[P].home_expanded, false)
    eq(Store.isTrue("home_expanded"), false, "the new place does not win over the old one")
    eq(Store.nilOrTrue("home_expanded"), false)
    eq(files[MAIN].home_expanded, nil, "the old copy would be read back")
    Store.flushPending()                          -- the one main write that drops it
end)

t.test("the place is saved to its own file, not the main one", function()
    for _i, k in ipairs({ "active_chip", "active_cursor", "active_page", "drill_path", "orn_resume" }) do
        Store.saveDeferred(k, k == "drill_path" and {} or 7)
    end
    local P = assert(posPath(), "no position file")
    eq(files[P].active_cursor, 7)
    eq(Store.read("active_cursor"), 7, "the new place does not win over the old one")
    eq(files[MAIN].active_cursor, nil, "the old copy stays in the main file, to be read back")
end)

t.test("a paging save writes the small file only", function()
    Store.flushPending()   -- the upgrade's one removal from the main file
    flushes = {}
    Store.saveDeferred("active_cursor", 9)
    Store.flushPending()
    eq(flushes[posPath()], 1)
    eq(flushes[MAIN], nil, "the whole main file was rewritten for the page number")
end)

t.test("a deferred main key waiting goes with it, once", function()
    flushes = {}
    Store.saveDeferred("bookshelf_columns", 5)
    Store.flushPending()
    eq(flushes[MAIN], 1, "a pinch's columns were lost")
    Store.flushPending()
    eq(flushes[MAIN], 1, "written again with nothing waiting")
end)

t.test("a full flush writes the main file, and the place only when it moved", function()
    flushes = {}
    Store.flush()
    eq(flushes[MAIN], 1); eq(flushes[posPath()], nil, "the place rewritten unchanged")
    Store.saveDeferred("active_cursor", 17)
    Store.flush()
    eq(flushes[MAIN], 2); eq(flushes[posPath()], 1)
end)

t.test("paging there and back between two saves writes nothing", function()
    -- Each write serialises the file (dump's sorted pairs), which on a PW5
    -- kept LuaJIT compiling traces: none for a place the file already holds.
    flushes = {}
    Store.saveDeferred("active_cursor", 25); Store.saveDeferred("active_page", 4)
    Store.saveDeferred("active_cursor", 17); Store.saveDeferred("active_page", 7)
    Store.flushPending()
    eq(flushes[posPath()], nil, "the same place written again")
    -- A table equal to the one written (a new drill list each save) too.
    Store.saveDeferred("drill_path", { { kind = "series", label = "A" } })
    Store.flushPending()
    eq(flushes[posPath()], 1)
    Store.saveDeferred("drill_path", { { kind = "series", label = "A" } })
    Store.flushPending()
    eq(flushes[posPath()], 1, "an equal drill written again")
end)

t.test("a write that failed is tried again, not skipped as unchanged", function()
    -- LuaSettings:flush logs a failed write (a full disk) and returns as
    -- usual; recording it as written left the old place on disk for good.
    flushes = {}
    FLUSH_FAILS = true
    Store.saveDeferred("active_cursor", 33)
    Store.flushPending()
    eq(flushes[posPath()], 1)
    FLUSH_FAILS = false
    Store.flushPending()
    eq(flushes[posPath()], 2, "the failed write was taken as done")
    Store.flushPending()
    eq(flushes[posPath()], 2, "written again once it had worked")
end)

t.test("a change made in place to a saved table is still written", function()
    flushes = {}
    local drill = Store.read("drill_path")
    drill[1].label = "B"
    Store.flushPending()
    eq(flushes[posPath()], 1, "the change was lost")
end)

t.test("a save of the place (not deferred) writes only when it moved", function()
    flushes = {}
    Store.save("active_chip", Store.read("active_chip"))
    eq(flushes[posPath()], nil)
    Store.save("active_chip", "authors")
    eq(flushes[posPath()], 1)
    Store.delete("orn_resume")
    eq(flushes[posPath()], 2)
    eq(Store.read("orn_resume"), nil)
    Store.delete("orn_resume")
    eq(flushes[posPath()], 2, "deleting a key that is not there wrote")
    eq(flushes[MAIN], nil)
end)

t.test("a start menu open writes no settings file", function()
    -- Its crash marker was a settings key: two whole-file writes per open.
    local Breaker = dofile("lib/bookshelf_module_breaker.lua")
    local mark = os.tmpname(); os.remove(mark)
    flushes = {}
    for _i = 1, 3 do
        assert(not Breaker.openCrashed(Store, mark))
        Breaker.armOpen(Store, mark)
        Breaker.endOpen(Store, mark)
    end
    eq(next(flushes), nil, "a settings file was written on a start menu open")
end)

t.test("clearing a key does not bring back an older place from the main file", function()
    files[MAIN].drill_path = { { kind = "series", label = "old" } }
    Store.saveDeferred("drill_path", nil)
    eq(Store.read("drill_path"), nil, "the drill an earlier version saved came back")
    files[MAIN].active_page = 12
    Store.delete("active_page")
    eq(Store.read("active_page"), nil)
end)

t.test("the shelf's paging save uses it", function()
    local W = io.open("lib/bookshelf_widget.lua"):read("*a")
    local body = assert(W:match("\nfunction BookshelfWidget:_flushNavStateNow%(%)\n(.-)\nend\n"))
    assert(body:find("BookshelfSettings.flushPending()", 1, true), "the paging save rewrites the main file")
end)

t.done()
