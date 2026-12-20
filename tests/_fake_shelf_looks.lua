-- tests/_fake_shelf_looks.lua
-- A stand-in for lib/bookshelf_shelf_looks in tests that run without SQLite:
-- each shelf's looks and Sizes sit on the test's own shelf record
-- (spine_poses / spine_sizes), read and written in place with no settings
-- save, so a test can set and check them there. The real store is driven
-- against real SQLite in tests/_test_shelf_looks_db.lua.
--
-- dofile("tests/_fake_shelf_looks.lua")(tabOf) installs it, where
-- tabOf(chip) -> the shelf record (nil when there is none).
return function(tabOf)
    local POSES = { out = true, spine = true, flat = true }
    local M = { POSES = POSES, writes = 0 }
    local function copy(m)
        if type(m) ~= "table" or not next(m) then return nil end
        local o = {}
        for k, v in pairs(m) do o[k] = v end
        return o
    end
    local function set(chip, field, key, v)
        local t = tabOf(chip)
        if not t then return end
        local m = type(t[field]) == "table" and t[field] or {}
        m[key] = v
        t[field] = next(m) and m or nil
        M.writes = M.writes + 1
    end
    function M.poses(chip)
        local t = tabOf(chip)
        local out = {}
        for k, p in pairs(t and type(t.spine_poses) == "table" and t.spine_poses or {}) do
            if POSES[p] then out[k] = p end
        end
        return copy(out)
    end
    function M.sizes(chip) local t = tabOf(chip); return copy(t and t.spine_sizes) end
    function M.setPose(chip, key, pose)
        if pose ~= nil and not POSES[pose] then return end
        set(chip, "spine_poses", key, pose)
    end
    function M.setSize(chip, key, pct)
        pct = tonumber(pct)
        if pct == 100 then pct = nil end
        set(chip, "spine_sizes", key, pct)
    end
    function M.dropBook(chip, key)
        set(chip, "spine_poses", key, nil); set(chip, "spine_sizes", key, nil)
    end
    function M.clearPoses(chip) local t = tabOf(chip); if t then t.spine_poses = nil end end
    function M.dropShelf() end
    function M.migrate() end
    function M._reset() end
    package.loaded["lib/bookshelf_shelf_looks"] = M
    return M
end
