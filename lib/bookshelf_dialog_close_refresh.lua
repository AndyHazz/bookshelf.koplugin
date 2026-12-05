-- lib/bookshelf_dialog_close_refresh.lua
--
-- Anti-ghosting's Ghostbusters for KOReader's own dialogs over the shelf.
--
-- Bookshelf's own popups ask Anti-ghosting how to refresh as they close
-- (lib/bookshelf_anti_ghost), and KOReader's menu does through
-- lib/bookshelf_menu_close_refresh. The KOReader dialogs Bookshelf opens over
-- the shelf (a button dialog, a confirm box, an input or text viewer, a
-- spinner...) refresh their area quietly ("ui", "partial") or with
-- "flashui", which on the Kobo Libra Colour and many Kindles does not flash:
-- under Ghostbusters their text was left ghosted on the shelf (the MangaDex
-- title dialog, reported on a KLC).
--
-- install([deps]) wraps each class's onCloseWidget once. When the shelf is
-- the window right under the dialog and Ghostbusters is on, the dialog's
-- area (or the whole screen, for one with no frame of its own) gets a full
-- refresh after KOReader's own. Over a book or the file browser, or with
-- Ghostbusters off, nothing changes. Toasts (Notification) are left alone:
-- they come and go too often for a flash each.
--
-- UIManager:close sends CloseWidget while the dialog is still on the stack,
-- so the window under it is the one it sat on (GestureZones.shelfBelow).

local M = {}

-- The classes, by module. A subclass that inherits onCloseWidget (Multi-
-- InputDialog from InputDialog) is covered by its parent's wrapper; one
-- that defines its own is wrapped in its own right.
M.CLASSES = {
    "ui/widget/buttondialog", "ui/widget/confirmbox", "ui/widget/inputdialog",
    "ui/widget/multiinputdialog", "ui/widget/textviewer", "ui/widget/infomessage",
    "ui/widget/spinwidget", "ui/widget/doublespinwidget", "ui/widget/datetimewidget",
    "ui/widget/sortwidget", "ui/widget/menu", "ui/widget/pathchooser",
    "ui/widget/imageviewer", "ui/widget/progressbardialog",
}

-- region(w) -> the dialog's frame on screen, or nil (the whole screen).
function M.region(w)
    for _i, k in ipairs({ "movable", "frame", "dialog_frame", "spin_frame",
                          "widget_frame", "date_frame" }) do
        local d = type(w[k]) == "table" and w[k].dimen
        if d and d.w and d.w > 0 and d.x then return d end
    end
    return nil
end

-- The wrappers made, so a subclass that inherits one is not wrapped again
-- (one refresh per close).
local wrappers = setmetatable({}, { __mode = "k" })

local function wrap(Class, deps)
    if type(Class) ~= "table" or rawget(Class, "_bookshelf_ghost_close") then return end
    Class._bookshelf_ghost_close = true
    local orig = Class.onCloseWidget
    if orig and wrappers[orig] and rawget(Class, "onCloseWidget") == nil then return end
    local function wrapped(self, ...)
        local r
        if orig then r = orig(self, ...) end
        local Ghost = deps.Ghost or require("lib/bookshelf_anti_ghost")
        if not (Ghost.busting and Ghost.busting()) or self.toast then return r end
        local GZ = deps.GZ or require("lib/bookshelf_gesture_zones")
        if not GZ.shelfBelow(self) then return r end
        local UIManager = deps.UIManager or require("ui/uimanager")
        local region = M.region(self)
        -- The colour flash on a colour panel (AntiGhost.dither).
        local dither = Ghost.dither and Ghost.dither("full") or nil
        UIManager:setDirty(nil, function() return "full", region, dither end)
        return r
    end
    wrappers[wrapped] = true
    Class.onCloseWidget = wrapped
end

-- install([deps]) -- deps (tests): { UIManager, GZ, Ghost, classes = { Class, ... } }.
function M.install(deps)
    deps = deps or {}
    if deps.classes then
        for _i, Class in ipairs(deps.classes) do wrap(Class, deps) end
        return
    end
    for _i, mod in ipairs(M.CLASSES) do
        local ok, Class = pcall(require, mod)
        if ok then wrap(Class, deps) end
    end
end

return M
