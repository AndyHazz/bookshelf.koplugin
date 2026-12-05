-- tests/_test_go_home_reader_route.lua
-- main.lua: Bookshelf:onBookshelfGoHome from inside a book.
--
-- Go home resets a drill quietly (_drillBackTo(0, true)), so no refresh is
-- queued onto the book page still on top. The parked and showing routes then
-- rebuild through _rebuildRefreshBelowHero. The reader route (_safeShow) did
-- not: its show only swaps rows and the hero into the tree it finds, so the
-- old breadcrumb stayed painted over the top-level shelf (hot parking), and
-- the reset was never persisted, so a real close re-created the shelf from
-- the saved drill and Go home came back still drilled (no hot parking).
-- Rig-verified both ways on a series drill, against 6.7.0 as the control.
--
-- Usage (from plugin root): lua tests/_test_go_home_reader_route.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local H = dofile("tests/_helpers.lua")
local t = H.runner()
local eq = H.eq

local src  = io.open("main.lua"):read("*a")
local body = src:match("\nfunction Bookshelf:onBookshelfGoHome%(%)\n(.-)\nend\n")
assert(body, "could not find Bookshelf:onBookshelfGoHome() in main.lua - renamed?")

local function compile(code, env)  -- LuaJIT 5.1 and Lua 5.4 disagree here
    if _G.setfenv then
        local f = assert(_G.loadstring(code, "onBookshelfGoHome"))
        _G.setfenv(f, env)
        return f
    end
    return assert(load(code, "onBookshelfGoHome", "t", env))
end

-- opts.drilled: a drill is open; opts.chip / opts.root: the shelf on screen
-- and its top-level shelf; opts.parked: hot parking holds the book;
-- opts.reading: a book is open on top.
local function goHome(opts)
    local log = {}
    local w = {
        chip = opts.chip or "series",
        _drilldown_path = opts.drilled and { { kind = "series" } } or {},
        _cursor = 3,
        _tree_fresh = nil,
    }
    function w:_drillBackTo(depth, quiet)
        while #self._drilldown_path > depth do table.remove(self._drilldown_path) end
        log[#log + 1] = "drillBackTo:" .. tostring(quiet)
    end
    function w:_syncPageFromCursor() end
    function w:_rebuild()
        log[#log + 1] = "rebuild(depth=" .. #self._drilldown_path .. ",chip=" .. tostring(self.chip) .. ")"
        self._tree_fresh = true          -- as the real _rebuild ends
    end
    function w:_rebuildRefreshBelowHero() log[#log + 1] = "band" end
    local env = {
        _live_widget = w,
        pcall = pcall, pairs = pairs, ipairs = ipairs, type = type, tostring = tostring,
        UIManager = { setDirty = function() log[#log + 1] = "setDirty" end },
        require = function(name)
            if name == "lib/bookshelf_tab_model" then
                return { rootOf = function(c) return opts.root or c end }
            end
            if name == "lib/bookshelf_reader_park" then
                return { isParked = function() return opts.parked and true or false end }
            end
            if name == "lib/bookshelf_widget" then return {} end
            error("unexpected require in onBookshelfGoHome: " .. tostring(name))
        end,
    }
    local self = {
        ui = { document = opts.reading and { file = "/books/a.epub" } or nil },
        _isShowing = function() return true end,
        _safeShow = function()
            log[#log + 1] = "safeShow(fresh=" .. tostring(w._tree_fresh) .. ")"
        end,
    }
    compile("local self = ...\n" .. body, env)(self)
    return log, w
end

t.test("from a book inside a drill: the shelf is rebuilt at the top level before the show", function()
    local log, w = goHome{ reading = true, drilled = true }
    eq(#w._drilldown_path, 0)
    eq(table.concat(log, " "), "drillBackTo:true rebuild(depth=0,chip=series) safeShow(fresh=nil)",
        "the show found the drilled tree (breadcrumb painted, reset not saved)")
end)

t.test("from a book on a sub-shelf: rebuilt on the top-level shelf", function()
    local log = goHome{ reading = true, chip = "inner", root = "grp" }
    eq(table.concat(log, " "), "rebuild(depth=0,chip=grp) safeShow(fresh=nil)")
end)

t.test("from a book with nothing to reset: no rebuild, the show refreshes as usual", function()
    local log = goHome{ reading = true }
    eq(table.concat(log, " "), "safeShow(fresh=nil)")
end)

t.test("no route queues a plain refresh, and parked still flashes below the hero once", function()
    local log = goHome{ reading = true, drilled = true, parked = true }
    eq(table.concat(log, " "), "drillBackTo:true band")
    for _i, args in ipairs({ { reading = true, drilled = true }, { reading = true, chip = "inner", root = "grp" } }) do
        for _j, e in ipairs((goHome(args))) do
            assert(e ~= "setDirty", "a refresh queued while the book is still on top")
        end
    end
end)

t.done()
