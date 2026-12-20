-- lib/bookshelf_search_sources.lua
-- Which online sources a book's "Search online" asks: one list for covers,
-- one for descriptions, each source on or off (Online tools > Cover search
-- sources / Description search sources). The order stays fixed: Apple and
-- Google first, as they carry the high-resolution covers.
--
-- Every source can be off: a book's Search online is then greyed out
-- (anyOn), rather than searching nowhere.
--
-- Stored as the set of sources turned OFF, so every source is on for a reader
-- who never opens the menu, and a source added later starts on.

local _ = require("lib/bookshelf_i18n").gettext

local M = {}

M.KEYS = { cover = "cover_sources_off", description = "description_sources_off" }

-- id -> label, in search order. The ids are the ones the search modules use.
function M.list(kind)
    if kind == "cover" then
        return {
            { id = "apple",        label = _("Apple Books") },
            { id = "google",       label = _("Google Books") },
            { id = "open_library", label = _("Open Library") },
            { id = "wikidata",     label = _("Wikidata") },
            { id = "hardcover",    label = _("Hardcover") },
        }
    end
    return {
        { id = "apple",        label = _("Apple Books") },
        { id = "google",       label = _("Google Books") },
        { id = "open_library", label = _("Open Library") },
    }
end

local function store() return require("lib/bookshelf_settings_store") end

-- An unreadable store reads as every source on: a search never goes quiet
-- because a setting could not be read.
local function offSet(kind)
    local ok, v = pcall(function() return store().read(M.KEYS[kind]) end)
    return ok and type(v) == "table" and v or {}
end

function M.isOn(kind, id)
    return offSet(kind)[id] ~= true
end

-- How many of the kind's sources are on.
function M.countOn(kind)
    local n = 0
    for _i, s in ipairs(M.list(kind)) do
        if M.isOn(kind, s.id) then n = n + 1 end
    end
    return n
end

-- anyOn(kind) -> whether a search of this kind has anywhere to look.
function M.anyOn(kind)
    return M.countOn(kind) > 0
end

-- set(kind, id, on) -> true once stored.
function M.set(kind, id, on)
    local off = {}
    for k, v in pairs(offSet(kind)) do off[k] = v end
    off[id] = (not on) or nil
    local S = store()
    if next(off) then S.save(M.KEYS[kind], off) else S.delete(M.KEYS[kind]) end
    S.flush()
    return true
end

-- Menu rows for one kind: a tick per source.
function M.menuItems(kind)
    local items = {}
    for _i, s in ipairs(M.list(kind)) do
        items[#items + 1] = {
            text = s.label,
            checked_func = function() return M.isOn(kind, s.id) end,
            keep_menu_open = true,
            callback = function()
                M.set(kind, s.id, not M.isOn(kind, s.id))
            end,
        }
    end
    return items
end

return M
