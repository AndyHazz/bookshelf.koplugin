-- lib/bookshelf_anti_ghost.lua
--
-- Performance tweaks > Anti-ghosting: how hard the shelf works against the
-- ghosts e-ink leaves (most of all on colour panels).
--
--   off           no flashes of Bookshelf's own: every refresh is quiet ("ui")
--   auto          shelf page turns flash as often as KOReader's own Full
--                 refresh rate does for book pages (what "Use E-ink refresh
--                 rate for shelf pages" did, issue 529)
--   ghostbusters  every change that can leave a ghost flashes (a full GC16
--                 refresh of its region): each page turn
--                 and shelf switch (just the rows' region), expanding and
--                 collapsing the shelf, closing a menu or a popup over it,
--                 coming back from the screensaver, and the whole screen on a
--                 change of theme
--
-- E-ink only: a flash means nothing elsewhere. The old on/off setting
-- (shelf_full_refresh) reads as auto when on, off when off.
local M = {}

-- The settings store, read lazily: a test standing the shelf in without
-- KOReader has none, and the answer is then Off.
local function store()
    local ok, S = pcall(require, "lib/bookshelf_settings_store")
    return ok and S or nil
end

M.KEY = "anti_ghosting"
M.MODES = { "off", "auto", "ghostbusters" }

local function eink()
    local ok, Device = pcall(require, "device")
    return ok and Device and Device.hasEinkScreen and Device:hasEinkScreen() and true or false
end

-- mode() -> "off" | "auto" | "ghostbusters"
function M.mode()
    local Store = store()
    if not Store then return "off" end
    local ok, v = pcall(Store.read, M.KEY)
    v = ok and v or nil
    if v == "off" or v == "auto" or v == "ghostbusters" then return v end
    local ok2, old = pcall(Store.isTrue, "shelf_full_refresh")
    return (ok2 and old) and "auto" or "off"
end

function M.set(mode)
    local Store = store()
    if Store then Store.save(M.KEY, mode) end
end

-- busting() -> Ghostbusters, on an e-ink screen.
function M.busting()
    return M.mode() == "ghostbusters" and eink()
end

-- refresh(quiet) -> the refresh mode for a change that can leave a ghost in
-- its region: "full" (a GC16 flash of just that region) under Ghostbusters,
-- else quiet (the mode the caller would use, "ui" mostly). Not "flashui":
-- on the Kobo Libra Colour (MTK) and many Kindles KOReader drives that with
-- the AUTO waveform, which can pick a light one that leaves the ghost (the
-- menu's icons stayed on the top panel after it closed). Page turns already
-- flash "full".
function M.refresh(quiet)
    if M.busting() then return "full" end
    return quiet or "ui"
end

-- refreshFull(quiet) -> the same for the whole screen changing at once (a
-- change of theme): "full" under Ghostbusters, else quiet.
function M.refreshFull(quiet)
    if M.busting() then return "full" end
    return quiet or "ui"
end

return M
