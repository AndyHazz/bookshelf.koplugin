-- A shelf of shelves asked every shelf inside it for its books on every
-- build. _subShelfMemo keeps each answer while the repository has dropped no
-- cache (Repo.cacheEpoch), no shelf has been saved (TabModel.generation)
-- and the sources behind the tile have not changed (Sources.revision).
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local src = dofile("tests/_widget_source.lua")
local function method(sig)
    local body = src:match("\nfunction BookshelfWidget:" .. sig .. "\n(.-)\nend\n")
    return assert(body, "could not find BookshelfWidget:" .. sig .. " - renamed?")
end

local epoch, tabgen = 1, 1
local Sources = dofile("lib/bookshelf_sources.lua")
local tabs = {}
local env = setmetatable({
    Repo = { cacheEpoch = function() return epoch end },
    require = function(name)
        if name == "lib/bookshelf_sources" then return Sources end
        assert(name == "lib/bookshelf_tab_model", "unexpected require " .. name)
        return {
            generation = function() return tabgen end,
            isShelves = function(tab) return tab.source and tab.source.kind == "shelves" end,
            load = function() return tabs end,
            descendantIds = function(id) assert(id == "parent"); return { leaf = true } end,
        }
    end,
}, { __index = _G })
local function compile(args, body, name)
    local code = "local self, " .. args .. " = ...\n" .. body
    if _G.setfenv then
        local f = assert(_G.loadstring(code, name)); _G.setfenv(f, env); return f
    end
    return assert(load(code, name, "t", env))
end
local memo = compile("slot, tab, compute", method("_subShelfMemo%(slot, tab, compute%)"), "_subShelfMemo")

local function widget()
    local w = { calls = 0 }
    w._subShelfMemo = memo
    return w
end
local function counted(w, value)
    return function() w.calls = w.calls + 1; return value end
end

t.test("the same shelf and slot is worked out once", function()
    local w = widget()
    local list = { "/a", "/b" }
    local a = w:_subShelfMemo("members", { id = "x" }, counted(w, list))
    local b = w:_subShelfMemo("members", { id = "x" }, counted(w, { "/other" }))
    eq(w.calls, 1); assert(a == list and b == list, "the kept list is handed back")
end)

t.test("another shelf, or another slot, is its own answer", function()
    local w = widget()
    w:_subShelfMemo("members", { id = "x" }, counted(w, {}))
    w:_subShelfMemo("members", { id = "y" }, counted(w, {}))
    w:_subShelfMemo("covers4", { id = "x" }, counted(w, {}))
    eq(w.calls, 3)
end)

t.test("an empty list is an answer too, and is kept", function()
    local w = widget()
    w:_subShelfMemo("members", { id = "x" }, counted(w, {}))
    w:_subShelfMemo("members", { id = "x" }, counted(w, {}))
    eq(w.calls, 1)
end)

t.test("the repository dropping a cache asks again", function()
    local w = widget()
    w:_subShelfMemo("members", { id = "x" }, counted(w, { "/a" }))
    epoch = epoch + 1
    local again = w:_subShelfMemo("members", { id = "x" }, counted(w, { "/a", "/new" }))
    eq(w.calls, 2); eq(#again, 2, "the new list, not the kept one")
end)

t.test("a shelf being saved asks again", function()
    local w = widget()
    w:_subShelfMemo("members", { id = "x" }, counted(w, { "/a" }))
    tabgen = tabgen + 1
    w:_subShelfMemo("members", { id = "x" }, counted(w, { "/a" }))
    eq(w.calls, 2)
end)

t.test("an answer worked out while the epoch moved is not kept under the old one", function()
    local w = widget()
    w:_subShelfMemo("members", { id = "x" }, function()
        w.calls = w.calls + 1
        epoch = epoch + 1          -- the walk found new files part-way
        return { "/a" }
    end)
    w:_subShelfMemo("members", { id = "x" }, counted(w, { "/a", "/b" }))
    eq(w.calls, 2, "asked again under the new epoch")
end)

t.test("the tile's count and its covers both go through it", function()
    assert(method("_subShelfMemberFps%(tab%)"):find('self:_subShelfMemo("members", tab', 1, true))
    assert(method("_subShelfCoverFps%(tab, n, depth%)"):find('self:_subShelfMemo("covers" .. tostring(n), tab', 1, true))
end)

t.test("a source change refreshes its covers and parent count but leaves other tiles alone", function()
    local w = widget()
    local spec = { available = function() return true end, label = function() return "Demo" end,
                   list = function() return {} end }
    assert(Sources.register("demo", spec))
    assert(Sources.register("other", spec))
    local leaf = { id = "leaf", source = { kind = "demo" } }
    local parent = { id = "parent", source = { kind = "shelves" } }
    local native = { id = "genres", source = { kind = "genres" } }
    local other = { id = "other", source = { kind = "other" } }
    tabs = { parent, leaf, native, other }
    local function read(tab, slot)
        return w:_subShelfMemo(slot, tab, counted(w, {}))
    end
    local covers, members = read(leaf, "covers4"), read(parent, "members")
    local genres, unrelated = read(native, "members"), read(other, "covers4")
    Sources.changed("demo")
    assert(read(leaf, "covers4") ~= covers and read(parent, "members") ~= members)
    assert(read(native, "members") == genres and read(other, "covers4") == unrelated)
    eq(w.calls, 6)
    Sources.changed(nil)
    assert(read(other, "covers4") ~= unrelated and read(native, "members") == genres)
end)

t.test("a source that registers after the tile was first drawn still refreshes it", function()
    -- A plugin that loads after Bookshelf: the tile asked while its source
    -- was unknown, got nothing, and that answer was tied to no source.
    local w = widget()
    local leaf = { id = "late", source = { kind = "latecomer" } }
    tabs = { leaf }
    local function read() return w:_subShelfMemo("covers4", leaf, counted(w, {})) end
    local before = read()
    assert(read() == before, "kept until something changes")
    assert(Sources.register("latecomer", { available = function() return true end,
        label = function() return "Late" end, list = function() return {} end }))
    Sources.changed("latecomer")
    assert(read() ~= before, "the answer from before it registered was kept")
end)

t.done()
