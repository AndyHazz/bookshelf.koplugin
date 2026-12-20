-- lib/bookshelf_shelf_looks.lua
-- What Arrange sets book by book on a shelf: how a book stands (Face out,
-- Spine, Lay flat) and its Size. One row per book per shelf, in the facts
-- database (lib/bookshelf_book_facts_db, table shelf_looks).
--
-- WHY NOT THE SHELF RECORD. These were maps on the shelf (tab.spine_poses,
-- tab.spine_sizes), so they lived in the settings file, which is rewritten in
-- full on every save: each book arranged made every later save of anything
-- bigger, and each tap on Arrange's Size stepper rewrote the lot (a tenth of a
-- second on a Kindle). Maintainer: nothing that grows goes in the settings
-- file. Here a change is one row.
--
-- READ SHAPE. A shelf asks for its whole map as it is planned: read in one
-- statement the first time, then kept for the session; writes go to the
-- memo and the row together.
--
-- MOVED ONCE (migrate): the shelf maps, and a 6.7.0 "Choose for each book"
-- shelf's own sets (spine_face_out.spine / .flat), go into rows; the rows are
-- written before the shelf records are saved without them, so a run cut short
-- repeats harmlessly.
--
-- WITHOUT A DATABASE (SQLite missing or failing to open) it falls back to the
-- shelf record as before, so nothing set is lost at a restart.
--
-- A change bumps the settings' and shelves' generations, as the shelf save
-- it replaces did: the shelf's caches keyed on them rebuild.

local M = {}

M.POSES = { out = true, spine = true, flat = true }

local _shelves = {}     -- chip -> { poses = {key = pose}, sizes = {key = pct} }
local _migrated = false

local function Facts() return require("lib/bookshelf_book_facts_db") end
local function TabModel() return require("lib/bookshelf_tab_model") end

local function db()
    local ok, d = pcall(function() return Facts().open() end)
    return ok and d or nil
end

local function warn(what, err)
    pcall(function() require("logger").warn("[bookshelf] shelf looks:", what, tostring(err)) end)
end

local function bump()
    pcall(function() require("lib/bookshelf_settings_store").bump() end)
    pcall(function() local TM = TabModel(); TM._generation = (TM._generation or 0) + 1 end)
end

local function tabOf(chip)
    local ok, t = pcall(function() return TabModel().getById(chip) end)
    return ok and type(t) == "table" and t or nil
end

-- foldChosen(t, poses): a "Choose for each book" shelf's sets into poses (a
-- book already there keeps its own); the shelf becomes All books, which
-- looks the same. -> true when the record changed.
local function foldChosen(t, poses)
    local v = t.spine_face_out
    if type(v) ~= "table" or not v.chosen then return false end
    for _i, k in ipairs({ "spine", "flat" }) do
        for fp, on in pairs(type(v[k]) == "table" and v[k] or {}) do
            if on and poses[fp] == nil then poses[fp] = k end
        end
    end
    t.spine_face_out = "all"
    return true
end

