-- tests/_test_settings_store.lua
-- Pure-Lua tests for bookshelf_settings_store: read/save/delete, the nilOrTrue
-- / isTrue back-compat predicates, the generation counter, the one-shot
-- migration of legacy bookshelf_* keys out of G_reader_settings, and the
-- opds_cache sub-store route.

package.path = "./?.lua;./?/init.lua;" .. package.path

-- In-memory backing for the plugin's LuaSettings file. Reassigned between
-- tests; the module's cached settings object captures `lua_store` as an
-- upvalue, so reassigning the slot repoints it.
local lua_store = {}
local flush_count = 0
local MAIN_PATH = "/tmp/bookshelf-settings-test/bookshelf/settings.lua"
-- Routed keys (opds_cache, hardcover_links, micromodule_*) land in their own
-- files, keyed here by path -- separate tables from lua_store so a test can
-- assert a routed key is absent from the main file and present in its own.
local sub_files = {}

package.loaded["datastorage"] = { getDataDir = function() return "/tmp/bookshelf-settings-test-data" end, 
    getSettingsDir = function() return "/tmp/bookshelf-settings-test" end,
}
package.loaded["logger"] = {
    dbg = function() end, info = function() end,
    warn = function() end, err = function() end,
}
-- File "present at load" is read once per module load via lfs.attributes.
local file_present = false
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(_path, attr)
        if attr == "mode" then return file_present and "file" or nil end
        return nil
    end,
}
package.loaded["luasettings"] = {
    open = function(_self, path)
        local data
        if path == MAIN_PATH then
            data = nil -- resolved live via the lua_store upvalue below
        else
            sub_files[path] = sub_files[path] or {}
            data = sub_files[path]
        end
        return {
            readSetting = function(_, k) return (data or lua_store)[k] end,
            saveSetting = function(_, k, v) (data or lua_store)[k] = v end,
            delSetting  = function(_, k) (data or lua_store)[k] = nil end,
            flush       = function() flush_count = flush_count + 1 end,
            isTrue      = function(_, k) return (data or lua_store)[k] == true end,
            nilOrTrue   = function(_, k)
                local v = (data or lua_store)[k]; return v == nil or v == true
            end,
        }
    end,
}

-- Global KOReader settings (migration source).
local greader = {}
local greader_flushes = 0
_G.G_reader_settings = {
    readSetting = function(_, k) return greader[k] end,
    delSetting  = function(_, k) greader[k] = nil end,
    flush       = function() greader_flushes = greader_flushes + 1 end,
}

local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

local function loadStore()
    package.loaded["lib/bookshelf_settings_store"] = nil
    return dofile("lib/bookshelf_settings_store.lua")
end

-- Most tests share one Store; migration tests reload it with fresh state.
lua_store = { migrated = true }   -- skip migration for the basic tests
local Store = loadStore()

t.test("read returns the default when a key is absent", function()
    eq(Store.read("nope", "fallback"), "fallback")
    eq(Store.read("nope"), nil)
end)

t.test("read returns the stored value when present", function()
    lua_store.active_chip = "series"
    eq(Store.read("active_chip", "recent"), "series")
end)

t.test("save persists the value and bumps the generation", function()
    local g0 = Store.generation()
    Store.save("chip_font_scale", 120)
    eq(lua_store.chip_font_scale, 120)
    eq(Store.read("chip_font_scale"), 120)
    assert(Store.generation() == g0 + 1, "generation did not advance on save")
end)

t.test("delete removes the value and bumps the generation", function()
    lua_store.dev_branch = "x"
    local g0 = Store.generation()
    Store.delete("dev_branch")
    eq(lua_store.dev_branch, nil)
    assert(Store.generation() == g0 + 1, "generation did not advance on delete")
end)

t.test("saveDeferred writes in memory and bumps generation without flushing", function()
    local g0 = Store.generation()
    local f0 = flush_count
    Store.saveDeferred("bookshelf_rows", 9)
    eq(lua_store.bookshelf_rows, 9)
    assert(Store.generation() == g0 + 1, "generation did not advance on saveDeferred")
    assert(flush_count == f0, "saveDeferred should not flush")
end)

