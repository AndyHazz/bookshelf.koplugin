-- tests/_test_shelf_writes.lua
-- What ordinary shelf use writes to disk: page turns and the start menu.
--
-- A trace census on a PW5 (six minutes of page turns and start menu opens,
-- no setting changed) found LuaJIT's trace cache flushed about every four
-- actions, and ~800 of the traces compiled were KOReader's settings
-- serialisation (dump.lua and its sorted pairs). Each settings write runs
-- it: the start menu rewrote the whole settings file twice per open (its
-- crash marker, now a file: _test_module_breaker), and the shelf's place
-- (position.lua) was written about 3 s after nearly every pause in paging.
--
-- The place now waits up to NAV_FLUSH_DELAY from the first turn not yet
-- written (later turns do not push it back), is written at once at the
-- natural boundaries (a book opened, the shelf closed, a suspend, KOReader's
-- settings flush), and not at all when it is what the file already holds.
package.path = "./?.lua;./?/init.lua;" .. package.path

local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local src = io.open("lib/bookshelf_widget.lua"):read("*a")

local function bodyOf(sig, name)
    local body = src:match("\nfunction BookshelfWidget:" .. sig .. "\n(.-)\nend\n")
    assert(body, "could not find BookshelfWidget:" .. name .. " - renamed?")
    return body
end
local function num(name)
    return assert(tonumber(src:match("\nlocal " .. name .. " = ([%d.]+)\n")), name .. " moved")
end

local function compile(code, env, name)
    if _G.setfenv then
        local f = assert(_G.loadstring(code, name))
        _G.setfenv(f, env)
        return f
    end
    return assert(load(code, name, "t", env))
end

local PERSIST  = bodyOf("_persistNavState%(%)", "_persistNavState")
local SCHEDULE = bodyOf("_scheduleNavFlush%(delay%)", "_scheduleNavFlush")
local FLUSHNOW = bodyOf("_flushNavStateNow%(%)", "_flushNavStateNow")
local BUSY     = bodyOf("_inputBusyFor%(quiet%)", "_inputBusyFor")
local NAV_FLUSH_DELAY      = num("NAV_FLUSH_DELAY")
local NAV_PREF_FLUSH_DELAY = num("NAV_PREF_FLUSH_DELAY")
local BACKGROUND_QUIET_S   = num("BACKGROUND_QUIET_S")

