-- tests/_test_page_ahead_fields_nojit.lua
-- The page built ahead swaps the shelf's own fields out and back
-- (_takeFields / _putFields in lib/bookshelf_widget.lua) several times a
-- step. The shelf has some 80 fields of every type, and under the JIT
-- each copy loop grew a side trace per change of value type: about 600
-- traces in six minutes of paging on a PW5, enough to keep LuaJIT at its
-- 1000-trace limit, where it throws all compiled code away (a flush inside a
-- turn cost 100-150 ms). Both helpers are kept out of the JIT; this holds
-- that, and that the swap still puts the shelf back exactly.
--
-- The trace count runs under LuaJIT only (the luajit file loop); under
-- lua5.4 that test is skipped and the rest run.
package.path = "./?.lua;./?/init.lua;" .. package.path

local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local src = io.open("lib/bookshelf_widget.lua"):read("*a")

-- The two helpers and the block that turns the JIT off for them, as written.
local BLOCK = src:match("\n(local function _takeFields%(self%).-\nlocal function _putFields%(self, t%).-\ndo\n.-\nend)\n")
assert(BLOCK, "_takeFields/_putFields or their JIT block moved")
-- The helpers alone, without that block: the build as it was.
local HELPERS = assert(BLOCK:match("^(.-\nend\nlocal function _putFields.-\nend)\n"))

local function load_(code, name)
    local f = assert((loadstring or load)(code .. "\nreturn _takeFields, _putFields", name))
    return f()
end

-- A shelf-like table: fields of every type (400, to make the JIT trace), children in the
-- array part as a container has.
local function shelfLike()
    local vals = { 1, "s", true, {}, function() end, 2.5, false }
    local w = {}
    for i = 1, 400 do w["f" .. i] = vals[(i * 7) % #vals + 1] end
    for i = 1, 5 do w[i] = {} end
    return w, vals
end

-- Traces started inside take/put over `reps` page-ahead-like swaps.
local function tracesIn(take, put, reps)
    local jit = package.loaded.jit
    local started = 0
    local function hook(what, _tr, func)
        if what == "start" and (func == take or func == put) then started = started + 1 end
    end
    jit.flush()
    jit.attach(hook, "trace")
    local w, vals = shelfLike()
    for rep = 1, reps do
        local real = take(w)
        w["tmp" .. (rep % 7)] = rep          -- the build adds fields...
        w.f3 = vals[rep % 7 + 1]             -- ...and changes others
        local sim = take(w)
        put(w, real)
        put(w, sim)
        put(w, real)
    end
    jit.attach(hook)
    return started
end

t.test("the helpers are turned off for the JIT, both of them", function()
    assert(BLOCK:find("jit.off(_takeFields)", 1, true), "_takeFields is compiled again")
    assert(BLOCK:find("jit.off(_putFields)", 1, true), "_putFields is compiled again")
    -- Through package.loaded: a bare `jit` is a global the stray-globals
    -- sweep rejects, and is nil under lua5.4 where the suite also runs.
    assert(BLOCK:find("package.loaded.jit", 1, true), "reads jit some other way")
end)

t.test("no trace starts in the helpers (LuaJIT only)", function()
    local jit = package.loaded.jit
    if not (jit and jit.attach and jit.status and jit.status()) then
        return t.skip("needs LuaJIT with the JIT on")
    end
    -- Without the block, the loops do trace: the count below means something.
    local take0, put0 = load_(HELPERS, "helpers_jit")
    local before = tracesIn(take0, put0, 1500)
    assert(before > 0, "the helpers never traced even with the JIT on; the check below proves nothing")
    local take1, put1 = load_(BLOCK, "helpers_nojit")
    eq(tracesIn(take1, put1, 1500), 0, "traces started in the helpers")
end)

t.test("the swap puts the shelf back exactly: changed fields restored, added ones cleared", function()
    local take, put = load_(BLOCK, "helpers")
    local w = shelfLike()
    local child, fn = w[1], w.f5
    local before = {}
    for k, v in pairs(w) do before[k] = v end
    local real = take(w)
    w.f1, w.added, w[6], w[1] = "changed", true, "child", nil
    local sim = take(w)
    put(w, real)
    for k, v in pairs(before) do eq(w[k], v, "field " .. tostring(k)) end
    for k in pairs(w) do assert(before[k] ~= nil, "a field the build added stayed: " .. tostring(k)) end
    assert(w[1] == child and w.f5 == fn, "not the same values")
    -- And the build's own state back again, for its next step.
    put(w, sim)
    eq(w.f1, "changed"); eq(w.added, true); eq(w[6], "child"); eq(w[1], nil)
end)

t.done()