t.test("nilOrTrue: nil and true are true; false and other values are false", function()
    lua_store.t_nil = nil
    lua_store.t_true = true
    lua_store.t_false = false
    lua_store.t_num = 1
    assert(Store.nilOrTrue("t_nil") == true,  "nil should be true")
    assert(Store.nilOrTrue("t_true") == true, "true should be true")
    assert(Store.nilOrTrue("t_false") == false, "false should be false")
    assert(Store.nilOrTrue("t_num") == false, "non-true value should be false")
end)

t.test("isTrue: only an exact true is true", function()
    lua_store.i_true = true
    lua_store.i_false = false
    lua_store.i_num = 1
    assert(Store.isTrue("i_true") == true, "true should be true")
    assert(Store.isTrue("i_false") == false, "false should be false")
    assert(Store.isTrue("i_missing") == false, "missing should be false")
    assert(Store.isTrue("i_num") == false, "non-true value should be false")
end)

t.test("opds_cache routes to its own file, not the main file", function()
    Store.save("opds_cache", { ["srv|feed"] = { entries = {} } })
    assert(lua_store.opds_cache == nil,
        "opds_cache write must NOT touch the main file")
    local sub = sub_files["/tmp/bookshelf-settings-test-data/cache/bookshelf/opds.lua"]
    assert(sub ~= nil and sub.opds_cache["srv|feed"] ~= nil,
        "opds_cache write must land in the bookshelf_opds.lua file")
    eq(Store.read("opds_cache")["srv|feed"].entries ~= nil, true)
end)

t.test("path() returns the dedicated bookshelf settings file", function()
    eq(Store.path(), "/tmp/bookshelf-settings-test/bookshelf/settings.lua")
end)

t.test("wasPresent reflects whether the file existed at load", function()
    file_present = false
    local s1 = loadStore()
    assert(s1.wasPresent() == false, "expected not-present")
    file_present = true
    local s2 = loadStore()
    assert(s2.wasPresent() == true, "expected present")
end)

t.test("migration copies legacy bookshelf_* keys out of G_reader_settings", function()
    -- Fresh state: legacy values in the global store, empty plugin file.
    greader = {
        bookshelf_active_chip   = "genres",
        bookshelf_check_updates = true,
        bookshelf_sort_series   = "name",   -- legacy per-chip sort key
        unrelated_key           = "keep",   -- non-bookshelf: must be left alone
    }
    lua_store = {}   -- no "migrated" flag -> migration runs
    local S = loadStore()
    -- Trigger the lazy open/migrate.
    eq(S.read("active_chip"), "genres")
    eq(S.read("check_updates"), true)
    eq(S.read("sort_series"), "name")
    -- Source keys removed from the global store; unrelated key untouched.
    eq(greader.bookshelf_active_chip, nil)
    eq(greader.bookshelf_check_updates, nil)
    eq(greader.bookshelf_sort_series, nil)
    eq(greader.unrelated_key, "keep")
    -- Migration flag set so it never repeats.
    eq(lua_store.migrated, true)
end)

t.test("migration is a no-op when the flag is already set", function()
    greader = { bookshelf_active_chip = "should_not_migrate" }
    lua_store = { migrated = true }
    local S = loadStore()
    S.read("anything")
    -- Already migrated: the legacy key is left in place, not consumed.
    eq(greader.bookshelf_active_chip, "should_not_migrate")
    eq(lua_store.active_chip, nil)
end)

t.test("expandedTapAction: resolves explicit values + legacy fallback", function()
    -- Unset + legacy double-tap off -> single-tap open.
    lua_store.expanded_tap_action = nil
    lua_store.tap_to_open_double  = nil
    eq(Store.expandedTapAction(), "open")
    -- Unset + legacy double-tap ON -> honour it (existing users keep behaviour).
    lua_store.tap_to_open_double = true
    eq(Store.expandedTapAction(), "open_double")
    -- An explicit value overrides the legacy toggle.
    lua_store.expanded_tap_action = "show_detail"
    eq(Store.expandedTapAction(), "show_detail")
    lua_store.expanded_tap_action = "open"
    eq(Store.expandedTapAction(), "open")
    lua_store.expanded_tap_action = "open_double"
    eq(Store.expandedTapAction(), "open_double")
    -- A bogus stored value is ignored, falling back to the legacy resolution.
    lua_store.tap_to_open_double  = nil
    lua_store.expanded_tap_action = "nonsense"
    eq(Store.expandedTapAction(), "open")
    lua_store.expanded_tap_action = nil
end)

