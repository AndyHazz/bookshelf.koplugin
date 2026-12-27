-- Extra multi-select filters for the shelf editor, supplied by a plugin or
-- user patch. Register once, with a unique key (it goes in saved shelves).
--
--     ui.bookshelf:registerFilterDimension("catalogue_publisher", {
--         label = function() return _("Publisher") end,
--         values = function(book) return catalogue.publishers(book.filepath) end,
--     })
--
-- values(book) returns a list of non-empty strings, or nil for no values.
-- Return false for a book outside the provider's scope, even for "none".
-- The book may be a light record. Treat it as read-only and use local data:
-- opening the picker can ask about every book. Any selected value matches;
-- other dimensions still have to match too.
--
-- Optional: sets = { "any", "all", "none" } opens the Genre-style editor.
-- The original key holds "any", key_all and key_not hold the other lists.
-- Use { "any", "none" } for the Collection-style editor. Empty lists don't
-- constrain the book. A book with no values passes an exclusion alone.
--
-- Optional: normalize(value) returns a stable key (normalizing it again
-- must give the same string). Picks retain their original spelling.
-- value_label(key, original) supplies display text; icon is a glyph for the row.
-- revision() returns a string or number that changes when the provider's
-- data changes, for shelves that cache their filtered results.
--
-- Registering again replaces the spec. Pass nil to remove it. Saved picks
-- stay in the shelf and are ignored while the provider is absent.
local M = { API = 1, KEY = "bookshelf.filter_dimensions" }

-- Like the placeholder registry, survive a reload between reader and browser.
local reg = package.loaded[M.KEY]
if not reg then
    reg = { specs = {}, keys = {}, serial = 0 }
    package.loaded[M.KEY] = reg
end

function M.register(key, spec)
    if type(key) ~= "string" or not key:match("^[%w_%-]+$") then return false, "invalid filter key" end
    if require("lib/bookshelf_filter").isBuiltin(key) then return false, "reserved filter key" end
    local storage = { key }
    if spec ~= nil then
        if type(spec) ~= "table" or type(spec.label) ~= "function" or type(spec.values) ~= "function" then
            return false, "label and values must be functions"
        end
        for _i, name in ipairs({ "normalize", "value_label", "revision" }) do
            if spec[name] ~= nil and type(spec[name]) ~= "function" then return false, name .. " must be a function" end
        end
        if spec.icon ~= nil and type(spec.icon) ~= "string" then return false, "icon must be a string" end
        local sets = spec.sets
        if sets ~= nil then
            if type(sets) ~= "table" or sets[1] ~= "any" or sets[#sets] ~= "none"
                    or not (#sets == 2 or (#sets == 3 and sets[2] == "all")) then
                return false, "expected any, all, none or any, none"
            end
            if #sets == 3 then storage[2] = key .. "_all" end
            storage[#storage + 1] = key .. "_not"
        end
        -- A second provider must never read or overwrite another's picks.
        for id, other in pairs(reg.specs) do
            if id ~= key then
                for _, owned in ipairs(other.keys) do
                    for _, candidate in ipairs(storage) do
                        if owned == candidate then return false, "reserved filter key" end
                    end
                end
            end
        end
    end
    reg.serial = reg.serial + 1
    reg.specs[key] = spec and { key = key, keys = storage, spec = spec, serial = reg.serial } or nil
    local keys = {}
    for id in pairs(reg.specs) do keys[#keys + 1] = id end
    table.sort(keys)
    reg.keys = keys
    return true
end

function M.get(key) return reg.specs[key] end
function M.keys() return reg.keys end

-- Report a broken hook once per registration, not once per library book.
local function call(dim, name, ...)
    local ok, value = pcall(dim.spec[name], ...)
    if ok then return value end
    if not dim.warned then
        dim.warned = true
        local loaded, logger = pcall(require, "logger")
        if loaded and logger.warn then logger.warn("[bookshelf] filter", dim.key, name, "failed:", value) end
    end
    return nil, true
end

local function text(s)
    if type(s) == "string" and s ~= "" then return s end
end

function M.descriptor(key)
    local dim = reg.specs[key]
    return { key = key, kind = "multi", label = text(call(dim, "label")) or key, icon = dim.spec.icon }
end

function M.label(dim, key, original)
    original = type(original) == "string" and original or key
    if dim.spec.value_label then return text(call(dim, "value_label", key, original)) or original end
    return original
end

-- Lengths keep a value containing a comma or pipe distinct from several picks.
function M.signature(dim, filter, sortedKeys)
    local revision = dim.spec.revision and call(dim, "revision")
    local rev = type(revision) == "string" and revision or type(revision) == "number" and tostring(revision) or ""
    local parts = { dim.key, dim.serial, #rev .. ":" .. rev }
    for _, name in ipairs(dim.keys) do
        local keys = sortedKeys(filter[name])
        parts[#parts + 1] = #keys
        for _, key in ipairs(keys) do parts[#parts + 1] = #key .. ":" .. key end
    end
    return table.concat(parts, ":")
end

local function normalize(dim, value)
    if not text(value) then return end
    if dim.spec.normalize then return text(call(dim, "normalize", value)) or value end
    return value
end

function M.selection(dim, picks)
    if type(picks) ~= "table" or not next(picks) then return end
    local selected = {}
    for value in pairs(picks) do
        local key = normalize(dim, value)
        if key then selected[key] = value end
    end
    return selected
end

function M.compile(dim, filter)
    local keys = dim.keys
    return {
        dim = dim,
        any = M.selection(dim, filter[dim.key]),
        all = #keys == 3 and M.selection(dim, filter[keys[2]]),
        none = #keys > 1 and M.selection(dim, filter[keys[#keys]]),
    }
end

-- Read each provider once. Only "all" needs a lookup table, so repeated
-- values (including aliases) can't count as two required picks.
function M.matches(book, compiled)
    for _i, pick in ipairs(compiled) do
        local values, failed = call(pick.dim, "values", book)
        if failed or (values ~= nil and type(values) ~= "table") then return false end
        local hit = not pick.any
        local has = pick.all and {}
        for i = 1, values and #values or 0 do
            local key = normalize(pick.dim, values[i])
            if key then
                if pick.none and pick.none[key] then return false end
                if has then has[key] = true end
                if pick.any and pick.any[key] then
                    hit = true
                    if not has and not pick.none then break end
                end
            end
        end
        if not hit then return false end
        if has then
            for key in pairs(pick.all) do if not has[key] then return false end end
        end
    end
    return true
end

function M.count(dim, book, counts, matches, originals)
    local values = call(dim, "values", book)
    if type(values) ~= "table" then return end
    local seen = {}
    for i = 1, #values do
        local key = normalize(dim, values[i])
        if key and not seen[key] then
            seen[key] = true
            if originals and not originals[key] then originals[key] = values[i] end
            counts[key] = (counts[key] or 0) + (matches and 1 or 0)
        end
    end
end

return M
