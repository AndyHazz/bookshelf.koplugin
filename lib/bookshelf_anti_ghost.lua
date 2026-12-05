-- lib/bookshelf_anti_ghost.lua
--
-- Performance tweaks > Anti-ghosting: how hard the shelf works against the
-- ghosts e-ink leaves (most of all on colour panels).
--
--   off           no flashes of Bookshelf's own: every refresh is quiet ("ui")
--   auto          shelf page turns flash as often as KOReader's own Full
--                 refresh rate does for book pages (what "Use E-ink refresh
--                 rate for shelf pages" did, issue 529)
--   ghostbusters  every change that can leave a ghost flashes (a full
--                 refresh of its region: GC16, or GCC16 on a colour panel,
--                 see colourFlash): each page turn
--                 and shelf switch (just the rows' region), expanding and
--                 collapsing the shelf, going into and out of a series,
--                 group, folder, search or sub-shelf (the shelf menu
--                 becoming the breadcrumb and back), closing a menu or a
--                 popup over it, coming back from the screensaver, and the
--                 whole screen on a change of theme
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

-- colourFlash() -> a full flash goes out as the panel's colour waveform
-- (GCC16) when it is marked dithered: a Kaleido panel with colour on, where
-- KOReader's mxcfb promotes a dithered full refresh and nowhere else. The
-- greyscale GC16 that carried a change left the old picture behind in the
-- coloured top panel (Kobo Libra Colour: the shelf menu's tabs under the
-- breadcrumb); GCC16 carrying the same change left none (maintainer, KLC).
function M.colourFlash()
    local ok, Device = pcall(require, "device")
    if not (ok and Device and Device.hasKaleidoWfm and Device:hasKaleidoWfm()) then return false end
    local S = Device.screen
    return (S and S.isColorEnabled and S:isColorEnabled()) and true or false
end

-- dither(mode, d) -> the dither flag to send with a refresh in `mode`: true
-- for a full flash on a colour panel (colourFlash), whatever Performance
-- tweaks > Colour panel dithering says (off, it left every flash greyscale);
-- else d, the widget's own.
function M.dither(mode, d)
    if mode == "full" and M.colourFlash() then return true end
    return d
end

-- dirty(widget, quiet, region, UIManager) -- THE refresh for a change that
-- can leave a ghost: refresh(quiet)'s mode for `region` (nil: the widget's),
-- as the colour flash on a colour panel (dither). UIManager: the caller's
-- own (a test hands a module its stand-in).
function M.dirty(widget, quiet, region, UIManager)
    UIManager = UIManager or require("ui/uimanager")
    local mode = M.refresh(quiet)
    local own = type(widget) == "table" and widget.dithered or nil
    UIManager:setDirty(widget, mode, region, M.dither(mode, own))
end

return M
