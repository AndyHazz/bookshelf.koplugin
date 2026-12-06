-- tests/_test_scan_progress.lua
-- A background job's progress lives in the shelf's status line.
--
-- Usage (from plugin root): lua tests/_test_scan_progress.lua
--
-- Device report: the "Paginating" message sat in the bottom-left corner with
-- no padding, and "it's not really running in the background because any tap
-- on the screen cancels the run" -- Trapper's TrapWidget takes the whole
-- screen as its tap range. Only Stop may stop the job now.

package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local stack, top, dirty = {}, nil, 0
local scheduled = {}
-- Run what the UIManager stub has queued, once each.
local function runScheduled()
    local q = scheduled
    scheduled = {}
    for _i, fn in ipairs(q) do fn() end
end
local clock = 100
package.loaded["lib/bookshelf_gettime"] = function() return clock end
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ui/uimanager"] = {
    _window_stack = stack,
    isWidgetShown = function(_s, w)
        for _i, e in ipairs(stack) do if e.widget == w then return true end end
        return false
    end,
    getTopmostVisibleWidget = function() return top end,
    setDirty = function() dirty = dirty + 1 end,
    scheduleIn = function(_s, _t, fn) scheduled[#scheduled + 1] = fn end,
    unschedule = function(_s, fn)
        for i = #scheduled, 1, -1 do if scheduled[i] == fn then table.remove(scheduled, i) end end
    end,
}

local P = dofile("lib/bookshelf_scan_progress.lua")

local shelf = { rebuilds = 0, repaints = 0 }
function shelf:_rebuild() self.rebuilds = self.rebuilds + 1 end
function shelf:refreshStatusLine() self.repaints = self.repaints + 1 end

local function reset()
    P._reset()
    scheduled = {}
    for i = #stack, 1, -1 do stack[i] = nil end
    stack[1] = { widget = shelf }
    top = shelf
    shelf.rebuilds, shelf.repaints = 0, 0
    shelf._holdBackgroundUpdate, shelf._strip_h_memo = nil, nil
    dirty = 0
end

-- A MangaDex queue starts and ends here with the shelf under the book being
-- read (or the browser): the relayout's whole-screen refresh drove the panel
-- through it, a flash on a colour panel (maintainer, Kobo Libra Colour). The
-- shelf decides what to do instead (BookshelfWidget:_holdBackgroundUpdate).
t.test("start and finish under another window: the shelf is asked, no refresh", function()
    reset()
    local asked = 0
    function shelf:_holdBackgroundUpdate() asked = asked + 1; return true end
    shelf._strip_h_memo = 42
    P.begin{ title = "x", shelf = function() return shelf end }
    eq(asked, 1, "the start did not ask")
    eq(shelf._strip_h_memo, nil, "the strip's height was kept, so the catch-up lays it out for no line")
    P.finish()
    eq(asked, 2, "the end did not ask")
    eq(shelf.rebuilds, 0); eq(dirty, 0, "refreshed through the window")
end)

t.test("start and finish with the shelf on top: laid out and refreshed", function()
    reset()
    function shelf:_holdBackgroundUpdate() return false end
    P.begin{ title = "x", shelf = function() return shelf end }
    P.finish()
    eq(shelf.rebuilds, 2); eq(dirty, 2)
end)

t.test("start and finish lay the shelf out again; ticks only repaint the line", function()
    reset()
    local job = P.begin{ title = "x", shelf = function() return shelf end }
    eq(shelf.rebuilds, 1, "the line may not have been showing at all")
    assert(P.active() and P.job() == job)
    clock = clock + 2
    P.update{ fraction = 0.5 }
    eq(shelf.repaints, 1); eq(shelf.rebuilds, 1)
    P.finish()
    eq(shelf.rebuilds, 2); assert(not P.active())
end)

t.test("ticks faster than once a second are not painted, unless forced", function()
    reset()
    P.begin{ title = "x", shelf = function() return shelf end }
    clock = clock + 2; P.update{ fraction = 0.1 }
    clock = clock + 0.2; P.update{ fraction = 0.2 }
    eq(shelf.repaints, 1, "an e-ink panel refreshed for every step")
    P.update{ fraction = 0.3, force = true }
    eq(shelf.repaints, 2)
    eq(P.job().fraction, 0.3, "a skipped paint still keeps the value")
end)

