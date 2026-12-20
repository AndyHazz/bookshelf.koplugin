-- tests/_test_guide_viewer.lua
-- The guide viewer's reading logic, without its widgets: which links go
-- where, how a heading on another page is found in MuPDF's outline, the
-- site's previous/next order, and search across the pages.
--
-- Usage (from plugin root): lua tests/_test_guide_viewer.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local Base = {}
function Base:extend(o) o = o or {}; o.__index = o; return setmetatable(o, { __index = self }) end
function Base:new(o) o = o or {}; return setmetatable(o, { __index = self }) end
for _i, name in ipairs({ "ui/widget/button", "ui/widget/container/framecontainer", "ui/geometry",
    "ui/gesturerange", "ui/widget/horizontalgroup", "ui/widget/container/inputcontainer",
    "ui/widget/linewidget", "ui/size", "ui/uimanager", "ui/widget/verticalgroup", "ffi/blitbuffer" }) do
    package.loaded[name] = Base
end
package.loaded["device"] = { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end }, isTouchDevice = function() return false end, hasKeys = function() return false end, hasDPad = function() return false end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ffi/util"] = { template = function(s) return s end }

local store_calls = {}
package.loaded["lib/bookshelf_settings_store"] = {
    read = function() return nil end,
    save = function(k) store_calls[#store_calls + 1] = "save " .. k end,
    saveDeferred = function(k) store_calls[#store_calls + 1] = "deferred " .. k end,
    flush = function() store_calls[#store_calls + 1] = "flush" end,
    flushPending = function() store_calls[#store_calls + 1] = "flushPending" end,
}
Base.setDirty = function() end
Base.close = function() end

local V = dofile("lib/bookshelf_guide_viewer.lua")

t.test("a start page missing on disk falls back to home; none at all is not shown", function()
    local guide = { nav = {}, home = "index.html", pages = { ["a.html"] = {}, ["index.html"] = {} } }
    local opened = {}
    local v = V:new{ dir = "/nowhere", guide = guide, start = "a.html" }
    v._open = function(_self, f) opened[#opened + 1] = f; return f == "index.html" end
    v:init()
    eq(opened, { "a.html", "index.html" })
    eq(v.broken, nil)
    opened = {}
    v = V:new{ dir = "/nowhere", guide = guide, start = "a.html" }
    v._open = function(_self, f) opened[#opened + 1] = f; return false end
    v:init()
    eq(opened, { "a.html", "index.html" })
    eq(v.broken, true, "nothing to show")
end)

t.test("links: other pages, headings on them, and the web", function()
    eq({ V.parseLink("bsg:organise/hardcover.html#link-a-book") }, { "page", "organise/hardcover.html", "link-a-book" })
    eq({ V.parseLink("bsg:index.html") }, { "page", "index.html" })
    eq({ V.parseLink("https://hardcover.app/account/api") }, { "web", "https://hardcover.app/account/api" })
    eq(V.parseLink("bsg:../secret.html"), nil, "no way out of the guide")
    eq(V.parseLink("bsg:/etc/passwd"), nil)
    eq(V.parseLink("bsg:"), nil)
    eq(V.parseLink("javascript:alert(1)"), nil)
    eq(V.parseLink(nil), nil)
end)

t.test("a heading on another page is found in the outline by its title", function()
    local toc = {
        { id = "connect", title = "Connect", level = 1 },
        { id = "link-a-book", title = "Link a book", level = 1 },
        { id = "notes", title = "Notes", level = 2 },
        { id = "notes_1", title = "Notes", level = 2 },
    }
    local outline = {
        { title = "Hardcover", page = 1 }, { title = "Connect", page = 1 },
        { title = "Link a book", page = 2 }, { title = "Notes", page = 3 }, { title = " notes ", page = 4 },
    }
    eq(V.anchorPage(toc, outline, "link-a-book"), 2)
    eq(V.anchorPage(toc, outline, "notes"), 3, "the first of two same-named headings")
    eq(V.anchorPage(toc, outline, "notes_1"), 4, "the second, by its turn")
    eq(V.anchorPage(toc, outline, "missing"), nil)
    eq(V.anchorPage(nil, outline, "connect"), nil)
end)

t.test("previous and next follow the site's nav order, sections included", function()
    local nav = {
        { title = "Home", page = "index.html" },
        { title = "Get started", children = {
            { title = "Get started", page = "get-started/index.html" },
            { title = "Install", page = "get-started/install.html" },
        } },
        { title = "Reference", children = { { title = "Deep", children = { { title = "Menus", page = "reference/menus.html" } } } } },
    }
    eq(V._flatten(nav), { "index.html", "get-started/index.html", "get-started/install.html", "reference/menus.html" })
end)

t.test("search finds a phrase across pages, case aside, with the words round it", function()
    local dir = os.tmpname(); os.remove(dir)
    os.execute("mkdir -p '" .. dir .. "/pages/organise'")
    local function put(p, s) local f = io.open(dir .. "/pages/" .. p, "wb"); f:write(s); f:close() end
    put("index.html", "<h1>Home</h1><p>Your books, on a shelf.</p>")
    put("organise/hardcover.html", "<h1>Hardcover</h1><p>Get an <strong>API key</strong> at hardcover.app &amp; paste it.</p>")
    local v = setmetatable({ dir = dir, order = { "index.html", "organise/hardcover.html" }, guide = { pages = {
        ["index.html"] = { title = "Home" }, ["organise/hardcover.html"] = { title = "Hardcover" } } } }, { __index = V })
    local hits = v:search("api KEY")
    eq(#hits, 1)
    eq(hits[1].file, "organise/hardcover.html")
    eq(hits[1].title, "Hardcover")
    eq(hits[1].snippet:find("API key at hardcover.app & paste", 1, true) ~= nil, true, hits[1].snippet)
    eq(#v:search("shelf"), 1)
    eq(#v:search("   "), 0, "nothing for an empty search")
    eq(#v:search("<strong>"), 0, "markup is not text")
    os.execute("rm -rf '" .. dir .. "'")
end)

t.test("turning to a page does not rewrite the settings file; leaving flushes", function()
    local dir = os.tmpname(); os.remove(dir)
    os.execute("mkdir -p '" .. dir .. "/pages'")
    local f = io.open(dir .. "/pages/index.html", "wb"); f:write("<p>x</p>"); f:close()
    local v = setmetatable({ dir = dir, history = {}, order = { "index.html" },
        guide = { home = "index.html", pages = { ["index.html"] = { title = "Home" } } } }, { __index = V })
    v._build = function() end
    for i = #store_calls, 1, -1 do store_calls[i] = nil end
    eq(v:_open("index.html"), true)
    eq(v:_open("index.html"), true)
    for _i, c in ipairs(store_calls) do
        eq(c:find("^save ") == nil, true, "a full settings write per page: " .. c)
    end
    eq(store_calls[1], "deferred guide_last_page")
    for i = #store_calls, 1, -1 do store_calls[i] = nil end
    v:onCloseWidget()
    eq(store_calls[#store_calls], "flushPending", "the last page is written when the viewer goes")
    os.execute("rm -rf '" .. dir .. "'")
end)

-- ── The keys ────────────────────────────────────────────────────────────────
-- Without a touch screen the guide could only be scrolled: its menu, its
-- links and the way to the next page were taps alone.
local function keyed(screens)
    local got = {}
    local v = setmetatable({ got = got, screen = 1, _foot_btns = {
            { enabled = false, dimen = { x = 0, y = 9, w = 1, h = 1 } },
            { dimen = { x = 200, y = 9, w = 1, h = 1 }, callback = function() got[#got + 1] = "prev" end },
            { dimen = { x = 400, y = 9, w = 1, h = 1 }, callback = function() got[#got + 1] = "next" end } },
        title_bar = { left_button = { dimen = { x = 0, y = 0, w = 1, h = 1 } }, right_button = { dimen = { x = 500, y = 0, w = 1, h = 1 } } },
        body = { htmlbox_widget = { dimen = { x = 10, y = 20 } } } }, { __index = V })
    function v:_page() return self.screen end
    function v:_pageCount() return #screens end
    function v:_setPage(n) self.screen, self._key_at = n, nil end
    function v:_screenLinks()
        local out = {}
        for i, u in ipairs(screens[self.screen]) do out[i] = { link = { uri = u }, x = 1, y = i, w = 5, h = 5 } end
        return out
    end
    function v:_onLink(l) got[#got + 1] = l.uri end
    function v:_showMenu() got[#got + 1] = "menu" end
    return v
end

t.test("Down goes link by link, then a screen on, then to the footer; Press acts", function()
    local v = keyed({ { "a", "b" }, {}, { "c" } })
    v:onGuideDown(); v:onGuidePress()
    v:onGuideDown(); v:onGuidePress()
    eq(v.got, { "a", "b" })
    v:onGuideDown(); eq(v.screen, 2)        -- past the last link
    v:onGuideDown(); eq(v.screen, 3)        -- a screen with none
    v:onGuideDown(); v:onGuidePress()
    v:onGuideDown(); eq(v._key_at.zone, "foot")
    v:onGuideRight(); v:onGuidePress()      -- a greyed Back is no stop
    eq(v.got, { "a", "b", "c", "next" })
end)

t.test("Up goes back the same way, to the title bar and its menu", function()
    local v = keyed({ { "a", "b" }, { "c" } })
    v.screen = 2
    v:onGuideUp(); v:onGuidePress()
    v:onGuideUp(); eq(v.screen, 1)
    v:onGuideUp(); v:onGuidePress()         -- the last link of the screen before
    v:onGuideUp(); v:onGuideUp(); eq(v._key_at.zone, "top")
    v:onGuidePress()
    eq(v.got, { "c", "b", "menu" })
end)

t.test("a bar drawn mirrored (right to left) is walked as it looks", function()
    local v = keyed({ {} })
    v._foot_btns[2].dimen.x, v._foot_btns[3].dimen.x = 400, 0
    v._key_at = { zone = "foot", i = 1 }
    v:onGuideLeft(); v:onGuidePress()
    eq(v.got, { "next" })
end)

t.test("a link broken over two lines is one stop", function()
    local l = function(uri, y) return { link = { uri = uri }, x = 0, y = y, w = 9, h = 10 } end
    eq(#V.oneEach({ l("a", 0), l("a", 14), l("b", 14), l("a", 200) }), 3)
end)

t.done()
