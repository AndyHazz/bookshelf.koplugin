-- tests/_test_own_windows.lua
-- Issue 654: a window Bookshelf opened over the shelf (the shelf editor, a
-- book popup, a picker) stayed over the file browser when Bookshelf closed.
-- lib/bookshelf_own_windows remembers the windows our own code shows while
-- the shelf is up, and closes the ones still there when the shelf goes.
-- KOReader's windows, other plugins' and a book's are not ours to close.
--
-- Usage (from plugin root): lua tests/_test_own_windows.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local UI
package.loaded["ui/uimanager"] = setmetatable({}, { __index = function(_, k) return UI[k] end })
package.loaded["device"] = { screen = {} }
package.loaded["logger"] = { warn = function() end }

-- chunk(source, code): code as if it stood in that file, the way the caller
-- of UIManager:show is told apart.
local function chunk(source, code)
    if loadstring then return assert(loadstring(code, source))() end
    return assert(load(code, source))()
end
local SHOW = "return function(um, w) um:show(w); return w end"
local ours   = chunk("@lib/bookshelf_chip_editor.lua", SHOW)
local main   = chunk("@main.lua", SHOW)
local theirs = chunk("@plugins/other.koplugin/lib/other.lua", SHOW)
local koreader = chunk("@frontend/apps/filemanager/filemanagermenu.lua", SHOW)

