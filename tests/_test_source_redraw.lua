-- tests/_test_source_redraw.lua
-- A registered source that fetched more (sourceChanged) rebuilds the shelf
-- showing it, and refreshes it only when the page shows something else. A
-- fetch that brought back what was drawn already (MangaDex, once a title
-- opened for the first time has its details) refreshed the whole screen for
-- nothing, and on a colour panel that quiet refresh redrew the colours a
-- Ghostbusters flash had just laid down lighter (maintainer, Kobo Libra
-- Colour). Driven against the real method bodies.
-- Run from the plugin root: lua tests/_test_source_redraw.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local src = io.open("lib/bookshelf_widget.lua"):read("*a")

local function compile(code, env, chunkname)
    if _G.setfenv then
        local f = assert(_G.loadstring(code, chunkname))
        _G.setfenv(f, env)
        return f
    end
    return assert(load(code, chunkname, "t", env))
end

local dirty = {}
local invalidated = 0
local env = setmetatable({
    UIManager = { setDirty = function(_s, w, mode) dirty[#dirty + 1] = { w = w, mode = mode } end,
                  _window_stack = {} },
    Geom = { new = function(_g, o) return o end },
    require = function(name)
        if name == "lib/bookshelf_underlay" then
            return { invalidate = function() invalidated = invalidated + 1 end }
        end
        return require(name)
    end,
}, { __index = _G })
-- The local the page signature reads, lifted from the file as it is.
local scalar_src = src:match("\n(local function scalarSig%(r%)\n.-\nend)\n")
assert(scalar_src, "scalarSig moved")
env.scalarSig = compile(scalar_src .. "\nreturn scalarSig", env, "scalarSig")()

local function methodOf(name)
    local args, body = src:match("\nfunction BookshelfWidget:" .. name .. "%(([^)]*)%)\n(.-)\nend\n")
    assert(body, "could not find BookshelfWidget:" .. name)
    local params = (args ~= "" and ("self, " .. args) or "self")
    return compile("return function(" .. params .. ")\n" .. body .. "\nend", env, name)()
end

local W = { _redrawForSource = methodOf("_redrawForSource"), _pageDrawSig = methodOf("_pageDrawSig"),
            _holdBackgroundUpdate = methodOf("_holdBackgroundUpdate") }
-- The window stack: the shelf on top unless a test puts something over it.
local function onTop(s, ...)
    local stack = { { widget = s } }
    for _i, wd in ipairs({ ... }) do stack[#stack + 1] = { widget = wd } end
    env.UIManager._window_stack = stack
end

-- A shelf whose rebuild puts `next_page` on screen.
local function shelf(page, next_page)
    local s = { _page_items = page, _total_items = #page, _cursor = 1, rebuilt = 0,
                _spine_fetch_cache = { at = 99 }, _spine_fetch_others = { { at = 99 } } }
    for k, f in pairs(W) do s[k] = f end
    s._rebuild = function(self)
        self.rebuilt = self.rebuilt + 1
        if next_page then self._page_items = next_page(self._page_items) end
    end
    onTop(s)
    return s
end
local function vol(n, o)
    local r = { filepath = "md://v" .. n, title = "Vol. " .. n, downloaded = false }
    for k, v in pairs(o or {}) do r[k] = v end
    return r
end
local function copyPage(p)
    local out = {}
    for i, it in ipairs(p) do
        local c = {}
        for k, v in pairs(it) do c[k] = v end
        out[i] = c
    end
    return out
end

-- What a page that shows the same asks for: painted, refreshed nowhere.
local function paintedOnly(d, s)
    eq(d.w, s, "the rebuilt page is not painted, so it takes no taps")
    assert(type(d.mode) == "function", "a refresh of its own: " .. tostring(d.mode))
    local mode, region = d.mode()
    eq(mode, "ui")
    assert(region and region.w == 0 and region.h == 0, "the refresh has an area")
    eq(region.x, 0, "away from the origin it could widen a refresh it meets")
    eq(region.y, 0)
end

t.test("the same records come back: rebuilt and painted, not refreshed", function()
    dirty = {}
    local s = shelf({ vol(1), vol(2) }, copyPage)
    s:_redrawForSource()
    eq(s.rebuilt, 1)
    eq(#dirty, 1)
    paintedOnly(dirty[1], s)
    eq(s._spine_fetch_cache.at, 0, "the list kept for 30 s was not expired")
    eq(s._spine_fetch_others[1].at, 0)
end)

t.test("a record drawn differently: refreshed", function()
    dirty = {}
    local s = shelf({ vol(1), vol(2) }, function(p)
        local q = copyPage(p); q[2].downloaded = true; return q
    end)
    s:_redrawForSource()
    eq(#dirty, 1); eq(dirty[1].mode, "ui")
end)

t.test("a book inside a box or a run that changed: refreshed", function()
    dirty = {}
    local box = { _series_box = true, series_name = "X", books = { vol(1), vol(2) } }
    local s = shelf({ box }, function()
        return { { _series_box = true, series_name = "X", books = { vol(1), vol(2, { downloaded = true }) } } }
    end)
    s:_redrawForSource()
    eq(#dirty, 1, "a box's book changed and the page kept the old picture")
end)

t.test("more books arrived (the footer's count): refreshed", function()
    dirty = {}
    local s = shelf({ vol(1) }, copyPage)
    s._rebuild = function(self) self._total_items = 5 end
    s:_redrawForSource()
    eq(#dirty, 1)
end)

t.test("a card that reads its own data, or modules in the top panel: always refreshed", function()
    dirty = {}
    local s = shelf({ vol(1), { shelf_module = { id = "sm_1", module = "md_continue" } } }, copyPage)
    s:_redrawForSource()
    eq(#dirty, 1, "a module card's data may have changed")
    dirty = {}
    s = shelf({ vol(1), { shelf_module = { id = "sm_2", module = "ornament", ornament = "x.png" } } }, copyPage)
    s:_redrawForSource()
    eq(#dirty, 1)
    paintedOnly(dirty[1], s)   -- an ornament is a picture, not data
    dirty = {}
    s = shelf({ vol(1) }, copyPage)
    s._hero_mode = "micro"
    s:_redrawForSource()
    eq(#dirty, 1, "the top panel's modules read the source too")
end)

t.test("the top panel's book changed: refreshed", function()
    dirty = {}
    local s = shelf({ vol(1) }, copyPage)
    s._preview_book = vol(9)
    s._rebuild = function(self) self._preview_book = vol(9, { status = "reading" }) end
    s:_redrawForSource()
    eq(#dirty, 1)
end)

t.test("the source handler goes through it", function()
    local handler = src:match("self%._on_source_changed = function%(id%)(.-)\n    end\n")
    assert(handler and handler:find("self:_redrawForSource()", 1, true), "sourceChanged redraws another way")
    assert(not handler:find('UIManager:setDirty(self, "ui")', 1, true), "the unconditional refresh is back")
end)

-- A chapter a MangaDex queue brought in lands here with the shelf under the
-- book being read: each one refreshed the whole screen through the page, a
-- flash on a colour panel (maintainer, Kobo Libra Colour).
t.test("under a book: no refresh, no rebuild, caught up when the book closes", function()
    dirty = {}
    local s = shelf({ vol(1) }, function(p) local q = copyPage(p); q[1].downloaded = true; return q end)
    onTop(s, { name = "ReaderUI" })
    s:_redrawForSource()
    eq(#dirty, 0, "refreshed through the book")
    eq(s.rebuilt, 0)
    eq(s._metadata_dirty_force_full_refresh, true)
    eq(s._spine_fetch_cache.at, 0, "the kept list was not expired, so the catch-up reads the old one")
end)

t.test("under another full-screen window: rebuilt unseen, no refresh", function()
    dirty = {}; invalidated = 0
    local s = shelf({ vol(1) }, function(p) local q = copyPage(p); q[1].downloaded = true; return q end)
    onTop(s, { name = "file browser", covers_fullscreen = true }, { toast = true })
    s:_redrawForSource()
    eq(#dirty, 0, "refreshed through the window")
    eq(s.rebuilt, 1)
    eq(invalidated, 1)
end)

t.test("a toast over the shelf: refreshed as before", function()
    dirty = {}
    local s = shelf({ vol(1) }, function(p) local q = copyPage(p); q[1].downloaded = true; return q end)
    onTop(s, { toast = true })
    s:_redrawForSource()
    eq(#dirty, 1); eq(dirty[1].mode, "ui")
end)

-- A shelf of shelves: a tile's covers and count are what the source changes
-- (PR 659), and none of them is a plain field of its record.
local function tile(covers, members, o)
    local r = { kind = "folder", label = "Komga", subshelf_id = "kom",
                cover_fps = covers, member_fps = members }
    for k, v in pairs(o or {}) do r[k] = v end
    return r
end

t.test("a sub-shelf tile whose covers changed: refreshed", function()
    dirty = {}
    local s = shelf({ tile({}) }, function() return { tile({ "/a.epub" }) } end)
    s:_redrawForSource()
    eq(#dirty, 1); eq(dirty[1].mode, "ui", "the new covers never reached the screen")
end)

t.test("a sub-shelf tile whose count changed: refreshed", function()
    dirty = {}
    local s = shelf({ tile({ "/a.epub" }, { "/a.epub" }) },
        function() return { tile({ "/a.epub" }, { "/a.epub", "/b.epub" }) } end)
    s:_redrawForSource()
    eq(#dirty, 1); eq(dirty[1].mode, "ui", "the new count never reached the screen")
end)

t.test("a sub-shelf tile that came back the same: painted, not refreshed", function()
    dirty = {}
    local s = shelf({ tile({ "/a.epub" }, { "/a.epub" }) },
        function() return { tile({ "/a.epub" }, { "/a.epub" }) } end)
    s:_redrawForSource()
    eq(#dirty, 1); paintedOnly(dirty[1], s)
    -- The count badge off: a tile carries no count.
    dirty = {}
    s = shelf({ tile({ "/a.epub" }) }, function() return { tile({ "/a.epub" }) } end)
    s:_redrawForSource()
    eq(#dirty, 1); paintedOnly(dirty[1], s)
end)

t.done()