t.test("no repaint while something else is on top of the shelf", function()
    reset()
    P.begin{ title = "x", shelf = function() return shelf end }
    top = {}
    P.update{ fraction = 0.5, force = true }
    eq(shelf.repaints, 0)
end)

t.test("Stop interrupts Trapper only while a subprocess is running", function()
    reset()
    local job = P.begin{ title = "x", shelf = function() return shelf end }
    local resumed = 0
    job.dismiss_callback = function() resumed = resumed + 1 end
    P.stop()
    assert(job.stopped)
    eq(resumed, 0, "between calls, resuming would land in the wrong yield")
    job.stopped = false
    job.in_run = true
    P.stop()
    eq(resumed, 1)
    P.stop()
    eq(resumed, 1, "a second Stop is a no-op")
end)

t.test("a book the user opened pauses the job; a parked one does not", function()
    reset()
    P.begin{ title = "x", shelf = function() return shelf end }
    assert(not P.reading())
    table.insert(stack, 1, { widget = { name = "ReaderUI" } })   -- parked, below
    assert(not P.reading(), "a parked reader held the job")
    stack[#stack + 1] = { widget = { name = "ReaderUI" } }       -- opened, above
    assert(P.reading())
end)

t.test("the icon turns on its own timer, many times per book", function()
    reset()
    P.begin{ title = "x", icons = { "A", "B", "C" }, shelf = function() return shelf end }
    local seen = { P.icon() }
    for _i = 1, 3 do
        runScheduled()
        seen[#seen + 1] = P.icon()
    end
    eq(table.concat(seen), "ABCA", "the icon waited for a book to finish")
    local r = shelf.repaints
    clock = clock + 5; P.update{ fraction = 0.5 }
    eq(P.icon(), "A", "a progress update turned the icon as well: frames would skip")
    eq(shelf.repaints, r + 1)
end)

t.test("the timer stops with the job", function()
    reset()
    P.begin{ title = "x", icons = { "A", "B" }, shelf = function() return shelf end }
    P.finish()
    eq(#scheduled, 0, "a finished job still ticking")
    P.begin{ title = "x", icons = { "A", "B" }, shelf = function() return shelf end }
    P.job().stopped = true
    runScheduled()
    eq(#scheduled, 0, "a stopped job still ticking")
end)

t.test("the reader's copy of the status line never shows the job", function()
    local rs = io.open("lib/bookshelf_reader_status.lua"):read("*a")
    local call = rs:match("pcall%(HeroCard%.buildStatusRow,([^%)]*)%)")
    assert(call, "reader status no longer builds the row")
    local _n, commas = call:gsub(",", "")
    eq(commas, 3, "the reader passed allow_job")
end)

t.test("liveShelf: the host's current shelf when it is showing, else the one given", function()
    local old = { name = "old" }
    local live = { name = "live" }
    package.loaded["apps/filemanager/filemanager"] = { instance = { bookshelf = { _widget = live } } }
    package.loaded["apps/reader/readerui"] = {}
    eq(P.liveShelf(old), old, "a shelf that is not on screen must not be used")
    stack[#stack + 1] = { widget = live }
    eq(P.liveShelf(old), live)
    stack[#stack] = nil
    package.loaded["apps/filemanager/filemanager"] = nil
end)

t.test("holdAwake: holds once, and puts the earlier flag back", function()
    local share = { pause_auto_suspend = true }   -- Keep-alive had set it
    package.loaded["pluginshare"] = share
    local UI = package.loaded["ui/uimanager"]
    local prevented, allowed = 0, 0
    UI.preventStandby = function() prevented = prevented + 1 end
    UI.allowStandby = function() allowed = allowed + 1 end
    P.holdAwake(true); P.holdAwake(true)
    eq(prevented, 1, "held twice")
    eq(share.pause_auto_suspend, true)
    P.holdAwake(false); P.holdAwake(false)
    eq(allowed, 1, "released twice")
    eq(share.pause_auto_suspend, true, "the earlier value was not put back")
    share.pause_auto_suspend = nil
    P.holdAwake(true)
    eq(share.pause_auto_suspend, true)
    P.holdAwake(false)
    eq(share.pause_auto_suspend, false)
end)

t.test("the turning-book icons are shared, and main.lua uses them", function()
    eq(#P.BOOK_ICONS, 3)
    local f = assert(io.open("main.lua")); local src = f:read("*a"); f:close()
    assert(src:find("icons  = Progress.BOOK_ICONS", 1, true), "the page count scan keeps its own copy")
end)

t.done()
