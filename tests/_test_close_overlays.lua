-- tests/_test_close_overlays.lua
-- Issue 654: closing Bookshelf while its Start Menu or Full-screen Modules
-- overlay is open left those overlays floating above KOReader's file browser.
-- BookshelfWidget:onCloseWidget() must close overlays belonging to that shelf,
-- while leaving reader-context or another shelf's overlays alone and never
-- calling require() on unloaded overlay modules.
--
-- Usage (from plugin root): lua tests/_test_close_overlays.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local function make_widget_base()
    local W = {}
    W.__index = W
    function W:extend(o) o = o or {}; setmetatable(o, self); self.__index = self; return o end
    function W:new(o)
        o = o or {}; setmetatable(o, self); self.__index = self
        if self.init then o:init() end
        return o
    end
    function W:init() end
    function W:getSize() return { w = 0, h = 0 } end
    function W:paintTo() end
    function W:handleEvent() return false end
    return W
end

for _, name in ipairs({
    "ui/widget/widget",
    "ui/widget/overlapgroup",
    "ui/widget/verticalgroup",
    "ui/widget/verticalspan",
    "ui/widget/container/framecontainer",
    "ui/widget/container/centercontainer",
    "ui/widget/container/widgetcontainer",
    "ui/widget/container/inputcontainer",
}) do
    package.preload[name] = function() return make_widget_base() end
end
package.preload["lib/bookshelf_colour_text"] = function() return make_widget_base() end
package.preload["lib/bookshelf_fonts"] = function() return { getFace = function() return {} end } end
package.preload["ui/geometry"] = function()
    local G = {}
    function G:new(tbl)
        tbl = tbl or {}
        function tbl:copy()
            return { x = self.x, y = self.y, w = self.w, h = self.h, copy = self.copy }
        end
        return tbl
    end
    return G
end
package.preload["ui/size"] = function()
    return { padding = { fullscreen = 10, default = 5 }, border = { default = 1 },
             line = { thin = 1, medium = 2, thick = 3 } }
end
package.preload["ffi/blitbuffer"] = function()
    return { COLOR_WHITE = "white", COLOR_BLACK = "black",
             Color8 = function(n) return { v = n } end,
             gray = function(f) return { gray = f } end }
end
package.preload["device"] = function()
    return {
        screen = { getWidth = function() return 1264 end,
                   getHeight = function() return 1680 end,
                   scaleBySize = function(_, n) return n end },
        input = { group = { Back = "Back" } },
        hasKeys = function() return false end,
        hasDPad = function() return false end,
        isTouchDevice = function() return true end,
    }
end
package.preload["lib/bookshelf_settings_store"] = function()
    return { read = function(_k, d) return d end,
             microFullscreenButton = function() return true end }
end
package.preload["lib/bookshelf_hero_modules"] = function()
    return { build = function() return make_widget_base():new{} end,
             navMove = function() return nil end }
end
package.preload["lib/bookshelf_fullscreen_modules_model"] = function()
    return { load = function() return {} end }
end
package.preload["lib/bookshelf_hero_card"] = function()
    return { buildStatusRow = function() return nil end }
end
package.preload["lib/bookshelf_i18n"] = function()
    return { gettext = function(s) return s end }
end
package.loaded["logger"] = package.loaded["logger"] or {
    dbg = function() end, info = function() end,
    warn = function() end, err = function() end }

