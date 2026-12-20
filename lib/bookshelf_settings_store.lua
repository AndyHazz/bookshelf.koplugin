-- bookshelf_settings_store.lua
--
-- All bookshelf preferences live in a dedicated settings file at
-- <datadir>/settings/bookshelf.lua (LuaSettings format) rather than mixed
-- into the global settings.reader.lua. This keeps the user's
-- settings.reader.lua tidy and means an eventual KOReader "delete plugin
-- settings on uninstall" feature has a clear target file to remove.
--
-- The first call to any Store method runs a one-shot migration that
-- copies legacy "bookshelf_<key>" entries from G_reader_settings into
-- this file (with the prefix stripped) and then deletes them from the
-- global store. The `migrated` flag in the new file prevents repeats.
--
-- Call sites use short keys -- the prefix is implicit. Examples:
--
--   Store.read("active_chip", "recent")
--   Store.save("chip_font_scale", 120)
--   Store.delete("dev_branch")
--   Store.isTrue("chip_flex_widths")
--   Store.nilOrTrue("show_close_msg")

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local logger      = require("logger")
local lfs         = require("libs/libkoreader-lfs")

-- settings/bookshelf/settings.lua (lib/bookshelf_paths). Until 5.3 it was
-- settings/bookshelf.lua; lib/bookshelf_storage_move brings it over, before
-- this module loads (main.lua runs the move first).
local Paths = require("lib/bookshelf_paths")
local SETTINGS_PATH = Paths.settingsFile("settings.lua")

local _file_present_at_load = lfs.attributes(SETTINGS_PATH, "mode") ~= nil

-- Explicit list of legacy keys to migrate. Editor / UI keys, tab schema,
-- progress indicators, advanced toggles, updater state. Enumerated rather
-- than glob-scanned because there's no public API for "list all keys in
-- G_reader_settings starting with X".
local LEGACY_KEYS = {
    -- Navigation state (chip / page / drill path)
    "active_chip", "active_page", "drill_path",
    -- Tab schema + legacy disabled-set
    "tabs", "chips_disabled",
    -- Font + chip-strip sizing
    "font_scale", "chip_font_scale", "chip_flex_widths",
    -- Library scan behaviour
    "calibre_metadata", "latest_walk_depth",
    -- UX toggles
    "show_close_msg", "show_series_num",
    -- Cover-progress indicator colors / toggles
    "progress_fill", "progress_track", "bookmark_color",
    "badge_fg", "badge_bg",
    "folder_overlay_bg", "folder_overlay_fg",
    "progress_badge_enabled", "progress_bar_enabled",
    "progress_bookmark_enabled", "progress_enabled",
    -- Legacy v1.1 single-key sort flags (kept for back-compat read path)
    "sort_all_mixed", "sort_all_reverse",
    -- Updater state
    "check_updates", "dev_branch", "last_install_source",
}

-- Legacy per-chip sort keys looked like "bookshelf_sort_<chip>" -- there's
-- no enumeration API so iterate the known built-in chip ids that any
-- v1.1 user might have customised. Newer (v1.2) tabs persist sort via
-- the tabs schema, not per-chip keys, so this list doesn't need to grow.
local LEGACY_SORT_CHIPS = {
    "all", "recent", "latest", "series", "authors",
    "genres", "tags", "favorites",
}

local Store = {}
local _settings = nil

-- Large values are routed to their OWN files (not bookshelf.lua), so saving an
-- ordinary preference doesn't rewrite them:
--   * "micromodule_*" keys      -> settings/bookshelf/micromodule_data.lua
--   * "hardcover_links" (cache) -> settings/bookshelf/hardcover_links.lua
--   * "opds_cache" (cache)      -> cache/bookshelf/opds.lua
--   * "ornament_decks"          -> settings/bookshelf/ornament_decks.lua (every
--     shelf's order of every piece: 208 KB of a 272 KB file on a PW5, so each
--     preference saved rewrote it, a third of a second a time). Only on its
--     way: lib/bookshelf_ornament_decks_db takes them into SQLite from here
-- subStoreFor(key) returns the destination store or nil (= the main file).
-- Sub-stores are lazy-required so they aren't pulled in until a routed key is
-- touched (and so the standalone test runner can stub them).
local _mm, _hc, _opds, _od
local function mm()
    _mm = _mm or require("lib/bookshelf_micromodule_store")
    return _mm
