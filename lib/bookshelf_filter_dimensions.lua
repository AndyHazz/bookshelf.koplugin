-- Extra multi-select filters for the shelf editor, supplied by a plugin or
-- user patch. Register once, with a unique key (it goes in saved shelves).
--
--     ui.bookshelf:registerFilterDimension("catalogue_publisher", {
--         label = function() return _("Publisher") end,
--         values = function(book) return catalogue.publishers(book.filepath) end,
--     })
--
-- values(book) returns a list of non-empty strings, or nil for no values.
-- The book may be a light record. Treat it as read-only and use local data:
-- opening the picker can ask about every book. Any selected value matches;
-- other dimensions still have to match too.
--
-- Optional: normalize(value) returns a stable key (normalizing it again
-- must give the same string),
-- value_label(key) its display text, icon a glyph for the editor row.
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
    if spec ~= nil then
        if type(spec) ~= "table" or type(spec.label) ~= "function" or type(spec.values) ~= "function" then
            return false, "label and values must be functions"
        end
        for _i, name in ipairs({ "normalize", "value_label", "revision" }) do
            if spec[name] ~= nil and type(spec[name]) ~= "function" then return false, name .. " must be a function" end
        end
        if spec.icon ~= nil and type(spec.icon) ~= "string" then return false, "icon must be a string" end
    end
    reg.serial = reg.serial + 1
    reg.specs[key] = spec and { key = key, spec = spec, serial = reg.serial } or nil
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
end

local function text(s)
    if type(s) == "string" and s ~= "" then return s end
end

function M.descriptor(key)
    local dim = reg.specs[key]
    return { key = key, kind = "multi", label = text(call(dim, "label")) or key, icon = dim.spec.icon }
end

function M.label(dim, value)
    if dim.spec.value_label then return text(call(dim, "value_label", value)) or value end
    return value
end

-- Lengths keep a value containing a comma or pipe distinct from several picks.
function M.signature(dim, keys)
    local revision = dim.spec.revision and call(dim, "revision")
    local rev = type(revision) == "string" and revision or type(revision) == "number" and tostring(revision) or ""
    local parts = { dim.key, dim.serial, #rev .. ":" .. rev }
    for i, key in ipairs(keys) do parts[#parts + 1] = #key .. ":" .. key end
    return table.concat(parts, ":")
end

local function normalize(dim, value)
    if not text(value) then return end
    if dim.spec.normalize then return text(call(dim, "normalize", value)) or value end
    return value
end

function M.compile(dim, picks)
    local selected = {}
    for value in pairs(picks) do
        local key = normalize(dim, value)
        if key then selected[key] = true end
    end
    return { dim = dim, selected = selected }
end

-- The picker and the predicate must use exactly the same keys. Matching
-- stops on the first hit and needs no scratch table per book.
function M.matches(book, compiled)
    for _i, pick in ipairs(compiled) do
        local values = call(pick.dim, "values", book)
        if type(values) ~= "table" then return false end
        local hit = false
        for i = 1, #values do
            local key = normalize(pick.dim, values[i])
            if key and pick.selected[key] then hit = true; break end
        end
        if not hit then return false end
    end
    return true
end

function M.count(dim, book, counts, matches)
    local values = call(dim, "values", book)
    if type(values) ~= "table" then return end
    local seen = {}
    for i = 1, #values do
        local key = normalize(dim, values[i])
        if key and not seen[key] then
            seen[key] = true
            counts[key] = (counts[key] or 0) + (matches and 1 or 0)
        end
    end
end

return M