local closed_widgets = {}
local dirty_calls = {}
local UI = {
    show = function() end,
    close = function(_, w)
        closed_widgets[#closed_widgets + 1] = w
        if type(w) == "table" and w.onCloseWidget then
            w:onCloseWidget()
        end
    end,
    setDirty = function(_, w, mode)
        dirty_calls[#dirty_calls + 1] = { widget = w, mode = mode }
    end,
    nextTick = function(_, fn) fn() end,
    unschedule = function() end,
}
package.loaded["ui/uimanager"] = UI

local widget_src = assert(io.open("lib/bookshelf_widget.lua")):read("*a")
local function compile(code, env)
    setmetatable(env, { __index = _G })
    if setfenv then
        local f = assert(loadstring(code))
        setfenv(f, env)
        return f
    end
    return assert(load(code, "close_overlays", "t", env))
end

local args, body = widget_src:match("function BookshelfWidget:onCloseWidget%((.-)%)\n(.-)\nend")
assert(body, "BookshelfWidget:onCloseWidget not found")
local onCloseWidget = compile(
    "return function(self" .. (args ~= "" and "," .. args or "") .. ")\n" .. body .. "\nend",
    { Repo = {}, BookshelfWidget = {}, UIManager = UI }
)()

local function make_shelf()
    local s = {
        _hero_mode = "micro",
        rebuild_calls = 0,
        _stopStatusTimer = function() end,
        _flushNavStateNow = function() end,
        _pageCacheClear = function() end,
        _heroKeptClear = function() end,
        _rebuild = function(self) self.rebuild_calls = self.rebuild_calls + 1 end,
    }
    return s
end

local function reset_logs()
    closed_widgets = {}
    dirty_calls = {}
end

local function count_closed(target)
    local n = 0
    for _i, w in ipairs(closed_widgets) do
        if w == target then n = n + 1 end
    end
    return n
end

local MicroFS = require("lib/bookshelf_micro_fullscreen")

t.test("closing shelf closes its open StartMenu and clears StartMenu._live", function()
    reset_logs()
    local shelf = make_shelf()
    local sm_closed_widget = false
    local sm = {
        bw = shelf,
        context = "library",
        onCloseWidget = function(self)
            sm_closed_widget = true
            local SM = package.loaded["lib/bookshelf_start_menu"]
            if SM and SM._live == self then SM._live = nil end
        end,
    }
    package.loaded["lib/bookshelf_start_menu"] = { _live = sm }

    onCloseWidget(shelf)
    eq(count_closed(sm), 1, "StartMenu was not closed via UIManager:close")
    assert(sm_closed_widget, "StartMenu:onCloseWidget did not run")
    eq(package.loaded["lib/bookshelf_start_menu"]._live, nil, "StartMenu._live stayed set")
end)

t.test("closing shelf closes its MicroFullscreen without rebuilding the closed shelf", function()
    reset_logs()
    local shelf = make_shelf()
    local mf = MicroFS.open(shelf)
    assert(shelf._micro_fullscreen == mf, "shelf._micro_fullscreen not set on open")
    assert(MicroFS._live == mf, "MicroFullscreen._live not set on open")

    onCloseWidget(shelf)
    eq(count_closed(mf), 1, "MicroFullscreen was not closed via UIManager:close")
    assert(shelf._micro_fullscreen == nil, "shelf._micro_fullscreen stayed set")
    assert(MicroFS._live == nil, "MicroFullscreen._live stayed set")
    eq(shelf.rebuild_calls, 0, "closing shelf must not call shelf:_rebuild()")
end)

t.test("closing shelf closes both StartMenu and MicroFullscreen when both are open", function()
    reset_logs()
    local shelf = make_shelf()
    local sm = { bw = shelf, context = "library" }
    package.loaded["lib/bookshelf_start_menu"] = { _live = sm }
    local mf = MicroFS.open(shelf)

    onCloseWidget(shelf)
    eq(count_closed(sm), 1, "StartMenu not closed when both overlays open")
    eq(count_closed(mf), 1, "MicroFullscreen not closed when both overlays open")
    eq(package.loaded["lib/bookshelf_start_menu"]._live, nil)
    assert(shelf._micro_fullscreen == nil, "shelf._micro_fullscreen stayed set")
    assert(MicroFS._live == nil, "MicroFullscreen._live stayed set")
end)

t.test("reader-context or another shelf's StartMenu is untouched", function()
    local shelf = make_shelf()
    local other_shelf = make_shelf()

    -- Reader context (bw == nil)
    reset_logs()
    local reader_sm = { bw = nil, context = "reader" }
    package.loaded["lib/bookshelf_start_menu"] = { _live = reader_sm }
    onCloseWidget(shelf)
    eq(count_closed(reader_sm), 0, "reader StartMenu must not be closed")
    eq(package.loaded["lib/bookshelf_start_menu"]._live, reader_sm)

    -- Another shelf's StartMenu
    reset_logs()
    local other_sm = { bw = other_shelf, context = "library" }
    package.loaded["lib/bookshelf_start_menu"] = { _live = other_sm }
    onCloseWidget(shelf)
    eq(count_closed(other_sm), 0, "other shelf's StartMenu must not be closed")
    eq(package.loaded["lib/bookshelf_start_menu"]._live, other_sm)
end)

t.test("another shelf's or reader-context MicroFullscreen is untouched", function()
    local shelf = make_shelf()
    local other_shelf = make_shelf()

    -- Reader shim (bw ~= shelf)
    reset_logs()
    local reader_shim = { _reader_context = true }
    local reader_mf = MicroFS.open(reader_shim)
    onCloseWidget(shelf)
    eq(count_closed(reader_mf), 0, "reader MicroFullscreen must not be closed")
    assert(reader_shim._micro_fullscreen == reader_mf, "reader _micro_fullscreen changed")
    assert(MicroFS._live == reader_mf, "reader MicroFS._live changed")
    MicroFS._live = nil

    -- Another shelf's MicroFullscreen
    reset_logs()
    local other_mf = MicroFS.open(other_shelf)
    onCloseWidget(shelf)
    eq(count_closed(other_mf), 0, "other shelf's MicroFullscreen must not be closed")
    assert(other_shelf._micro_fullscreen == other_mf, "other shelf _micro_fullscreen changed")
    assert(MicroFS._live == other_mf, "other shelf MicroFS._live changed")
    MicroFS._live = nil
end)

t.test("closing shelf with unloaded overlay modules does not require() them", function()
    reset_logs()
    local saved_sm = package.loaded["lib/bookshelf_start_menu"]
    local saved_mf = package.loaded["lib/bookshelf_micro_fullscreen"]
    local saved_sm_pre = package.preload["lib/bookshelf_start_menu"]
    local saved_mf_pre = package.preload["lib/bookshelf_micro_fullscreen"]
    local required = {}

    package.loaded["lib/bookshelf_start_menu"] = nil
    package.loaded["lib/bookshelf_micro_fullscreen"] = nil
    package.preload["lib/bookshelf_start_menu"] = function()
        required[#required + 1] = "start_menu"
        return {}
    end
    package.preload["lib/bookshelf_micro_fullscreen"] = function()
        required[#required + 1] = "micro_fullscreen"
        return {}
    end

    local shelf = make_shelf()
    onCloseWidget(shelf)
    eq(#required, 0, "onCloseWidget required an unloaded overlay module")

    package.preload["lib/bookshelf_start_menu"] = saved_sm_pre
    package.preload["lib/bookshelf_micro_fullscreen"] = saved_mf_pre
    package.loaded["lib/bookshelf_start_menu"] = saved_sm
    package.loaded["lib/bookshelf_micro_fullscreen"] = saved_mf
end)

t.test("MicroFullscreen:onTapClose still rebuilds open shelf, skips closed shelf", function()
    reset_logs()
    local open_shelf = make_shelf()
    local mf_open = MicroFS.open(open_shelf)
    mf_open:onTapClose()
    eq(open_shelf.rebuild_calls, 1, "onTapClose should rebuild an open micro-hero shelf")
    assert(dirty_calls[#dirty_calls] and dirty_calls[#dirty_calls].widget == open_shelf,
        "onTapClose should dirty the open shelf")

    reset_logs()
    local closed_shelf = make_shelf()
    local mf_closed = MicroFS.open(closed_shelf)
    closed_shelf._closed = true
    mf_closed:onTapClose()
    eq(closed_shelf.rebuild_calls, 0, "onTapClose must not rebuild an already-closed shelf")
    eq(#dirty_calls, 0, "onTapClose must not setDirty an already-closed shelf")
end)

t.done()