-- migrate(): once a session, the shelf records' maps into rows.
function M.migrate()
    if _migrated then return end
    _migrated = true
    local d = db()
    if not d then return end
    local TM = TabModel()
    local ok_l, tabs = pcall(TM.load)
    if not ok_l or type(tabs) ~= "table" then return end
    local moves, touched = {}, false
    for _i, t in ipairs(tabs) do
        if type(t) == "table" and t.id ~= nil then
            local poses = {}
            for k, p in pairs(type(t.spine_poses) == "table" and t.spine_poses or {}) do
                if M.POSES[p] then poses[k] = p end
            end
            local folded = foldChosen(t, poses)
            local sizes = {}
            for k, v in pairs(type(t.spine_sizes) == "table" and t.spine_sizes or {}) do
                if tonumber(v) then sizes[k] = tonumber(v) end
            end
            if folded or t.spine_poses ~= nil or t.spine_sizes ~= nil then
                moves[#moves + 1] = { chip = tostring(t.id), poses = poses, sizes = sizes }
                t.spine_poses, t.spine_sizes = nil, nil
                touched = true
            end
        end
    end
    if not touched then return end
    local ok_w, err = pcall(function()
        d:exec("BEGIN;")
        for _i, m in ipairs(moves) do
            local keys = {}
            for k in pairs(m.poses) do keys[k] = true end
            for k in pairs(m.sizes) do keys[k] = true end
            for k in pairs(keys) do
                Facts().run(d, "INSERT OR IGNORE INTO shelf_looks (chip, key, pose, size) VALUES (?, ?, ?, ?)",
                    m.chip, tostring(k), m.poses[k], m.sizes[k])
            end
        end
        d:exec("COMMIT;")
    end)
    if not ok_w then
        pcall(function() d:exec("ROLLBACK;") end)
        warn("move", err)
        return
    end
    _shelves = {}
    pcall(TM.save, tabs)
end

-- load(chip) -> the shelf's memo entry.
local function load(chip)
    chip = tostring(chip)
    local e = _shelves[chip]
    if e then return e end
    M.migrate()
    e = { poses = {}, sizes = {} }
    local d = db()
    if d then
        local ok, err = pcall(function()
            local st = d:prepare("SELECT key, pose, size FROM shelf_looks WHERE chip = ?")
            st:reset():bind(chip)
            local row = st:step()
            while row do
                local k = tostring(row[1])
                if row[2] ~= nil and M.POSES[tostring(row[2])] then e.poses[k] = tostring(row[2]) end
                if tonumber(row[3]) then e.sizes[k] = tonumber(row[3]) end
                row = st:step()
            end
        end)
        if not ok then warn("read", err) end
    else
        -- No database: the shelf record, as before.
        local t = tabOf(chip)
        for k, p in pairs(t and type(t.spine_poses) == "table" and t.spine_poses or {}) do
            if M.POSES[p] then e.poses[k] = p end
        end
        for k, v in pairs(t and type(t.spine_sizes) == "table" and t.spine_sizes or {}) do
            if tonumber(v) then e.sizes[k] = tonumber(v) end
        end
    end
    _shelves[chip] = e
    return e
end

-- store(chip, key): the book's row as the memo has it (no row when it holds
-- nothing).
local function store(chip, key)
    chip = tostring(chip)
    local e = load(chip)
    local pose, size = e.poses[key], e.sizes[key]
    local d = db()
    if d then
        local ok, err = pcall(function()
            if pose == nil and size == nil then
                Facts().run(d, "DELETE FROM shelf_looks WHERE chip = ? AND key = ?", chip, key)
            else
                Facts().run(d, "INSERT OR REPLACE INTO shelf_looks (chip, key, pose, size) VALUES (?, ?, ?, ?)",
                    chip, key, pose, size)
            end
        end)
        if not ok then warn("write", err) end
    else
        local TM = TabModel()
        local ok, err = pcall(function()
            local tabs = TM.load()
            for _i, t in ipairs(tabs) do
                if tostring(t.id) == chip then
                    t.spine_poses = next(e.poses) and e.poses or nil
                    t.spine_sizes = next(e.sizes) and e.sizes or nil
                    TM.saveDeferred(tabs)
                    break
                end
            end
        end)
        if not ok then warn("write", err) end
    end
    bump()
end

local function copyOrNil(map)
    if not next(map) then return nil end
    local out = {}
    for k, v in pairs(map) do out[k] = v end
    return out
end

-- poses(chip) -> { [key] = "out" | "spine" | "flat" } or nil.
function M.poses(chip)
    if chip == nil then return nil end
    return copyOrNil(load(chip).poses)
end

-- sizes(chip) -> { [key] = pct } or nil.
function M.sizes(chip)
    if chip == nil then return nil end
    return copyOrNil(load(chip).sizes)
end

-- setPose(chip, key, pose | nil): nil puts the book back to the shelf's own.
function M.setPose(chip, key, pose)
    if chip == nil or key == nil then return end
    if pose ~= nil and not M.POSES[pose] then return end
    key = tostring(key)
    load(chip).poses[key] = pose
    store(chip, key)
end

-- setSize(chip, key, pct | nil): nil (or 100) is the book's usual size.
function M.setSize(chip, key, pct)
    if chip == nil or key == nil then return end
    pct = tonumber(pct)
    if pct == 100 then pct = nil end
    key = tostring(key)
    load(chip).sizes[key] = pct
    store(chip, key)
end

-- dropBook(chip, key): the book's look and Size both go (off the shelf).
function M.dropBook(chip, key)
    if chip == nil or key == nil then return end
    key = tostring(key)
    local e = load(chip)
    if e.poses[key] == nil and e.sizes[key] == nil then return end
    e.poses[key], e.sizes[key] = nil, nil
    store(chip, key)
end

-- clearPoses(chip): every book on the shelf stands as its Face out says.
-- Sizes stay.
function M.clearPoses(chip)
    if chip == nil then return end
    local e = load(chip)
    local keys = {}
    for k in pairs(e.poses) do keys[#keys + 1] = k end
    if #keys == 0 then return end
    -- One transaction: a row each in their own commit was 8x slower.
    local d = db()
    if d then pcall(function() d:exec("BEGIN;") end) end
    for _i, k in ipairs(keys) do
        e.poses[k] = nil
        store(chip, k)
    end
    if d then pcall(function() d:exec("COMMIT;") end) end
end

-- dropShelf(chip): the shelf is gone; its id may be given to a new one.
function M.dropShelf(chip)
    if chip == nil then return end
    chip = tostring(chip)
    _shelves[chip] = nil
    local d = db()
    if not d then return end
    local ok, err = pcall(function()
        Facts().run(d, "DELETE FROM shelf_looks WHERE chip = ?", chip)
    end)
    if not ok then warn("drop", err) end
end

-- Tests: forget the session's memo and the migration.
function M._reset()
    _shelves = {}
    _migrated = false
end

return M
