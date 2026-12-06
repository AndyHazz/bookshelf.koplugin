-- tests/_test_status_tick_covered.lua
-- Issue 549: under a full-screen window that is not marked covers_fullscreen
-- (Storefront's Updates list and its overlays), the minute tick swapped the
-- hero's status line and asked for a panel refresh of it. KOReader repaints
-- the window over it, so nothing wrong was drawn, but the e-ink panel flashed
-- that rectangle and left a ghost of its edge, every minute.
--
-- A tick or device-state event applied while another window is on top keeps
-- the tree current and asks for no refresh; it drops the underlay's copy so
-- the window's close repaints the shelf as it is now. A live preview from a
-- dialog over the shelf (the line editor) still repaints: that is not a tick.
-- Run from the plugin root: lua tests/_test_status_tick_covered.lua
package.path = "./?.lua;" .. package.path
local t  = dofile("tests/_helpers.lua").runner()
local eq = dofile("tests/_helpers.lua").eq

local w  = io.open("lib/bookshelf_widget.lua"):read("*a")
local hm = io.open("lib/bookshelf_hero_modules.lua"):read("*a")

local function compile(code, env, name)
    if _G.setfenv then
        local f = assert(_G.loadstring(code, name)); _G.setfenv(f, env); return f
    end
    return assert(load(code, name, "t", env))
end

local function method(src, pat, name)
    local body = src:match(pat)
    assert(body, "could not find " .. name .. " - renamed?")
    return body
end

local HOLD   = method(w, "\nfunction BookshelfWidget:_holdTickRefresh%(target%)\n(.-)\nend\n", "_holdTickRefresh")
local RIGHT  = method(w, "\nfunction BookshelfWidget:_swapHeroRightColumnInPlace%(regions, region_hint%)\n(.-)\nend\n",
                      "_swapHeroRightColumnInPlace")
local STRIP  = method(w, "\nfunction BookshelfWidget:_swapHeroStatusStrip%(%)\n(.-)\nend\n", "_swapHeroStatusStrip")
local CLOCKS = method(hm, "\nfunction HeroModules%.tickClocks%(bw%)\n(.-)\nend\n", "tickClocks")
local PAINTED = io.open("lib/bookshelf_painted_at.lua"):read("*a")
assert(w:find('local function paintedAt(row) return require("lib/bookshelf_painted_at")(row) end', 1, true),
    "the widget no longer wraps its status row with lib/bookshelf_painted_at")
local BGHOLD = method(w, "\nfunction BookshelfWidget:_holdBackgroundUpdate%(%)\n(.-)\nend\n", "_holdBackgroundUpdate")

-- A rect as Geom gives one: copy() hands back a fresh table.
local function rect(x, y, ww, hh)
    return { x = x, y = y, w = ww, h = hh, copy = function(g) return rect(g.x, g.y, g.w, g.h) end }
end
-- WidgetContainer as far as paintedAt uses it.
local function widgetContainer()
    local Base = {}
    function Base:extend(o) o = o or {}; o.__index = o; return setmetatable(o, { __index = self }) end
    function Base:new(o) o = o or {}; return setmetatable(o, self) end
    return Base
end
local function liftPaintedAt(env)
    return compile(PAINTED, env, "paintedAt")()
end
local ONSTRIP = method(w, "\nfunction BookshelfWidget:_statusOnStrip%(%)\n(.-)\nend\n", "_statusOnStrip")

-- A world with a shelf, maybe a window over it, and a record of what was asked.
local function world(top_is_shelf)
    local W = { dirty = {}, invalidated = 0 }
    local shelf = {}
    local overlay = { name = "storefront updates" }
    W.shelf, W.overlay = shelf, overlay
    local env = setmetatable({}, { __index = _G })
    env.UIManager = {
        getTopmostVisibleWidget = function() return top_is_shelf and shelf or overlay end,
        setDirty = function(_um, widget, mode, region) W.dirty[#W.dirty + 1] = { widget, mode, region } end,
        nextTick = function() end,
    }
    env.require = function(name)
        if name == "lib/bookshelf_underlay" then
            return { invalidate = function() W.invalidated = W.invalidated + 1 end }
        end
        if name == "ui/widget/container/widgetcontainer" then return widgetContainer() end
        if name == "ui/geometry" then return env.Geom end
        return require(name)
    end
    env.Geom = { new = function(_g, o) return rect(o.x, o.y, o.w, o.h) end }
    env.paintedAt = liftPaintedAt(env)
    env.Repo = {}
    env._device_state_expires_at = 0
    env.HeroCard = { buildStatusRow = function() return { dimen = nil } end }
    env.HeroModules = { _tickMinuteHooks = function() end,
                        _swapCell = function() return { x = 0, y = 0, w = 10, h = 10 } end }
    local hold = compile("local self, target = ... ; " .. HOLD, env, "hold")
    shelf._holdTickRefresh = function(s, target) return hold(s, target) end
    local onstrip = compile("local self = ... ; " .. ONSTRIP, env, "onstrip")
    shelf._statusOnStrip = function(s) return onstrip(s) end
    shelf._buildDeviceState = function() return {} end
    shelf._currentHeroBook = function() return nil end
    local hero = { replaceRightColumn = function() return true, { x = 391, y = 37, w = 808, h = 30 } end }
    shelf._hero_card, shelf._hero_parent = hero, { hero }
    -- The line as painted: where it was drawn is in its dimen (paintedAt).
    shelf._hero_status_strip = { group = { { dimen = rect(16, 8, 1040, 40) } }, idx = 1, content_w = 100 }
    shelf._hero_clock_cells = { {} }
    local right = compile("local self, regions, region_hint = ... ; " .. RIGHT, env, "right")
    local strip = compile("local self = ... ; " .. STRIP, env, "strip")
    local clocks = compile("local bw = ... ; " .. CLOCKS, env, "clocks")
    W.right  = function() return right(shelf, {}, "status") end
    W.strip  = function() return strip(shelf) end
    W.clocks = function() return clocks(shelf) end
    return W
end

t.test("a tick under another window swaps the status line but asks for no refresh", function()
    for _i, which in ipairs({ "right", "strip", "clocks" }) do
        local W = world(false)
        W.shelf._in_status_tick = true
        W[which]()
        eq(#W.dirty, 0, which .. ": a refresh was asked for under the window")
        eq(W.invalidated, 1, which .. ": the underlay's copy was kept, so the close restores the old clock")
    end
end)

t.test("a tick with the shelf on top still refreshes", function()
    for _i, which in ipairs({ "right", "strip", "clocks" }) do
        local W = world(true)
        W.shelf._in_status_tick = true
        W[which]()
        eq(#W.dirty, 1, which .. ": no refresh with the shelf on top")
        eq(W.invalidated, 0, which)
    end
end)

t.test("a live preview from a dialog over the shelf still refreshes", function()
    -- The line editor and the size dialogs sit over the shelf and swap the
    -- column to preview each change: not a tick, so they are not held.
    local W = world(false)
    W.right()
    eq(#W.dirty, 1, "the editor's preview was held")
end)

-- The expanded shelf keeps the book mode's card off screen for the swipe
-- back. A swap of its column changed nothing anyone could see (the line
-- editor's preview of the status line, maintainer) and still refreshed where
-- the hero used to be; the strip has its own path.
t.test("on the expanded shelf the off-screen hero card is left alone", function()
    for _i, mode in ipairs({ "current", "micro" }) do
        local W = world(true)
        W.shelf._expanded, W.shelf._hero_mode = true, mode
        eq(W.right(), false, mode .. ": swapped a card that is not on screen")
        eq(#W.dirty, 0, mode .. ": refreshed where the hero used to be")
    end
    local W = world(true)
    W.shelf._hero_mode = "current"
    eq(W.right(), true, "the book hero on screen is still swapped")
end)

t.test("the minute tick and the device-state repaint mark themselves", function()
    local tick = w:match("self%._status_timer_func = function%(%).-Re%-arm at the next minute boundary")
    assert(tick and tick:find("self._in_status_tick = true", 1, true), "the minute tick is not marked")
    local gated = w:match("\nfunction BookshelfWidget:_gatedRepaint%(tokens, debounce%)\n.-\nend\n")
    assert(gated and gated:find("self._in_status_tick = true", 1, true), "_gatedRepaint is not marked")
end)

-- The status strip (micro page header, expanded strip) refreshes where its
-- line was painted. Its row is a VerticalGroup, which keeps no position, so
-- every swap refreshed the whole screen: once a second while a library job or
-- a MangaDex queue ran the line, each a flash on a colour panel (maintainer,
-- Kobo Libra Colour).
t.test("the status strip refreshes only the rectangle its line was painted in", function()
    local W = world(true)
    W.strip()
    eq(#W.dirty, 1)
    local d = W.dirty[1]
    eq(d[1], W.shelf)
    assert(type(d[2]) == "function", "the whole shelf was refreshed: " .. tostring(d[2]))
    local mode, region = d[2]()
    eq(mode, "ui")
    eq(region.x, 16); eq(region.y, 8); eq(region.w, 1040); eq(region.h, 40)
end)

t.test("a line never painted asks for no refresh, never the whole shelf", function()
    local W = world(true)
    W.shelf._hero_status_strip.group[1] = {}
    W.strip()
    eq(#W.dirty, 0, "fell back to a refresh of the whole shelf")
end)

t.test("the new line is recorded where it is painted, for the next swap", function()
    local W = world(true)
    W.strip()
    local row = W.shelf._hero_status_strip.group[1]
    assert(row.paintTo, "the swapped-in line is not wrapped, so the next swap has no rect")
    local painted
    row[1].getSize = function() return { w = 900, h = 36 } end
    row[1].paintTo = function(_r, _bb, x, y) painted = { x, y } end
    eq(row:getSize().w, 900, "the wrapper's size is not its line's")
    row:paintTo({}, 30, 12)
    eq(painted[1], 30); eq(painted[2], 12)
    eq(row.dimen.x, 30); eq(row.dimen.y, 12); eq(row.dimen.w, 900); eq(row.dimen.h, 36)
end)

t.test("both surfaces record their line wrapped", function()
    local micro = method(w, "\nfunction BookshelfWidget:_buildMicroHero%(content_w, hero_h, PAD%)\n(.-)\nend\n", "_buildMicroHero")
    assert(micro:find("paintedAt(status_row),", 1, true), "the micro page header records a bare row")
    local exp = method(w, "\nfunction BookshelfWidget:_buildExpandedStrip%(content_w, strip_h, PAD%)\n(.-)\nend\n", "_buildExpandedStrip")
    assert(exp:find("outer[#outer + 1] = paintedAt(status_row)", 1, true), "the expanded strip records a bare row")
end)

-- Background updates (a chapter downloaded, a library job starting or
-- ending, a book's details changed) with another window over the shelf.
local function bgworld(above)
    local B = { invalidated = 0, rebuilt = 0 }
    local shelf = {}
    local stack = { { widget = { name = "FileManager" } }, { widget = shelf } }
    for _i, wd in ipairs(above) do stack[#stack + 1] = { widget = wd } end
    local env = setmetatable({}, { __index = _G })
    env.UIManager = { _window_stack = stack }
    env.require = function(name)
        if name == "lib/bookshelf_underlay" then
            return { invalidate = function() B.invalidated = B.invalidated + 1 end }
        end
        return require(name)
    end
    shelf._rebuild = function() B.rebuilt = B.rebuilt + 1 end
    local hold = compile("local self = ... ; " .. BGHOLD, env, "bghold")
    B.shelf = shelf
    B.hold = function() return hold(shelf) end
    return B
end

t.test("background update, shelf on top: carried on as before", function()
    local B = bgworld({})
    eq(B.hold(), false)
    eq(B.rebuilt, 0); eq(B.invalidated, 0)
end)

t.test("background update under a toast: the shelf is still on top", function()
    local B = bgworld({ { toast = true }, { invisible = true } })
    eq(B.hold(), false, "a toast or an invisible widget was taken for a window")
end)

t.test("background update under a book: deferred to the book's close, nothing rebuilt", function()
    local B = bgworld({ { name = "ReaderUI" }, { toast = true } })
    eq(B.hold(), true, "refreshed through the page being read")
    eq(B.rebuilt, 0, "rebuilt under the book: a stall in its page turns")
    eq(B.shelf._metadata_dirty_force_full_refresh, true, "the return from the book will not catch up")
end)

t.test("background update under a book with a menu over it: still deferred", function()
    local B = bgworld({ { name = "ReaderUI" }, { name = "touch menu" } })
    eq(B.hold(), true)
    eq(B.rebuilt, 0)
    eq(B.shelf._metadata_dirty_force_full_refresh, true)
end)

t.test("background update for a shelf not on the stack: deferred, nothing refreshed", function()
    local B = bgworld({})
    local env = setmetatable({ UIManager = { _window_stack = { { widget = { name = "ReaderUI" } } } } },
                             { __index = _G })
    local hold = compile("local self = ... ; " .. BGHOLD, env, "bghold_off")
    eq(hold(B.shelf), true, "KOReader refreshes the whole screen for a widget it is not showing")
    eq(B.rebuilt, 0)
    eq(B.shelf._metadata_dirty_force_full_refresh, true)
end)

t.test("background update under a dialog over part of the shelf: refreshed as before", function()
    local B = bgworld({ { name = "book details" } })
    eq(B.hold(), false, "the shelf round the dialog would stay as it was: its close refreshes only its box")
    eq(B.rebuilt, 0); eq(B.invalidated, 0)
end)

t.test("background update under another full-screen window: rebuilt unseen, the underlay's copy dropped", function()
    local B = bgworld({ { name = "file browser", covers_fullscreen = true } })
    eq(B.hold(), true, "refreshed through the window")
    eq(B.rebuilt, 1, "the window's close would show the shelf as it was")
    eq(B.invalidated, 1, "the underlay would paint its old copy back")
    eq(B.shelf._metadata_dirty_force_full_refresh, nil)
end)

t.test("background update: every path that runs one asks first", function()
    local redraw = method(w, "\nfunction BookshelfWidget:_redrawForSource%(%)\n(.-)\nend\n", "_redrawForSource")
    local ask = redraw:find("if self:_holdBackgroundUpdate() then return end", 1, true)
    assert(ask, "_redrawForSource does not ask")
    assert(ask < redraw:find("self:_rebuild()", 1, true), "_redrawForSource asks after rebuilding")
    assert(redraw:find("._spine_fetch_cache.at = 0", 1, true) < ask,
        "the kept list is not expired first, so the deferred rebuild reads the old one")
    local main = io.open("main.lua"):read("*a")
    local meta = method(main, "\nfunction Bookshelf:onBookMetadataChanged%(prop_updated%)\n(.-)\nend\n", "onBookMetadataChanged")
    local m_ask = meta:find("_live_widget:_holdBackgroundUpdate()", 1, true)
    assert(m_ask and m_ask < meta:find("_live_widget:_rebuild()", 1, true), "onBookMetadataChanged does not ask first")
end)

t.done()
