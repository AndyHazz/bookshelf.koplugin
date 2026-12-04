-- Per-series box set look: a style and a colour pair a series' own box wears
-- instead of the shelf's. Presentation only, keyed by plain series name like
-- the per-series binding overrides. Unset parts follow the shelf.
local Settings = require("lib/bookshelf_settings_store")
local M = {}
M.KEY = "series_box_looks"

local STYLES = { cover = true, plain = true, spines = true, flat = true }
local SLOTS = { bg = true, fg = true }

local function all()
    local saved = Settings.read(M.KEY)
    return type(saved) == "table" and saved or {}
end

local function validName(name) return type(name) == "string" and name ~= "" end

local function copyColor(c)
    if type(c) ~= "table" then return nil end
    if type(c.hex) == "string" then return { hex = c.hex } end
    if type(c.grey) == "number" then return { grey = c.grey } end
end

local function copyEntry(e)
    if type(e) ~= "table" then return nil end
    local out = {}
    if STYLES[e.style] then out.style = e.style end
    out.bg = copyColor(e.bg)
    out.fg = copyColor(e.fg)
    if next(out) == nil then return nil end
    return out
end

function M.get(name)
    if not validName(name) then return nil end
    return copyEntry(all()[name])
end

function M.style(name)
    local e = M.get(name)
    return e and e.style or nil
end

function M.colors(name)
    local e = M.get(name)
    if not e then return nil, nil end
    return e.bg, e.fg
end

local signatureOf

-- Replace one series' entry (nil removes it); true when something changed.
-- deferred: keep the write in memory (a picker's taps) until M.flush().
local function put(name, entry, deferred)
    local saved = all()
    local old = copyEntry(saved[name])
    if signatureOf(old) == signatureOf(entry) then return false end
    local out = {}
    for k, v in pairs(saved) do out[k] = v end
    out[name] = entry
    if deferred then
        Settings.saveDeferred(M.KEY, out)
    else
        Settings.save(M.KEY, out)  -- save() flushes itself
    end
    return true
end

local function colorSig(c)
    if not c then return "-" end
    if c.hex then return "h" .. c.hex end
    return "g" .. tostring(c.grey)
end

function signatureOf(e)
    if not e then return "" end
    return table.concat({ e.style or "-", colorSig(e.bg), colorSig(e.fg) }, "|")
end

function M.signature(name)
    return signatureOf(M.get(name))
end

function M.setStyle(name, v)
    if not validName(name) then return false end
    if not STYLES[v] then v = nil end
    local e = M.get(name) or {}
    e.style = v
    if next(e) == nil then e = nil end
    return put(name, e)
end

-- Writes one colour slot, deferred. An invalid colour clears the slot.
local function setSlot(name, k, v)
    if not validName(name) or not SLOTS[k] then return false end
    local e = M.get(name) or {}
    e[k] = copyColor(v)
    if next(e) == nil then e = nil end
    return put(name, e, true)
end

-- Flush colour writes a picker deferred; call once when it closes.
function M.flush()
    if Settings.flushPending then Settings.flushPending() else Settings.flush() end
end

-- A picker store for one series: read, save, delete and snapshot / restore of
-- one colour slot ("bg" or "fg"), plus flush(). A snapshot wraps the value so "nothing
-- stored" round-trips.
function M.store(name)
    local s = {}
    function s.partRead(k)
        local e = M.get(name)
        return e and e[k] or nil
    end
    function s.partSave(k, v) return setSlot(name, k, v) end
    function s.partDelete(k) return setSlot(name, k, nil) end
    function s.partSnapshot(k) return { value = s.partRead(k) } end
    function s.partRestore(k, snap)
        return setSlot(name, k, type(snap) == "table" and snap.value or nil)
    end
    s.flush = M.flush
    return s
end

return M