-- A shelf with the real nav-state methods, a fake clock and a UIManager
-- that runs scheduled tasks as the clock passes them.
local function rig()
    local now = 0
    local tasks = {}
    local writes = {}
    local UIManager = {
        scheduleIn = function(_um, d, fn) tasks[#tasks + 1] = { at = now + d, fn = fn } end,
        unschedule = function(_um, fn)
            for i = #tasks, 1, -1 do if tasks[i].fn == fn then table.remove(tasks, i) end end
        end,
    }
    local Settings = {
        saveDeferred = function() end,
        flushPending = function() writes[#writes + 1] = now end,
    }
    local env = {
        UIManager = UIManager, BookshelfSettings = Settings,
        NAV_FLUSH_DELAY = NAV_FLUSH_DELAY, NAV_PREF_FLUSH_DELAY = NAV_PREF_FLUSH_DELAY,
        BACKGROUND_QUIET_S = BACKGROUND_QUIET_S,
        _gettime = function() return now end,
        math = math, table = table, tostring = tostring, ipairs = ipairs,
    }
    local function method(args, body, name)
        return compile("return function(" .. args .. ")\n" .. body .. "\nend", env, name)()
    end
    local s = { chip = "home", _cursor = 1, page = 1 }
    s._persistNavState  = method("self", PERSIST, "_persistNavState")
    s._scheduleNavFlush = method("self, delay", SCHEDULE, "_scheduleNavFlush")
    s._flushNavStateNow = method("self", FLUSHNOW, "_flushNavStateNow")
    s._inputBusyFor     = method("self, quiet", BUSY, "_inputBusyFor")
    s._serializeDrillPath = function() return {} end
    local r = { shelf = s, writes = writes }
    -- advance(to): the clock to `to`, running every task that falls due.
    function r.advance(to)
        while true do
            local first
            for i, tk in ipairs(tasks) do
                if tk.at <= to and (not first or tk.at < tasks[first].at) then first = i end
            end
            if not first then break end
            local tk = table.remove(tasks, first)
            now = tk.at
            tk.fn()
        end
        now = to
    end
    -- turn(): a swipe (the input) and the page it lands on.
    function r.turn(dir)
        s._last_input_at = now
        s._cursor = s._cursor + 8 * (dir or 1)
        s.page = s.page + (dir or 1)
        s:_persistNavState()
    end
    return r
end

t.test("paging every 4 s for a minute writes the place at most twice", function()
    -- Before: 3 s after each turn, with the reader quiet 1.5 s by then, so
    -- every pause wrote (15 writes here).
    local r = rig()
    for i = 0, 14 do r.advance(i * 4); r.turn() end
    r.advance(60)
    assert(#r.writes <= 2, "writes in a minute of paging: " .. #r.writes)
    assert(#r.writes >= 1, "the place was never written while paging")
end)

t.test("the place is written within NAV_FLUSH_DELAY of the first turn not yet written", function()
    local r = rig()
    r.turn()
    r.advance(NAV_FLUSH_DELAY - 1); r.turn()           -- does not push it back
    r.advance(NAV_FLUSH_DELAY + BACKGROUND_QUIET_S + 0.1)
    eq(#r.writes, 1)
    assert(r.writes[1] <= NAV_FLUSH_DELAY + BACKGROUND_QUIET_S, "written at " .. r.writes[1])
    -- ...and the next turn starts a new wait.
    r.turn()
    r.advance(NAV_FLUSH_DELAY * 2 + BACKGROUND_QUIET_S + 1)
    eq(#r.writes, 2)
end)

t.test("not while the reader is swiping: the write waits for a quiet moment", function()
    local r = rig()
    r.turn()
    r.advance(NAV_FLUSH_DELAY - 0.5); r.turn()         -- an input just before it falls due
    r.advance(NAV_FLUSH_DELAY + 0.5)
    eq(#r.writes, 0, "written half a second after a swipe")
    r.advance(NAV_FLUSH_DELAY + BACKGROUND_QUIET_S)
    eq(#r.writes, 1)
end)

t.test("a boundary (book opened, close, suspend) writes at once and drops the wait", function()
    local r = rig()
    r.turn()
    r.advance(2)
    r.shelf:_flushNavStateNow()
    eq(#r.writes, 1)
    r.advance(NAV_FLUSH_DELAY * 3)
    eq(#r.writes, 1, "the timer wrote again after the boundary")
    r.shelf:_flushNavStateNow()
    eq(#r.writes, 1, "a boundary with nothing new wrote")
end)

t.test("a setting changed by gesture (a pinch) is still written a few seconds after", function()
    local r = rig()
    r.turn()                                             -- a wait of NAV_FLUSH_DELAY running
    r.advance(1)
    r.shelf._nav_dirty = true
    r.shelf:_scheduleNavFlush(NAV_PREF_FLUSH_DELAY)
    r.advance(1 + NAV_PREF_FLUSH_DELAY + 0.1)
    eq(#r.writes, 1, "the pinch waited for the paging timer")
end)

t.test("no page change, no write", function()
    local r = rig()
    r.shelf:_persistNavState()                           -- the place at start
    r.advance(NAV_FLUSH_DELAY * 2)
    eq(#r.writes, 1)
    for _i = 1, 5 do r.shelf:_persistNavState() end      -- rebuilds on the same page
    r.advance(NAV_FLUSH_DELAY * 4)
    eq(#r.writes, 1, "rebuilds on the same page wrote the place")
end)

t.test("opening a book writes the place (main.lua onShowingReader)", function()
    local main = io.open("main.lua"):read("*a")
    local body = assert(main:match("\nfunction Bookshelf:onShowingReader%(%)\n(.-)\nend\n"), "onShowingReader moved")
    assert(body:find("_flushNavStateNow", 1, true), "the place waits for the timer, which fires in the book")
end)

t.test("the paging save schedules the shelf's own timer, not one per turn", function()
    assert(PERSIST:find("self:_scheduleNavFlush()", 1, true), "paging no longer schedules its write")
    -- A waiting write is left alone when no delay is asked for.
    assert(SCHEDULE:find("if not delay then return end", 1, true), "every turn pushes the write back again")
end)

t.done()