local Own, Underlay, shelf
local function setup()
    UI = { _window_stack = {}, closed = {}, dirty = {} }
    function UI:setDirty(w, mode, region) self.dirty[#self.dirty + 1] = { w = w, mode = mode, region = region } end
    function UI:show(w)
        table.insert(self._window_stack, { widget = w })
        if w.onShow then w:onShow() end
    end
    function UI:isWidgetShown(w)
        for _i, e in ipairs(self._window_stack) do if e.widget == w then return true end end
        return false
    end
    function UI:close(w)
        self.closed[#self.closed + 1] = w.id
        if w.onCloseWidget then w:onCloseWidget() end
        for i = #self._window_stack, 1, -1 do
            if self._window_stack[i].widget == w then table.remove(self._window_stack, i) end
        end
    end
    package.loaded["ui/uimanager"] = UI
    package.loaded["lib/bookshelf_own_windows"] = nil
    package.loaded["lib/bookshelf_underlay"] = nil
    Own = require("lib/bookshelf_own_windows")
    Underlay = require("lib/bookshelf_underlay")
    shelf = { id = "shelf", name = "bookshelf" }
    function shelf:onCloseWidget() self._closed = true; Own.closeAll(self) end
    Underlay.install(shelf)
    koreader(UI, { id = "fm" })
    main(UI, shelf)
end
local function left()
    local ids = {}
    for _i, e in ipairs(UI._window_stack) do ids[#ids + 1] = e.widget.id end
    return table.concat(ids, " ")
end

t.test("the shelf's editor closes with it", function()
    setup()
    ours(UI, { id = "editor" })
    UI:close(shelf)
    eq(left(), "fm")
end)

t.test("a window opened from main.lua is ours too", function()
    setup()
    main(UI, { id = "size" })
    UI:close(shelf)
    eq(left(), "fm")
end)

t.test("windows close from the top down, each once", function()
    setup()
    ours(UI, { id = "editor" }); ours(UI, { id = "picker" })
    UI:close(shelf)
    eq(table.concat(UI.closed, " "), "shelf picker editor")
end)

t.test("KOReader's menu and another plugin's window stay", function()
    setup()
    ours(UI, { id = "editor" })
    koreader(UI, { id = "menu" }); theirs(UI, { id = "plugin" })
    UI:close(shelf)
    eq(left(), "fm menu plugin")
end)

t.test("a window shown through someone else's wrap of show is still told apart", function()
    setup()
    local inner = UI.show
    UI.show = function(um, w) local r = inner(um, w); return r end
    ours(UI, { id = "editor" }); theirs(UI, { id = "plugin" })
    UI:close(shelf)
    eq(left(), "fm plugin")
end)

t.test("a window opened while a book is over the shelf stays with the book", function()
    setup()
    koreader(UI, { id = "reader", name = "ReaderUI", covers_fullscreen = true })
    ours(UI, { id = "reader menu" })
    UI:close(shelf)
    eq(left(), "fm reader reader menu")
end)

t.test("a parked book under the shelf does not keep the shelf's windows", function()
    setup()
    table.insert(UI._window_stack, 2, { widget = { id = "reader", name = "ReaderUI" } })
    ours(UI, { id = "editor" })
    UI:close(shelf)
    eq(left(), "fm reader")
end)

t.test("a notice that goes by itself stays", function()
    setup()
    ours(UI, { id = "toast", toast = true })
    ours(UI, { id = "marker", invisible = true })
    UI:close(shelf)
    eq(left(), "fm toast marker")
end)

t.test("a window that goes back to its parent as it closes leaves nothing", function()
    setup()
    local reopen = chunk("@lib/bookshelf_library_modal.lua",
        "return function(um, parent) return function() um:show(parent) end end")
    ours(UI, { id = "library", onCloseWidget = reopen(UI, { id = "parent" }) })
    UI:close(shelf)
    eq(left(), "fm")
end)

-- KOReader refreshes the whole screen for a close that asked for nothing, but
-- not when something did: a dialog's own box, refreshed as it closed, left the
-- shelf showing round it on e-ink (the rig's panel copy).
t.test("windows closing with the shelf refresh the whole screen", function()
    setup()
    ours(UI, { id = "editor" })
    UI:close(shelf)
    eq(#UI.dirty, 1)
    eq(UI.dirty[1].w, nil); eq(UI.dirty[1].mode, "partial"); eq(UI.dirty[1].region, nil)
end)

t.test("the shelf closing alone asks for nothing more", function()
    setup()
    UI:close(shelf)
    eq(#UI.dirty, 0)
end)

t.test("a window that reopens itself for ever does not hang the close", function()
    setup()
    local w = { id = "zombie" }
    w.onCloseWidget = function() ours(UI, { id = "zombie", onCloseWidget = w.onCloseWidget }) end
    ours(UI, w)
    UI:close(shelf)
    assert(#UI.closed < 100, "closed " .. #UI.closed .. " windows")
end)

t.test("a window whose close fails does not stop the others", function()
    setup()
    ours(UI, { id = "editor" })
    ours(UI, { id = "broken", onCloseWidget = function() error("boom") end })
    UI:close(shelf)
    assert(not left():find("editor"), left())
end)

t.test("an old shelf closing leaves the new shelf and its windows", function()
    setup()
    local new = { id = "new", name = "bookshelf" }
    main(UI, new)
    Underlay.install(new)
    ours(UI, { id = "editor" })
    UI:close(shelf)
    eq(left(), "fm new editor")
end)

t.test("windows opened with the shelf closed are not kept track of", function()
    setup()
    UI:close(shelf)
    local w = ours(UI, { id = "settings" })
    eq(Own.isOurs(w), false)
end)

local src = io.open("lib/bookshelf_widget.lua"):read("*a")
t.test("the shelf's own close asks for it", function()
    local body = src:match("function BookshelfWidget:onCloseWidget%(%)\n(.-)\nend")
    local a = body:find('require("lib/bookshelf_own_windows").closeAll(self)', 1, true)
    local b = body:find("Underlay.release(self)", 1, true)
    assert(a, "onCloseWidget does not close the shelf's windows")
    assert(b and a < b, "the windows must go before the underlay forgets the shelf")
end)

t.test("a closed shelf does not build itself again", function()
    local body = src:match("function BookshelfWidget:_rebuild%(%)\n(.-)\nend")
    assert(body:find("if self._closed then return end", 1, true) < body:find("_rebuildPrepare", 1, true))
end)

t.done()
