-- tests/_test_reader_park.lua
-- Pure-Lua tests for lib/bookshelf_reader_park (hot reader parking: the
-- shelf splices above a live ReaderUI instead of closing the document).
-- KOReader runtime modules are stubbed via package.loaded before dofile.

package.path = "./?.lua;./?/init.lua;" .. package.path

local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

-- Controllable stubs -------------------------------------------------------
-- Fake clock: the module resolves its timer through socket.gettime, so
-- stubbing socket before dofile gives the tests full control of "now"
-- (drives the input-idle trigger).
local fake_now = 1000
package.loaded["socket"] = { gettime = function() return fake_now end }

local hot_park_enabled = true
local ticks = {}
local dirty_calls = {}

local closed_widgets = {}
local scheduled = {}
local UIManager = {
    _window_stack = {},
    nextTick = function(_self, fn) ticks[#ticks + 1] = fn end,
    setDirty = function(_self, w, mode) dirty_calls[#dirty_calls + 1] = { w = w, mode = mode } end,
    show = function() end,
    close = function(_self, w) closed_widgets[#closed_widgets + 1] = w end,
    forceRePaint = function() end,
    scheduleIn = function(_self, _s, fn) scheduled[#scheduled + 1] = fn end,
    unschedule = function(_self, fn)
        for i = #scheduled, 1, -1 do
            if scheduled[i] == fn then table.remove(scheduled, i) end
        end
    end,
}
local function drainTicks()
    while #ticks > 0 do (table.remove(ticks, 1))() end
end
-- Snapshot semantics: fires what is scheduled NOW; anything a fired
-- closure re-schedules stays queued for the next call (the deferral test
-- relies on this - a drain-until-empty loop would spin forever on the
-- finish's retry).
local function fireScheduled()
    local batch = scheduled
    scheduled = {}
    for _i, fn in ipairs(batch) do fn() end
end

local ReaderUI = { instance = nil }
local repo_calls = {}

package.loaded["ui/uimanager"] = UIManager
package.loaded["apps/reader/readerui"] = ReaderUI
package.loaded["ui/event"] = { new = function(_self, name) return { name = name } end }
package.loaded["logger"] = { dbg = function() end, info = function() end,
                             warn = function() end, err = function() end }
package.loaded["lib/bookshelf_settings_store"] = {
    nilOrTrue = function(k)
        if k == "hot_park" then return hot_park_enabled end
        return true
    end,
}
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ui/widget/infomessage"] = {
    new = function(_self, o) return o or {} end,
}
package.loaded["lib/bookshelf_book_repository"] = {
    invalidateStatsCache     = function(fp) repo_calls[#repo_calls + 1] = "stats:" .. fp end,
    invalidateProgressCache  = function(fp) repo_calls[#repo_calls + 1] = "progress:" .. tostring(fp) end,
    invalidateReadStateCache = function() repo_calls[#repo_calls + 1] = "readstate" end,
}
package.loaded["ui/widget/booklist"] = {
    setBookInfoCacheProperty = function() end,
}
-- Controllable screen rotation for the orientation guard (issue #266).
-- park() resolves this lazily via require("device").screen only when a
-- pre-read rotation is recorded, so it stays inert for the other tests.
local screen_rotation = 0
-- Every inhibitInputUntil call, in order (issue 610).
local inhibit_calls = {}
package.loaded["device"] = {
    input = {
        inhibitInputUntil = function(_self, v) inhibit_calls[#inhibit_calls + 1] = v end,
    },
    screen = {
        getRotationMode = function() return screen_rotation end,
        setRotationMode = function(_self, m) screen_rotation = m end,
        getWidth  = function() return 100 end,
        getHeight = function() return 100 end,
    },
}

local Park = dofile("lib/bookshelf_reader_park.lua")

-- Fixture builders ----------------------------------------------------------
local function makeRui(file)
    return {
        document     = { file = file },
        doc_settings = { readSetting = function() return 0.42 end },
        events       = {},
        handleEvent  = function(self, e) self.events[#self.events + 1] = e.name end,
        saved        = false,
        saveSettings = function(self) self.saved = true end,
        highlight    = { onClose = function() end },
    }
end
local function makePlugin(rui)
    return {
        ui = rui,
        raised = false, shown = false,
        _raiseInPlace = function(self) self.raised = true; return true end,
        show          = function(self) self.shown  = true end,
    }
end
local function reset()
    ticks = {}
    dirty_calls = {}
    repo_calls = {}
    closed_widgets = {}
    scheduled = {}
    hot_park_enabled = true
    screen_rotation = 0
    ReaderUI.instance = nil
    Park.noteRealClose()
    Park.consumeClosingToFM() -- drain any leftover one-shot
    Park.clearExit()          -- and any latched exit-in-flight flag
end

print("--- Park.park ---")

t.test("park returns false when the setting is off", function()
    reset()
    hot_park_enabled = false
    local rui = makeRui("/books/a.epub")
    ReaderUI.instance = rui
    assert(Park.park(makePlugin(rui)) == false)
    assert(Park.isParked() == false)
end)

t.test("park returns false with no live document", function()
    reset()
    local rui = makeRui("/books/a.epub")
    rui.document = nil
    ReaderUI.instance = rui
    assert(Park.park(makePlugin(rui)) == false)
end)

t.test("park returns false when the shelf is not on the stack", function()
    reset()
    local rui = makeRui("/books/a.epub")
    ReaderUI.instance = rui
    local plugin = makePlugin(rui)
    plugin._raiseInPlace = function() return false end
    assert(Park.park(plugin) == false)
    assert(Park.isParked() == false)
end)

t.test("successful park: chrome closed, shelf raised, state set", function()
    reset()
    local rui = makeRui("/books/a.epub")
    ReaderUI.instance = rui
    local plugin = makePlugin(rui)
    assert(Park.park(plugin) == true)
    assert(plugin.raised, "expected _raiseInPlace")
    assert(rui.events[1] == "CloseReaderMenu")
    assert(rui.events[2] == "CloseConfigMenu")
    assert(Park.isParked() == true)
    assert(Park.parkedFile() == "/books/a.epub")
    -- Deferred work has not run yet
    assert(rui.saved == false and plugin.shown == false)
    drainTicks()
    assert(rui.saved, "expected saveSettings flush on the tick")
    assert(plugin.shown, "expected warm show() on the tick")
    local seen = table.concat(repo_calls, ",")
    assert(seen:find("stats:/books/a%.epub"), "stats invalidation: " .. seen)
    assert(seen:find("readstate"), "read-state invalidation: " .. seen)
end)

-- Orientation guard (issue #266, reader-context regression): the pre-read rotation
-- lives on the canonical shelf widget (_live_widget), NOT on the reader-host
-- plugin's own self._widget (which is nil at park time - its show() has not
-- run). park() takes the widget as an argument so it reads the right one.
t.test("park declines when orientation changed (canonical widget arg)", function()
    reset()
    local rui = makeRui("/books/a.epub")
    ReaderUI.instance = rui
    local plugin = makePlugin(rui) -- reader-host plugin, no _widget
    local shelf = { _pre_read_rotation = 0 } -- shelf was portrait pre-read
    screen_rotation = 1 -- book was read in landscape
    assert(Park.park(plugin, shelf) == false,
        "must decline to park so the normal close restores portrait")
    assert(Park.isParked() == false)
end)

t.test("park still parks when orientation is unchanged", function()
    reset()
    local rui = makeRui("/books/a.epub")
    ReaderUI.instance = rui
    local plugin = makePlugin(rui)
    local shelf = { _pre_read_rotation = 0 }
    screen_rotation = 0 -- same orientation throughout
    assert(Park.park(plugin, shelf) == true,
        "same-orientation exits keep the instant-reopen park")
    assert(Park.isParked() == true)
end)

t.test("deferred park work is skipped after a real close in the gap", function()
    reset()
    local rui = makeRui("/books/a.epub")
    ReaderUI.instance = rui
    local plugin = makePlugin(rui)
    assert(Park.park(plugin) == true)
    Park.noteRealClose()
    drainTicks()
    assert(plugin.shown == false, "show() must not run for a dead park")
end)

print("--- isParked self-heal ---")

t.test("isParked self-heals when ReaderUI.instance changes", function()
    reset()
    local rui = makeRui("/books/a.epub")
    ReaderUI.instance = rui
    assert(Park.park(makePlugin(rui)) == true)
    ReaderUI.instance = makeRui("/books/b.epub") -- KOReader swapped readers
    assert(Park.isParked() == false)
    assert(Park.parkedFile() == nil)
end)

print("--- Park.unpark ---")

t.test("unpark splices the reader to the top and clears state", function()
    reset()
    local rui = makeRui("/books/a.epub")
    ReaderUI.instance = rui
    local shelf = {
        timer_stopped = false,
        _hero_current_memo = { stale = true },
        _stopStatusTimer = function(self) self.timer_stopped = true end,
    }
    UIManager._window_stack = { { widget = rui }, { widget = shelf } }
    assert(Park.park(makePlugin(rui)) == true)
    local cb_rui = nil
    assert(Park.unpark(shelf, function(r) cb_rui = r end) == true)
    assert(UIManager._window_stack[2].widget == rui, "reader must be topmost")
    assert(shelf.timer_stopped, "status timer must stop")
    assert(shelf._hero_current_memo == nil, "hero memo must drop")
    assert(cb_rui == rui, "after_open_callback receives the ReaderUI")
    assert(Park.isParked() == false)
    assert(#dirty_calls == 1 and dirty_calls[1].w == rui)
end)

t.test("unpark on a non-parked session is a false no-op", function()
    reset()
    assert(Park.unpark({}) == false)
end)

-- Issue 610: a parked reopen is instant, so it never passes through
-- ReaderUI:init, which is where KOReader stops input while a book opens. The
-- second tap of a double tap on the hero then landed on the reader and
-- turned the page. The reopen starts the same guard KOReader gives any newly
-- shown screen.
t.test("unpark ignores input until the reader is on screen", function()
    reset()
    inhibit_calls = {}
    local rui = makeRui("/books/a.epub")
    ReaderUI.instance = rui
    local shelf = { _stopStatusTimer = function() end }
    UIManager._window_stack = { { widget = rui }, { widget = shelf } }
    assert(Park.park(makePlugin(rui)) == true)
    assert(Park.unpark(shelf) == true)
    assert(#inhibit_calls == 1 and inhibit_calls[1] == true,
        "a parked reopen must call Input:inhibitInputUntil(true)")
end)

t.test("a refused unpark leaves input alone", function()
    reset()
    inhibit_calls = {}
    assert(Park.unpark({}) == false)
    assert(#inhibit_calls == 0, "nothing reopened, so input must not be blocked")
end)

print("--- opportunistic finish (idle probe) ---")

-- Shared fixture: parked reader under the shelf, probe armed.
local function parkFixture()
    local rui = makeRui("/books/a.epub")
    rui.close_calls = 0
    rui.onClose = function()
        assert(Park.isFinishingClose(), "finishing flag must be up during onClose")
        rui.close_calls = rui.close_calls + 1
    end
    rui.showFileManager = function(_self, f) rui.fm_file = f end
    ReaderUI.instance = rui
    local plugin = makePlugin(rui)
    local shelf_widget = { _stopStatusTimer = function() end }
    plugin._widget = shelf_widget
    UIManager._window_stack = { { widget = rui }, { widget = shelf_widget } }
    assert(Park.park(plugin) == true)
    drainTicks() -- park's own refresh tick
    plugin.raised, plugin.shown = false, false
    return rui, plugin, shelf_widget
end

t.test("probe reschedules while input is recent, closes once idle", function()
    reset()
    local rui, plugin = parkFixture()
    assert(#scheduled == 1, "park must arm the idle probe")
    fake_now = fake_now + 5
    fireScheduled() -- only 5s idle: not yet
    assert(rui.close_calls == 0, "must not close while recently active")
    assert(#scheduled == 1, "probe must re-arm")
    fake_now = fake_now + 31
    fireScheduled() -- 36s idle: close
    assert(rui.close_calls == 1, "reader must real-close once idle")
    assert(rui.fm_file == "/books/a.epub")
    assert(plugin.raised and plugin.shown,
        "finish must re-raise and warm-show the shelf over the fresh FM")
    assert(Park.isParked() == false)
    drainTicks()
    assert(Park.isFinishingClose() == false, "flag must clear on the next tick")
end)

t.test("noteInput resets the idle clock", function()
    reset()
    local rui = parkFixture()
    fake_now = fake_now + 31
    Park.noteInput() -- user touched something just now
    fireScheduled()
    assert(rui.close_calls == 0, "fresh input must hold the close off")
    assert(#scheduled == 1, "probe re-armed")
end)

t.test("probe defers while something covers the shelf", function()
    reset()
    local rui = parkFixture()
    table.insert(UIManager._window_stack, { widget = {} }) -- popup on top
    fake_now = fake_now + 60
    fireScheduled()
    assert(rui.close_calls == 0, "must not finish under a live popup")
    assert(Park.isParked() == true, "still parked while deferred")
    assert(#scheduled == 1, "probe must re-arm")
    table.remove(UIManager._window_stack) -- popup dismissed
    fireScheduled()
    assert(rui.close_calls == 1, "finish runs once the shelf is topmost again")
end)

t.test("unpark cancels the probe", function()
    reset()
    local rui, _plugin, shelf = parkFixture()
    assert(Park.unpark(shelf) == true)
    assert(#scheduled == 0, "unpark must unschedule the probe")
    fake_now = fake_now + 60
    fireScheduled()
    assert(rui.close_calls == 0, "no real close after an unpark")
end)

t.test("a real close cancels the probe", function()
    reset()
    parkFixture()
    Park.noteRealClose()
    assert(#scheduled == 0, "noteRealClose must unschedule the probe")
end)

print("--- Park.finishToMenu ---")

t.test("menu tap while parked converts: close, then FM menu", function()
    reset()
    local rui = parkFixture()
    local menu_opened = false
    package.loaded["apps/filemanager/filemanager"] = {
        instance = { menu = { onShowMenu = function() menu_opened = true end } },
    }
    assert(Park.finishToMenu() == true)
    assert(rui.close_calls == 1, "menu conversion must real-close the book")
    assert(menu_opened, "the fresh FM menu must open after the finish")
    assert(Park.isParked() == false)
    package.loaded["apps/filemanager/filemanager"] = nil
end)

t.test("finishToMenu is a false no-op when not parked", function()
    reset()
    assert(Park.finishToMenu() == false)
end)

print("--- Park.runInFileManager ---")

t.test("parked: finishes the park, then runs the action with the reborn FM", function()
    reset()
    local fake_fm = { bookinfo = {} }
    package.loaded["apps/filemanager/filemanager"] = { instance = nil }
    local rui = parkFixture()
    -- showFileManager rebirths the FM: mirror that by setting the instance.
    rui.showFileManager = function(_self, f)
        rui.fm_file = f
        package.loaded["apps/filemanager/filemanager"].instance = fake_fm
    end
    local got_fm
    assert(Park.runInFileManager(function(fm) got_fm = fm end) == true)
    assert(rui.close_calls == 1, "must real-close the parked book first")
    assert(got_fm == fake_fm, "action must receive the reborn FileManager.instance")
    assert(Park.isParked() == false)
    package.loaded["apps/filemanager/filemanager"] = nil
end)

t.test("not parked: no finish, action still runs with the current FM", function()
    reset()
    local fake_fm = { bookinfo = {} }
    package.loaded["apps/filemanager/filemanager"] = { instance = fake_fm }
    local got_fm, ran = nil, false
    assert(Park.runInFileManager(function(fm) ran = true; got_fm = fm end) == false)
    assert(ran, "action must run even when not parked")
    assert(got_fm == fake_fm, "action gets the already-live FileManager.instance")
    package.loaded["apps/filemanager/filemanager"] = nil
end)

t.test("action errors are contained (pcall'd) and still finish the park", function()
    reset()
    package.loaded["apps/filemanager/filemanager"] = { instance = {} }
    local rui = parkFixture()
    rui.showFileManager = function() end
    -- A throwing action must not propagate or leave the park half-finished.
    assert(Park.runInFileManager(function() error("boom") end) == true)
    assert(rui.close_calls == 1)
    assert(Park.isParked() == false)
    package.loaded["apps/filemanager/filemanager"] = nil
end)

print("--- Park.closeShelfToFileManager ---")

t.test("not parked returns false", function()
    reset()
    assert(Park.closeShelfToFileManager({}) == false)
end)

t.test("closes the parked reader to the FileManager behind the shelf", function()
    reset()
    local rui = makeRui("/books/a.epub")
    local closed_file, fm_file
    rui.onClose = function(_self, _full)
        -- onCloseDocument consumes the one-shot during the real close
        assert(Park.consumeClosingToFM() == true,
            "closing-to-FM one-shot must be set during onClose")
        closed_file = rui.document.file
    end
    rui.showFileManager = function(_self, f) fm_file = f end
    ReaderUI.instance = rui
    local shelf = { _stopStatusTimer = function() end }
    UIManager._window_stack = { { widget = rui }, { widget = shelf } }
    assert(Park.park(makePlugin(rui)) == true)
    ticks = {} -- discard park's deferred refresh; this test is about the exit
    assert(Park.closeShelfToFileManager(shelf) == true)
    assert(Park.isParked() == false)
    assert(closed_file == nil, "real close must be deferred to the tick")
    drainTicks()
    assert(closed_file == "/books/a.epub", "reader must real-close on the tick")
    assert(fm_file == "/books/a.epub", "showFileManager must receive the file")
    local shelf_closed = false
    for _i, w in ipairs(closed_widgets) do
        if w == shelf then shelf_closed = true end
    end
    assert(shelf_closed, "shelf widget must be dismissed after FM shows")
    assert(Park.consumeClosingToFM() == false, "one-shot must not leak")
end)

print("--- Park.ensureFileManager ---")

t.test("no-op (false) when a FileManager already exists", function()
    reset()
    local called = false
    package.loaded["apps/filemanager/filemanager"] = { instance = { menu = {} } }
    local rui = makeRui("/books/a.epub")
    rui.showFileManager = function() called = true end
    assert(Park.ensureFileManager(rui, "/books/a.epub") == false)
    assert(not called, "an existing FileManager must not be respawned")
    package.loaded["apps/filemanager/filemanager"] = nil
end)

-- The hostless shelf (#302): a close route that leaves no FileManager and no
-- parked reader strands the shelf with nothing to forward gestures to, so the
-- KOReader top menu goes dead until something spawns an FM.
t.test("spawns the FileManager when there is none, passing the closed file", function()
    reset()
    local fake_fm = { menu = {} }
    package.loaded["apps/filemanager/filemanager"] = { instance = nil }
    local rui = makeRui("/books/a.epub")
    local got_file
    rui.showFileManager = function(_self, f)
        got_file = f
        package.loaded["apps/filemanager/filemanager"].instance = fake_fm
    end
    assert(Park.ensureFileManager(rui, "/books/a.epub") == true)
    assert(got_file == "/books/a.epub", "the closed file locates the FM's folder")
    package.loaded["apps/filemanager/filemanager"] = nil
end)

t.test("false when the reader has no showFileManager", function()
    reset()
    package.loaded["apps/filemanager/filemanager"] = { instance = nil }
    assert(Park.ensureFileManager(makeRui("/books/a.epub"), "/books/a.epub") == false)
    assert(Park.ensureFileManager(nil, "/books/a.epub") == false)
    package.loaded["apps/filemanager/filemanager"] = nil
end)

t.test("false (contained) when showFileManager throws", function()
    reset()
    package.loaded["apps/filemanager/filemanager"] = { instance = nil }
    local rui = makeRui("/books/a.epub")
    rui.showFileManager = function() error("boom") end
    assert(Park.ensureFileManager(rui, "/books/a.epub") == false,
        "a failed spawn must report false, not raise")
    package.loaded["apps/filemanager/filemanager"] = nil
end)

t.test("false when showFileManager runs but no instance appears", function()
    reset()
    package.loaded["apps/filemanager/filemanager"] = { instance = nil }
    local rui = makeRui("/books/a.epub")
    rui.showFileManager = function() end -- silently does nothing
    assert(Park.ensureFileManager(rui, "/books/a.epub") == false,
        "the return value must reflect the FM actually existing")
    package.loaded["apps/filemanager/filemanager"] = nil
end)

print("--- Park.noteExit / isExiting ---")

t.test("not exiting by default", function()
    reset()
    assert(Park.isExiting() == false)
end)

t.test("noteExit latches, and the timed backstop clears it", function()
    reset()
    Park.noteExit()
    assert(Park.isExiting() == true)
    assert(#scheduled == 1, "noteExit must arm exactly one timed clear")
    Park.noteExit() -- repeat calls must not stack more clears
    assert(#scheduled == 1)
    fireScheduled()
    assert(Park.isExiting() == false,
        "a cancelled or failed exit must not suppress the next book close")
end)

t.test("clearExit is idempotent", function()
    reset()
    Park.noteExit()
    Park.clearExit()
    Park.clearExit()
    assert(Park.isExiting() == false)
end)

t.test("_raiseInPlace's deferred refreshfunc must not index the upvalue", function()
    -- The Reddit crash (2026-08-22): setDirty's refreshfunc runs LATER, in
    -- UIManager's repaint, and "Reset document settings" tears the shelf down
    -- in between - the close callback nils the module upvalue _live_widget,
    -- and a refreshfunc written against the upvalue indexes nil and takes
    -- KOReader down. Pin that the closure captures a LOCAL widget instead.
    local f = io.open("main.lua", "r")
    assert(f, "cannot read main.lua")
    local src = f:read("*a")
    f:close()
    local i = src:find("function Bookshelf:_raiseInPlace", 1, true)
    assert(i, "_raiseInPlace went missing")
    local j = src:find("\nend", i, true) or #src
    local body = src:sub(i, j)
    local fn = body:match("setDirty%([^,]+,%s*(function%(%).-end)%)")
    assert(fn, "_raiseInPlace no longer queues a refreshfunc - update this pin")
    assert(not fn:find("_live_widget", 1, true),
        "the deferred refreshfunc must close over a local copy, "
        .. "never the mutable _live_widget upvalue")
end)

t.test("idleSeconds: the clock starts on first use and counts from the last input", function()
    -- A fresh instance: nothing has stamped it yet, so the first call must
    -- start the clock rather than report idle since boot.
    fake_now = 5000
    local Fresh = dofile("lib/bookshelf_reader_park.lua")
    assert(Fresh.idleSeconds() == 0, "first call baselines rather than reporting idle since boot")
    fake_now = 5090
    assert(Fresh.idleSeconds() == 90, "ninety seconds without input")
    Fresh.noteInput()
    assert(Fresh.idleSeconds() == 0, "an input resets it")
    fake_now = 5150
    assert(Fresh.idleSeconds() == 60)
end)

t.test("adoptSummary: a summary written from the shelf reaches the parked reader", function()
    -- Reddit report: a rating and review given from the shelf while the
    -- book was parked were wiped by the parked reader's close a minute later.
    reset()
    local disk = { ["/books/a.epub"] = { rating = 4, note = "A fine read.", status = "complete" } }
    package.loaded["docsettings"] = { open = function(_self, f)
        return { readSetting = function(_s, k) return k == "summary" and disk[f] or nil end }
    end }
    local rui = makeRui("/books/a.epub")
    local held = { summary = { status = "reading" } }
    rui.doc_settings = {
        readSetting = function(_s, k) return held[k] end,
        saveSetting = function(_s, k, v) held[k] = v end,
    }
    ReaderUI.instance = rui
    assert(Park.park(makePlugin(rui)) == true)
    Park.adoptSummary("/books/b.epub")             -- another book: untouched
    assert(held.summary.rating == nil)
    Park.adoptSummary("/books/a.epub")
    assert(held.summary.rating == 4 and held.summary.note == "A fine read.")
    -- Not parked: nothing to do, and no error.
    Park.noteRealClose()
    ReaderUI.instance = nil
    Park.adoptSummary("/books/a.epub")
    package.loaded["docsettings"] = nil
end)

t.test("a parked reader's own saves take the sidecar's summary, until it is reopened", function()
    -- Another plugin (or anything) writes the parked book's summary: the
    -- reader's close, by whatever route, must not write its old one back.
    reset()
    local disk = { ["/books/a.epub"] = { rating = 5, status = "complete" } }
    package.loaded["docsettings"] = { open = function(_self, f)
        return { readSetting = function(_s, k) return k == "summary" and disk[f] or nil end }
    end }
    local saves = 0
    local Class = {}
    Class.__index = Class
    function Class:saveSettings() saves = saves + 1; self.saved_summary = self.held.summary end
    local rui = setmetatable(makeRui("/books/a.epub"), Class)
    rui.saveSettings = nil                         -- the class's, as a real ReaderUI
    rui.held = { summary = { status = "reading" } }
    rui.doc_settings = {
        readSetting = function(_s, k) return rui.held[k] end,
        saveSetting = function(_s, k, v) rui.held[k] = v end,
    }
    ReaderUI.instance = rui
    assert(Park.park(makePlugin(rui)) == true)
    drainTicks()
    -- The park's own flush kept the reader's summary (it was the newer then).
    eq(saves, 1)
    eq(rui.saved_summary.status, "reading")
    -- A later save (the real close), the document already gone: the disk's.
    rui.document = nil
    rui:saveSettings()
    eq(saves, 2)
    eq(rui.saved_summary.rating, 5)
    -- Reopened: guard lifted, the class's saveSettings again.
    rui.document = { file = "/books/a.epub" }
    UIManager._window_stack = { { widget = rui } }
    Park.unpark(nil)
    eq(rawget(rui, "saveSettings"), nil)
    UIManager._window_stack = {}
    package.loaded["docsettings"] = nil
end)

t.done()