-- The three status-line settings (5.3): out of KOReader's settings.reader.lua,
-- into bookshelf's own file, so backing up settings/bookshelf/ keeps them.
t.test("the status-line settings move out of KOReader's settings file, once", function()
    greader = { bookshelf_hero_regions = { status = { template = "x" } },
                bookshelf_status_in_reader = true, bookshelf_reader_status_h = 42 }
    lua_store = { migrated = true, hero_regions = { title = { bold = true } } }
    local S = loadStore()
    eq(S.read("status_in_reader"), true)
    eq(S.read("reader_status_h"), 42)
    eq(S.read("hero_regions").title.bold, true, "a value already in bookshelf's file wins")
    eq(greader.bookshelf_hero_regions, nil); eq(greader.bookshelf_status_in_reader, nil)
    eq(greader.bookshelf_reader_status_h, nil, "nothing is left in KOReader's file")
    eq(S.view():readSetting("status_in_reader"), true, "a readSetting view for lib/status_line")
end)

t.test("old status-line keys left behind by an unsaved exit are cleared on a later start", function()
    -- The move ran and was flagged, but KOReader was killed before it saved
    -- its own file, so the old entries came back from disk.
    greader = { bookshelf_status_in_reader = true }
    lua_store = { migrated = true, reader_keys_moved = true, status_in_reader = false }
    greader_flushes = 0
    local S = loadStore()
    eq(S.read("status_in_reader"), false, "the moved value is not overwritten by the stale one")
    eq(greader.bookshelf_status_in_reader, nil, "the stale entry is cleared")
    eq(greader_flushes > 0, true, "and KOReader's file saved, so it stays cleared")
end)

t.test("bookshelf's status-line code reads bookshelf's own settings", function()
    -- lib/status_line (identical to Bookends') keeps the old names; the view
    -- reads them under the new ones.
    local SL = dofile("lib/status_line.lua")
    lua_store = { migrated = true, reader_keys_moved = true, status_in_reader = true, reader_status_h = 30 }
    local S = loadStore()
    eq(SL.showInReader(S.view()), true)
    eq(SL.reservedHeight(S.view()), 30)
    for _i, f in ipairs({ "lib/bookshelf_hero_regions.lua", "lib/bookshelf_reader_status.lua", "lib/bookshelf_settings.lua" }) do
        local src = io.open(f):read("*a")
        assert(not src:find("G_reader_settings:saveSetting(Regions.SETTINGS_KEY", 1, true)
            and not src:find("G_reader_settings:saveSetting(StatusLine.", 1, true)
            and not src:find("showInReader(G_reader_settings)", 1, true)
            and not src:find("G_reader_settings:readSetting(Regions.SETTINGS_KEY)", 1, true), f .. " still uses KOReader's settings file")
    end
end)

t.test("a key's store is worked out once, not on every read", function()
    -- Every read asked which file the key lives in (some 1,200-1,500 reads a
    -- page turn on the rig with a PW5's settings), and the micromodule_ test
    -- cut a new string from the key each time.
    lua_store = { migrated = true, reader_keys_moved = true, chip_font_scale = 120 }
    local S = loadStore()
    eq(S.read("chip_font_scale"), 120)
    local real_sub, cuts = string.sub, 0
    string.sub = function(...) cuts = cuts + 1; return real_sub(...) end
    local ok, err = pcall(function()
        for _i = 1, 500 do
            S.read("chip_font_scale")
            S.isTrue("chip_flex_widths")
            S.nilOrTrue("manga_detect")
        end
    end)
    string.sub = real_sub
    assert(ok, err)
    assert(cuts <= 3, "the key's name was tested again on reads: " .. cuts)
    -- and still routed where it was
    S.save("micromodule_quote_x", 1)
    eq(S.read("micromodule_quote_x"), 1)
    eq(lua_store.micromodule_quote_x, nil, "a micromodule_ key went to the main file")
    eq(S.read("chip_font_scale"), 120)
end)

t.done()