end
local function hc()
    _hc = _hc or require("lib/bookshelf_file_store").new(Paths.settingsFile("hardcover_links.lua"))
    return _hc
end
local function opds()
    _opds = _opds or require("lib/bookshelf_file_store").new(Paths.cacheFile("opds.lua"))
    return _opds
end
local function od()
    _od = _od or require("lib/bookshelf_file_store").new(Paths.settingsFile("ornament_decks.lua"))
    return _od
end
-- The shelf's place: which shelf, which page, the drill and the ornament
-- deal of that page (orn_resume), and whether it is full screen
-- (home_expanded, a swipe up or down). Saved after every bout of paging, and
-- in the main file each save rewrote all of it (48 KB on a PW5, twice with its
-- backup) for a few numbers. Its own small file; read from the main file
-- until first saved there (an upgrade keeps its place).
local POSITION_KEYS = {
    active_chip = true, active_cursor = true, active_page = true,
    drill_path = true, orn_resume = true, home_expanded = true,
}
local _pos
-- What position.lua holds on disk: its keys as last read or written. A flush
-- with nothing different from it is skipped: paging there and back between
-- two saves, or a full flush after no paging, rewrote the file unchanged.
local _pos_written
local function _copy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = _copy(x) end
    return t
end
local function _same(a, b)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for k, x in pairs(a) do if not _same(x, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end
local function _posNow()
    local t = {}
    for k in pairs(POSITION_KEYS) do t[k] = _copy(_pos.read(k)) end
    return t
end
local function pos()
    if not _pos then
        _pos = require("lib/bookshelf_file_store").new(Paths.settingsFile("position.lua"))
        _pos_written = _posNow()
    end
    return _pos
end
-- _written(path) -> true when the file at path is a whole settings file.
-- LuaSettings:flush reports nothing (a full disk is logged, not raised), and
-- the file it writes always ends in the table's closing "}\n", which no
-- nested table is followed by: its last two bytes say the write finished.
local function _written(path)
    local f = path and io.open(path, "rb")
    if not f then return false end
    local ok = f:seek("end", -2) and f:read(2) == "}\n"
    f:close()
    return ok and true or false
end
-- _flushPos(): the place's file, written only when it holds something new.
-- Recorded as written only when the write finished, so a failed one is
-- tried again at the next flush rather than skipped as unchanged.
local function _flushPos()
    if not _pos then return end
    local now = _posNow()
    if _same(now, _pos_written) then return end
    _pos.flush()
    if _written(_pos.path()) then _pos_written = now end
end
-- A deferred write to the main file waiting for a flush (flushPending).
local _main_pending = false
-- The first write of a place key to its own file takes the main file's copy
-- out (in memory; it goes with the next main write), or clearing the key
-- would read the old place back from there.
local function _dropOldPlace(s, key)
    if POSITION_KEYS[key] and s:readSetting(key) ~= nil then
        s:delSetting(key)
        _main_pending = true
    end
end

-- Where each key lives depends on its name alone, so it is worked out once
-- per key: every read asks (some 1,200-1,500 a page turn on the rig with a
-- PW5's settings), and the name test made a new string each time.
-- The keys holding one value per book: rows in the facts database
-- (lib/bookshelf_book_kv), when it opens; else this file, as before.
local function kv() return require("lib/bookshelf_book_kv") end
local SUB_STORES = { pos = pos, od = od, mm = mm, hc = hc, opds = opds, kv = kv }
local _route = {}       -- key -> a SUB_STORES name, or false (the main file)
local function subStoreFor(key)
    if type(key) ~= "string" then return nil end
    local r = _route[key]
    if r == nil then
        if POSITION_KEYS[key] then r = "pos"
        elseif key == "ornament_decks" then r = "od"
        elseif key:sub(1, 12) == "micromodule_" then r = "mm"
        elseif key == "hardcover_links" then r = "hc"
        elseif key == "opds_cache" then r = "opds"
        elseif kv().KEYS[key] and kv().available() then r = "kv"
        else r = false end
        _route[key] = r
    end
    if not r then return nil end
    return SUB_STORES[r]()
end

function Store.wasPresent() return _file_present_at_load end

-- view() -> a readSetting-shaped view of this store, for code written against
-- a LuaSettings object: lib/status_line, which is shared word for word with
-- Bookends and still names the three status-line keys by their old
-- settings.reader.lua names, read here under their new ones.
local VIEW_NAMES = {
    bookshelf_hero_regions     = "hero_regions",
    bookshelf_status_in_reader = "status_in_reader",
    bookshelf_reader_status_h  = "reader_status_h",
}
local _view
function Store.view()
    _view = _view or { readSetting = function(_self, k) return Store.read(VIEW_NAMES[k] or k) end }
    return _view
end

local function _migrate(s)
    if s:readSetting("migrated") then return end
    local prefix = "bookshelf_"
    local count = 0
    for _i, k in ipairs(LEGACY_KEYS) do
        local glob_key = prefix .. k
        local val = G_reader_settings:readSetting(glob_key)
        if val ~= nil then
            s:saveSetting(k, val)
            G_reader_settings:delSetting(glob_key)
            count = count + 1
        end
    end
    for _i, chip in ipairs(LEGACY_SORT_CHIPS) do
        local glob_key = prefix .. "sort_" .. chip
        local val = G_reader_settings:readSetting(glob_key)
        if val ~= nil then
            s:saveSetting("sort_" .. chip, val)
            G_reader_settings:delSetting(glob_key)
            count = count + 1
        end
    end
    s:saveSetting("migrated", true)
    s:flush()
    logger.dbg(string.format(
        "[bookshelf] settings migrated to %s (%d keys)",
        SETTINGS_PATH, count))
end

-- One-shot: move any key that now belongs in a sub-store (micromodule_* data,
-- the hardcover_links cache) out of bookshelf.lua and into its own file. Guarded
-- by a flag so it runs once; the flag is versioned so adding a new routed key
-- (hardcover_links, after micromodules shipped) re-runs the pass on existing
-- installs. Enumerates via LuaSettings' in-memory .data (no public key-list
-- API); a stub without .data simply finds nothing and sets the flag.
--
-- Crash-safe for precious data (the link cache): each value is written to its
-- sub-store and the sub-store is FLUSHED before the main file is flushed with
-- the keys removed. A crash in between leaves the value in BOTH files (the main
-- deletes are in-memory until its flush), so the next run simply re-migrates --
-- never a loss.
local RELOCATED_FLAG = "aux_data_relocated_v4"
-- Keys lib/bookshelf_module_cache took over (disposable: a refit, a recount),
-- left behind in this file by the versions before it. Dropped by the pass.
local LEFT_BEHIND = { "module_fit_memo", "shelf_size_tally", "reading_goal_last" }
local function _relocateAux(s)
    -- After the pass, only the per-book keys are looked for: written here
    -- in a session whose database would not open, they are taken over (into
    -- what the database holds, this file's entries winning) once it does.
    local done = s:readSetting(RELOCATED_FLAG)
    local data = s.data or {}
    local moved = {}  -- sub-store -> count, for logging
    local keys = {}
    for k in pairs(data) do
        if (not done or kv().KEYS[k]) and subStoreFor(k) then keys[#keys + 1] = k end
    end
    if done and #keys == 0 then return end
    local kept = {}  -- keys whose new home refused them: left here
    for _i, k in ipairs(keys) do
        local sub = subStoreFor(k)
        local v = data[k]
        if sub == kv() and type(v) == "table" then
            local into = sub.read(k) or {}
            for fp, x in pairs(v) do into[fp] = x end
            v = into
        end
        if sub.saveDeferred(k, v) == false then kept[k] = true
        else moved[sub] = (moved[sub] or 0) + 1 end
    end
    -- Flush every touched sub-store FIRST (durable), then drop the keys from the
    -- main file and flush it.
    for sub, n in pairs(moved) do
        sub.flush()
        logger.dbg(string.format("[bookshelf] relocated %d key(s) to %s", n, sub.path()))
    end
    for _i, k in ipairs(keys) do
        if not kept[k] then s:delSetting(k) end
    end
    for _i, k in ipairs(LEFT_BEHIND) do s:delSetting(k) end
    s:delSetting("aux_data_relocated_v2")
    s:delSetting("aux_data_relocated_v3")
    s:saveSetting(RELOCATED_FLAG, true)
    s:flush()
end

-- One-shot (5.3): the three status-line settings lived in KOReader's
-- settings.reader.lua, so a backup of settings/bookshelf/ missed them. Moved
-- into this file; a value already here wins. Bookends reads them too, and
-- follows them here in its own update.
local READER_KEYS = {
    bookshelf_hero_regions     = "hero_regions",
    bookshelf_status_in_reader = "status_in_reader",
    bookshelf_reader_status_h  = "reader_status_h",
}
local function _moveReaderKeys(s)
    if type(G_reader_settings) ~= "table" then return end
    local moved = s:readSetting("reader_keys_moved")
    local cleared = false
    for old, new in pairs(READER_KEYS) do
        local v = G_reader_settings:readSetting(old)
        if v ~= nil then
            -- Copied once. Cleared whenever still there: a KOReader killed
            -- before it saved its file brings the old entries back from disk.
            if not moved and s:readSetting(new) == nil then s:saveSetting(new, v) end
            G_reader_settings:delSetting(old)
            cleared = true
        end
    end
    if cleared and G_reader_settings.flush then pcall(function() G_reader_settings:flush() end) end
    if not moved then
        s:saveSetting("reader_keys_moved", true)
        s:flush()
    end
end

local function _open()
    if _settings then return _settings end
    _settings = LuaSettings:open(SETTINGS_PATH)
    _migrate(_settings)
    _relocateAux(_settings)
    _moveReaderKeys(_settings)
    return _settings
end

-- Monotonic counter bumped on every save / delete. Lets downstream
-- modules memoise expensive derived state (e.g. CoverProgress color
-- resolution) and invalidate cheaply by comparing the cached counter
-- against the current one. Cheap to read (single field access) and
-- cheap to bump (one add per user-action settings write — same cadence
-- as the existing flush()).
local _generation = 0

function Store.generation() return _generation end

-- bump(): a new generation with nothing written. For a change that lives in
-- memory only (the shelf on screen wears another theme), so every cache keyed
-- on the generation is rebuilt without a settings write.
function Store.bump() _generation = _generation + 1 end

function Store.read(key, default)
    local sub = subStoreFor(key)
    if sub then
        local s = _open()
        local v = sub.read(key)
        -- The place as an earlier version kept it, until first saved here.
        if v == nil and POSITION_KEYS[key] then v = s:readSetting(key) end
        if v == nil then return default end
        return v
    end
    local v = _open():readSetting(key)
    if v == nil then return default end
    return v
end

function Store.save(key, value)
    local s = _open()
    local sub = subStoreFor(key)
    if sub then _dropOldPlace(s, key) end
    if sub ~= nil and sub == _pos then
        sub.saveDeferred(key, value); _flushPos(); _generation = _generation + 1; return
    end
    if sub then sub.save(key, value); _generation = _generation + 1; return end
    s:saveSetting(key, value)
    _main_pending = false   -- flushed just below, with anything deferred
    -- LuaSettings:saveSetting only updates the in-memory table; the
    -- file isn't touched until flush() runs. Relying on KOReader's
    -- shutdown hook is fragile: KOReader can be SIGTERM-killed
    -- (Kindle frame switching), OOM'd, or simply closed via a path
    -- that doesn't broadcast onFlushSettings. Every user-action
    -- save call sits at a boundary where durability matters more
    -- than the cost of one file write, so flush here.
    s:flush()
    _generation = _generation + 1
end

-- Per-surface micro-module placement. Three INDEPENDENT surfaces -- the start
-- menu, the hero area, and the full-screen footer button -- each on/off, so a
-- user can run modules in any combination (e.g. a clock in the hero AND a
-- different set behind the full-screen button). Toggling all three off makes
-- microAnyEnabled() false, the kill switch that lets the loader skip all
-- micro-module code (handy for ruling out performance issues).
--
-- Supersedes the old 3-way micro_modules_placement ("hero"/"fullscreen"/"off").
-- Unset per-surface keys fall back to that legacy value so existing installs
-- migrate transparently: "hero" -> hero on, "fullscreen" -> full-screen on,
-- "off" -> hero+full-screen off. The start-menu surface defaults ON regardless
-- (start menus have always shown module cards, independent of the old
-- placement, so upgraders don't lose them).
local function legacyPlacement()
    local p = Store.read("micro_modules_placement")
    if p == "hero" or p == "fullscreen" or p == "off" then return p end
    if Store.read("micro_modules_disabled") == true then return "off" end
    return "hero"
end

function Store.microInStartMenu()
    local v = Store.read("micro_in_start_menu")
    if v ~= nil then return v == true end
    return true  -- start-menu module cards predate (and never keyed off) placement
end

function Store.microInHero()
    local v = Store.read("micro_in_hero")
    if v ~= nil then return v == true end
    return legacyPlacement() == "hero"
end

function Store.microFullscreenButton()
    local v = Store.read("micro_fullscreen_button")
    if v ~= nil then return v == true end
    return legacyPlacement() == "fullscreen"
end

-- What a tap on a book in the EXPANDED shelf does:
--   "show_detail"  -- restore the hero showing that book
--   "open"         -- open the book on a single tap (default)
--   "open_double"  -- first tap selects, second tap opens
-- Backward compatible: when unset, honour the legacy tap_to_open_double toggle
-- so existing double-tap users keep that behaviour in the expanded shelf.
function Store.expandedTapAction()
    local v = Store.read("expanded_tap_action")
    if v == "show_detail" or v == "open" or v == "open_double" then return v end
    return Store.isTrue("tap_to_open_double") and "open_double" or "open"
end

-- Modules among a shelf's books (Shelf editor > Add a module to this shelf,
-- an ornament's Pin here). On by default; off, a shelf shows only its books
-- and the ornaments it deals, and its modules are kept for when it is on.
function Store.microOnShelf()
    return Store.read("micro_on_shelf") ~= false
end

-- Kill switch: true while ANY surface is on. When false the micro-module
-- registry scan / loader is skipped entirely (no rendering, no async fetches).
function Store.microAnyEnabled()
    return Store.microInStartMenu() or Store.microInHero() or Store.microFullscreenButton()
        or Store.microOnShelf()
end

-- saveDeferred(key, value): in-memory write only -- no flush. For hot-path
-- state that's written very frequently (nav cursor / page / chip / drill on
-- every rebuild and every pagination) where a per-call file write is the
-- dominant cost and durability can wait for a debounced / lifecycle flush.
-- The caller OWNS flushing: schedule a coalesced Store.flush() and/or flush
-- at a close / suspend / onFlushSettings boundary, since bookshelf.lua is a
-- standalone LuaSettings file NOT covered by G_reader_settings autosave.
-- Bumps the generation counter like save() so change-detection consumers
-- still observe the write immediately.
function Store.saveDeferred(key, value)
    local s = _open()
    local sub = subStoreFor(key)
    if sub then _dropOldPlace(s, key) end
    if sub then sub.saveDeferred(key, value); _generation = _generation + 1; return end
    s:saveSetting(key, value)
    _main_pending = true
    _generation = _generation + 1
end

function Store.delete(key)
    local s = _open()
    local sub = subStoreFor(key)
    if sub then _dropOldPlace(s, key) end
    if sub ~= nil and sub == _pos then
        sub.saveDeferred(key, nil); _flushPos(); _generation = _generation + 1; return
    end
    if sub then sub.delete(key); _generation = _generation + 1; return end
    s:delSetting(key)
    s:flush()
    _generation = _generation + 1
end

function Store.flush()
    if _settings then _settings:flush() end
    _main_pending = false
    _flushPos()
end

-- flushPending(): what saveDeferred left in memory: the place's own file,
-- and the main file only when a deferred main key is waiting. The shelf's
-- paging save (a pinch's columns ride it too).
function Store.flushPending()
    _flushPos()
    if _main_pending and _settings then
        _settings:flush()
        _main_pending = false
    end
end

-- Through read() for a routed key: it falls back to the place an earlier
-- version kept it in (POSITION_KEYS), as read() does.
function Store.isTrue(key)
    if subStoreFor(key) then return Store.read(key) == true end
    return _open():isTrue(key)
end

function Store.nilOrTrue(key)
    if subStoreFor(key) then local v = Store.read(key); return v == nil or v == true end
    return _open():nilOrTrue(key)
end

-- Per-book preferred genre source ("calibre" | "embedded" | "hardcover").
-- Stored as one filepath-keyed map; nil clears the override (back to auto).
-- Read by the repository's genre resolution and by the Hardcover enrichment
-- (so an explicit non-Hardcover choice suppresses its genre override).
function Store.genreSource(filepath)
    if not filepath then return nil end
    local map = Store.read("genre_source")
    return (type(map) == "table") and map[filepath] or nil
end

function Store.setGenreSource(filepath, source)
    if not filepath then return end
    local map = Store.read("genre_source")
    if type(map) ~= "table" then map = {} end
    map[filepath] = source  -- source string, or nil to clear
    Store.save("genre_source", map)
end

-- Path the settings live at. Exposed so a future "uninstall plugin"
-- feature can find and remove it without re-deriving the convention.
function Store.path() return SETTINGS_PATH end

return Store
