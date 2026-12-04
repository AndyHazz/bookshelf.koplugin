--[[
bookshelf_mangadex_serial.lua -- plain Lua tables to text and back, for what
crosses from a forked child to the UI process and for the MangaDex disk
cache. Strings, numbers, booleans and tables of them only; anything else is
left out. Reading back runs the text with an empty environment, so a cache
file someone edited can hold data but cannot call anything.
]]

local M = {}

-- Lua 5.1 / LuaJIT runs a chunk in an environment set after loading; 5.2+
-- takes it as load's argument. Looked up, not assumed, so both run this.
local setfenv = debug and debug.setfenv
local loadstring = loadstring

local function ser(v, out, depth)
    local tv = type(v)
    if tv == "string" then
        -- %q writes a newline as a backslash and a real newline; the text
        -- crosses the child's pipe one line per message, so spell it \n.
        out[#out + 1] = (string.format("%q", v):gsub("\\\n", "\\n"))
    elseif tv == "number" then
        if v ~= v or v == math.huge or v == -math.huge then
            out[#out + 1] = "0"
        elseif math.floor(v) == v and v > -1e15 and v < 1e15 then
            out[#out + 1] = string.format("%d", v)
        else
            out[#out + 1] = string.format("%.17g", v)
        end
    elseif tv == "boolean" then
        out[#out + 1] = v and "true" or "false"
    elseif tv == "table" then
        if depth > 20 then out[#out + 1] = "{}" return end
        out[#out + 1] = "{"
        local n = #v
        for i = 1, n do
            local item = v[i]
            local ti = type(item)
            if ti == "string" or ti == "number" or ti == "boolean" or ti == "table" then
                ser(item, out, depth + 1)
            else
                out[#out + 1] = "false"   -- keep the list's holes from shifting it
            end
            out[#out + 1] = ","
        end
        for k, item in pairs(v) do
            local tk, ti = type(k), type(item)
            local listed = tk == "number" and k >= 1 and k <= n and math.floor(k) == k
            if not listed and (tk == "string" or tk == "number")
                    and (ti == "string" or ti == "number" or ti == "boolean" or ti == "table") then
                out[#out + 1] = "["
                ser(k, out, depth + 1)
                out[#out + 1] = "]="
                ser(item, out, depth + 1)
                out[#out + 1] = ","
            end
        end
        out[#out + 1] = "}"
    else
        out[#out + 1] = "nil"
    end
end

-- encode(v) -> text
function M.encode(v)
    local out = {}
    ser(v, out, 0)
    return table.concat(out)
end

-- decode(text) -> the value, or nil when it does not read.
function M.decode(text)
    if type(text) ~= "string" or text == "" then return nil end
    local chunk
    if setfenv and loadstring then   -- Lua 5.1 / LuaJIT
        chunk = loadstring("return " .. text)
        if chunk then setfenv(chunk, {}) end
    else
        chunk = load("return " .. text, "=data", "t", {})
    end
    if not chunk then return nil end
    local ok, v = pcall(chunk)
    if ok then return v end
    return nil
end

-- writeFile(path, v) -> true on success. Written beside and renamed, so a
-- crash mid-write never leaves half a file where a whole one was.
function M.writeFile(path, v)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then return false end
    local ok = f:write(M.encode(v))
    f:close()
    if not ok then os.remove(tmp) return false end
    -- rename replaces the old file in one step on the readers' filesystems;
    -- only where it refuses (it exists) is the old one removed first.
    if os.rename(tmp, path) then return true end
    os.remove(path)
    return os.rename(tmp, path) and true or false
end

-- readFile(path) -> the value, or nil.
function M.readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return M.decode(text)
end

return M
