--[[
bookshelf_mangadex_txt.lua -- mangadex.txt in Bookshelf's settings folder
(settings/bookshelf/mangadex.txt): MangaDex settings a person writes by hand,
from a computer or a file manager, rather than through the menus.

One "name = value" per line (":" works too); a line starting with # is a
note. Every name is optional:

  content = safe            a parent's lock: safe, suggestive, erotica or
                            mature (see bookshelf_mangadex_source
                            ratingLock): what every MangaDex shelf may show,
                            and the Content menu row goes away
  client_id = personal-client-...
  client_secret = ...
  username = ...
  password = ...            the sign-in, typed for you; these four lines
                            are taken out of the file once signed in

Just a client id and secret on two lines, as MangaDex shows them, also
works. Bookshelf never writes the file except to take the sign-in lines out,
so a lock set here stays. It is read again every few seconds while in use: a
change needs no restart.
]]

local M = {}

M.FILE = "mangadex.txt"
M.LOGIN_KEYS = { client_id = true, client_secret = true, username = true, password = true }
local KEYS = { content = true, client_id = true, client_secret = true, username = true, password = true }

-- How long a read is trusted before the file is read again. The file is a
-- few lines and missing for most readers, so this is one cheap io.open.
M.RECHECK_S = 3

function M.path()
    return require("lib/bookshelf_paths").settingsDir() .. "/" .. M.FILE
end

local function trim(v) return (v:gsub("^%s+", ""):gsub("%s+$", "")) end

-- lineKey(line) -> name, value for a "name = value" line we know, else nil.
local function lineKey(line)
    local k, v = line:match("^%s*([%a_]+)%s*[=:]%s*(.-)%s*$")
    k = k and k:lower()
    if k and KEYS[k] then return k, v end
end

-- parse(text) -> table of the values set, or nil when none are.
function M.parse(text)
    if type(text) ~= "string" then return nil end
    text = text:gsub("^\239\187\191", "")   -- a BOM from Windows Notepad
    local d, bare, any, named = {}, {}, false, false
    for line in text:gmatch("[^\r\n]+") do
        if not line:match("^%s*#") then
            local k, v = lineKey(line)
            if k then
                named = true
                if v ~= "" then d[k] = v; any = true end
            elseif trim(line) ~= "" and not line:find("[=:]") then
                bare[#bare + 1] = trim(line)
            end
        end
    end
    if not named and #bare >= 2 then d.client_id, d.client_secret, any = bare[1], bare[2], true end
    return any and d or nil
end

local function readText()
    local f = io.open(M.path(), "rb")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

local _cache, _checked = nil, nil
-- get() -> the file's values ({} when there is no file). Cached for
-- RECHECK_S seconds; the same table until the text changes.
local _text = false
function M.get()
    local now = os.time()
    if _checked and now - _checked < M.RECHECK_S then return _cache end
    _checked = now
    local text = readText()
    if text ~= _text then
        _text = text
        _cache = M.parse(text) or {}
    end
    return _cache
end

-- dropLogin() -- signed in: the sign-in lines go (the details are kept,
-- masked, with the sign-in), anything else stays. No other line left: the
-- file goes.
function M.dropLogin()
    local text = readText()
    if not text then return end
    local keep, named, real = {}, false, false
    text = text:gsub("^\239\187\191", "")
    if text:sub(-1) ~= "\n" then text = text .. "\n" end
    for line in text:gmatch("(.-)\r?\n") do
        local k = lineKey(line)
        if k then named = true end
        if not (k and M.LOGIN_KEYS[k]) then keep[#keep + 1] = line end
    end
    if not named then keep = {} end     -- the bare two-line form: all sign-in
    for _i, line in ipairs(keep) do
        if trim(line) ~= "" and not line:match("^%s*#") then real = true end
    end
    if not real then
        os.remove(M.path())
    else
        local out = table.concat(keep, "\n"):gsub("\n\n+$", "\n")
        local f = io.open(M.path(), "wb")
        if f then f:write(out); f:close() end
    end
    M._reset()
end

function M._reset() _cache, _checked, _text = nil, nil, false end

return M
