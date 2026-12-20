-- lib/bookshelf_book_kv.lua
-- The settings keys that hold one value per book, kept as rows in the facts
-- database (lib/bookshelf_book_facts_db, table book_kv) instead of in the
-- settings file:
--
--   opds_downloads      catalog entry -> the file its download made
--   opds_descriptions   downloaded file -> the catalog's description
--   cover_choices       book -> { label } of the cover picked for it
--   genre_source        book -> which source its genres come from
--   page_count_skip_v2  book -> its size when the page count scan gave up
--
-- WHY. The settings file is rewritten whole on every save, and KOReader's
-- writer orders each table's keys by scanning the whole key list once per key
-- (ffi/util orderedNext): a map of n books costs about n^2. Measured in
-- KOReader on a Kobo Libra Colour, a 2,000-book map made every save of
-- anything take about 790 ms. Maintainer: nothing that grows goes in the
-- settings file.
--
-- SHAPE. A sub-store of lib/bookshelf_settings_store (read / save by key), so
-- the code that reads and writes these maps did not change. read() hands out
-- the live table, as LuaSettings does (cover_choices is asked once per book
-- per draw: no copy); save() compares it with what the database holds and
-- writes only the rows that changed, in one transaction.
--
-- MOVED by the settings store's relocation pass (rows written, then the keys
-- dropped from the settings file). Used only when the database opens: the
-- settings store asks available() before routing a key here.

local M = {}

M.KEYS = {
    opds_downloads = true, opds_descriptions = true, cover_choices = true,
    genre_source = true, page_count_skip_v2 = true,
}

local _live = {}    -- key -> the table read() handed out (what callers see)
local _disk = {}    -- key -> { [fp] = encoded } as the database holds it
local _avail        -- nil: not asked yet

local function Facts() return require("lib/bookshelf_book_facts_db") end
local function db()
    local ok, d = pcall(function() return Facts().open() end)
    return ok and d or nil
end
local function warn(what, err)
    pcall(function() require("logger").warn("[bookshelf] book kv:", what, tostring(err)) end)
end

-- available() -> can the rows be read and written (asked once a session).
function M.available()
    if _avail == nil then
        local d = db()
        -- one(): the row read and let go (a statement left on a row holds
        -- the log open; lib/bookshelf_book_facts_db).
        _avail = d ~= nil and pcall(function() Facts().one(d, "SELECT COUNT(*) FROM book_kv") end)
    end
    return _avail
end

-- A value as a row: its type and its text. Tables (cover_choices' { label })
-- as JSON; anything else that can't be stored is left out.
local function encode(v)
    local t = type(v)
    if t == "string" then return "s" .. v end
    if t == "number" then return "n" .. tostring(v) end
    if t == "boolean" then return v and "b1" or "b0" end
    if t == "table" then
        local ok, s = pcall(function() return require("json").encode(v) end)
        if ok and type(s) == "string" then return "j" .. s end
    end
    return nil
end
local function decode(e)
    local t, s = e:sub(1, 1), e:sub(2)
    if t == "s" then return s end
    if t == "n" then return tonumber(s) end
    if t == "b" then return s == "1" end
    if t == "j" then
        local ok, v = pcall(function() return require("json").decode(s) end)
        if ok and type(v) == "table" then
            -- KOReader's json decodes null as a function: drop those.
            for k, x in pairs(v) do if type(x) == "function" then v[k] = nil end end
            return v
        end
    end
    return nil
end

local function load(key)
    if _live[key] ~= nil then return end
    local live, disk = {}, {}
    local d = db()
    if d then
        local ok, err = pcall(function()
            local st = d:prepare("SELECT fp, v FROM book_kv WHERE kind = ?")
            st:reset():bind(key)
            local row = st:step()
            while row do
                local fp, e = tostring(row[1]), tostring(row[2])
                local v = decode(e)
                if v ~= nil then live[fp] = v; disk[fp] = e end
                row = st:step()
            end
        end)
        if not ok then warn("read " .. key, err) end
    end
    _live[key], _disk[key] = live, disk
end

-- read(key) -> the map (nil when empty, as an unset settings key reads).
function M.read(key)
    load(key)
    return next(_live[key]) ~= nil and _live[key] or nil
end

-- save(key, map | nil) -> true once the rows match map (false: the write
-- failed, and the settings store's move leaves the key where it was).
function M.save(key, map)
    load(key)
    if type(map) ~= "table" then map = {} end
    local disk = _disk[key]
    local puts, dels = {}, {}
    local want = {}
    for fp, v in pairs(map) do
        local e = encode(v)
        if e then
            want[tostring(fp)] = e
            if disk[tostring(fp)] ~= e then puts[#puts + 1] = tostring(fp) end
        end
    end
    for fp in pairs(disk) do
        if want[fp] == nil then dels[#dels + 1] = fp end
    end
    _live[key] = map
    if #puts == 0 and #dels == 0 then return true end
    local d = db()
    if not d then return false end
    local ok, err = pcall(function()
        d:exec("BEGIN;")
        if #puts > 0 then
            for _i, fp in ipairs(puts) do
                Facts().run(d, "INSERT OR REPLACE INTO book_kv (kind, fp, v) VALUES (?, ?, ?)", key, fp, want[fp])
            end
        end
        if #dels > 0 then
            for _i, fp in ipairs(dels) do
                Facts().run(d, "DELETE FROM book_kv WHERE kind = ? AND fp = ?", key, fp)
            end
        end
        d:exec("COMMIT;")
    end)
    if ok then
        _disk[key] = want
        return true
    end
    pcall(function() d:exec("ROLLBACK;") end)
    warn("write " .. key, err)
    return false
end

-- The rest of the sub-store shape: rows are written as they are saved.
M.saveDeferred = M.save
function M.delete(key) M.save(key, nil) end
function M.flush() end
function M.path() return "book_facts.sqlite3 (book_kv)" end

-- Tests: forget the session.
function M._reset() _live, _disk, _avail = {}, {}, nil end

return M
