--[[--
The windows Bookshelf opened over the shelf, so they can go when it does.

Closing Bookshelf took only the shelf off the screen: a shelf editor, a book
popup or a picker still open (KOReader's menu opens over all of them, with
Close Bookshelf in it) was left standing over the file browser, its buttons
acting on a shelf that was gone (issue 654).

Most of our windows are KOReader's own dialogs, so a window does not say
whose it is. Who called UIManager:show does: the underlay's wrap of it
(lib/bookshelf_underlay) tells this module of every window shown while the
shelf is up, and the ones our own files showed are remembered. KOReader's
menu, another plugin's window and a book are left as they are.
]]

local M = {}

-- A window that opens another as it closes (a picker going back to its
-- editor) is followed, but not for ever.
M.MAX_CLOSES = 50

local _ours  = setmetatable({}, { __mode = "k" })  -- [window] = true
local _shelf = setmetatable({}, { __mode = "v" })  -- [1] = the shelf they are over
local _closing = false

-- ourFile(source) -> is this chunk one of ours: main.lua, a lib/bookshelf_*
-- module, or a micro-module (the ones we ship, or the user's own folder)?
-- main.lua is told by the folder it shares with this file, written the same way
-- ("./plugins/..." and "plugins/..." are one place).
local function plain(source) return (source:gsub("^@", ""):gsub("^%./", "")) end
local _main = (plain(debug.getinfo(1, "S").source):match("^(.*)lib/[^/]+$") or "") .. "main.lua"
local function ourFile(source)
    if type(source) ~= "string" then return false end
    return plain(source) == _main
        or source:find("lib/bookshelf_[%w_]+%.lua$") ~= nil
        or source:find("bookshelf[^/]*/micromodules/[^/]+%.lua$") ~= nil
end

--- calledByUs(um, level): did our code call UIManager:show? level is the
--- frame of the wrap asking, counted from the function calling this. Another
--- plugin may have wrapped show round ours: the caller is then the one above
--- the outermost wrap, the function UIManager.show is now.
function M.calledByUs(um, level)
    local at = level + 1                    -- this function's own frame
    local caller = at + 1
    for l = at, at + 4 do
        local info = debug.getinfo(l, "f")
        if not info then break end
        if info.func == um.show then caller = l + 1; break end
    end
    local info = debug.getinfo(caller, "S")
    return info ~= nil and ourFile(info.source)
end

-- underBook(um, shelf): is a book open over the shelf? What opens then
-- belongs to the book's screen, not the shelf's.
local function underBook(um, shelf)
    local stack = um._window_stack or {}
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if w == shelf then return false end
        if w and w.name == "ReaderUI" then return true end
    end
    return false
end

--- shown(um, window, shelf): our code showed window while shelf was up.
function M.shown(um, window, shelf)
    if type(window) ~= "table" or window == shelf or window.name == "bookshelf" then return end
    -- A toast goes by itself, and is often the word on what was just done.
    if window.toast or window.invisible then return end
    if underBook(um, shelf) then return end
    if _shelf[1] ~= shelf then
        _ours = setmetatable({}, { __mode = "k" })
        _shelf[1] = shelf
    end
    _ours[window] = true
end

function M.isOurs(window) return _ours[window] == true end

--- closing(): the shelf is closing its windows (one that opens now goes too).
function M.closing() return _closing end

--- closeAll(shelf): the shelf is going; close what we opened over it, the
--- top one first, so a picker goes before the editor it came from.
function M.closeAll(shelf)
    if _closing or _shelf[1] ~= shelf then return end
    local um = require("ui/uimanager")
    _closing = true
    local any = false
    for _n = 1, M.MAX_CLOSES do
        local window
        local stack = um._window_stack or {}
        for i = #stack, 1, -1 do
            if _ours[stack[i].widget] then window = stack[i].widget; break end
        end
        if not window then break end
        _ours[window] = nil
        any = true
        local ok, err = pcall(um.close, um, window)
        if not ok then require("logger").warn("[bookshelf] closing a window with the shelf:", err) end
    end
    _closing = false
    _ours = setmetatable({}, { __mode = "k" })
    _shelf[1] = nil
    -- The whole screen, as KOReader refreshes it for the shelf closing alone:
    -- it does so only when nothing asked for a refresh, and a dialog asks for
    -- its own box, which left the shelf showing round it on e-ink.
    if any then um:setDirty(nil, "partial") end
end

return M
