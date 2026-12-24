-- tests/_test_dpad_tiles.lua
-- The keys' cursor on the shelf's tiles that are not books: a series box and
-- the "+ Add shelf" button showed no cursor at all, the hold keys did nothing
-- on a series of a Series shelf (its record has no kind) or on a catalogue's
-- folder, and in a right-to-left UI Left and Right went the wrong way.
--
-- Usage (from plugin root): lua tests/_test_dpad_tiles.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local src = io.open("lib/bookshelf_widget.lua"):read("*a")
local BW = {}
local mirrored = false
package.loaded["ui/bidi"] = { mirroredUILayout = function() return mirrored end }

-- chunk(from, to): the source between two markers, run with BookshelfWidget.
local function chunk(from, to, env)
    local a = assert(src:find(from, 1, true), "not found: " .. from)
    local b = assert(src:find(to, a, true), "not found: " .. to)
    local code = "local BookshelfWidget = ...\n" .. src:sub(a, b - 1)
    env = setmetatable(env or {}, { __index = _G })
    local f
    if _G.setfenv then f = assert(_G.loadstring(code)); _G.setfenv(f, env)
    else f = assert(load(code, "chunk", "t", env)) end
    f(BW)
end

chunk("local function keyCellId(item)", "-- _keyOrnIndex() -> the piece")
chunk("function BookshelfWidget:onBSKbHold()", "\n-- _setActiveChip(key)")
chunk("function BookshelfWidget:_selectedFilepath()", "\n-- _liftShown()")

local function shelf(items, idx)
    local s = setmetatable({ _focus_zone = "grid", _page_items = items, _cursor_idx = idx, opened = {} }, { __index = BW })
    function s:_keyOrnIndex() return nil end
    function s:_keyOrnWidget() return nil end
    function s:_cursorModule() return nil end
    function s:_keyTargetHold() return false end
    function s:_keyTargetRect() return nil end
    function s:_keyTargetRepaint() end
    function s:_clearDpadFocus() self._focus_zone = nil end
    function s:_openGroupMenu(_g, kind) self.opened[#self.opened + 1] = kind end
    function s:_openOpdsNavMenu() self.opened[#self.opened + 1] = "opds" end
    function s:_holdBook() self.opened[#self.opened + 1] = "book" end
    return s
end

t.test("a box and the add button know when the cursor is on them", function()
    local s = shelf({ { series_name = "Oz", books = {} }, { series_name = "Emma", books = {} }, { kind = "folder", add_subshelf = true } }, 1)
    local oz, emma, add = {}, {}, {}
    s:_noteKeyCell(s._page_items[1], oz)
    s:_noteKeyCell(s._page_items[2], emma)
    s:_noteKeyCell(s._page_items[3], add)
    eq({ oz.key_focus(), emma.key_focus(), add.key_focus() }, { true, false, false })
    s._cursor_idx = 3
    eq({ oz.key_focus(), emma.key_focus(), add.key_focus() }, { false, false, true })
    s._focus_zone = "footer"
    eq(add.key_focus(), false)
    -- A page kept and shown again brings other records of the same things.
    s._focus_zone, s._cursor_idx = "grid", 1
    s._page_items = { { series_name = "Oz", books = {} } }
    eq(oz.key_focus(), true)
end)

t.test("the top panel's book keeps no ring while the cursor is on the add button", function()
    local s = shelf({ { kind = "folder", add_subshelf = true } }, 1)
    s._preview_book = { filepath = "/b" }
    eq(s:_selectedFilepath(), nil)
    s._cursor_idx = nil
    eq(s:_selectedFilepath(), "/b")
end)

t.test("the hold keys open a tile's menu whatever its record carries", function()
    for _i, c in ipairs({
        { { series_name = "Oz", books = {} }, "series" },
        { { series_name = "Oz", first_book = {} }, "series" },
        { { kind = "genre", books = {} }, "genre" },
        { { kind = "author", first_book = {} }, "author" },
        { { kind = "folder" }, "folder" },
        { { kind = "opds_nav", filepath = "OPDS://x" }, "opds" },
        { { is_opds_nav = true, filepath = "OPDS://x" }, "opds" },
        { { filepath = "/b" }, "book" },
    }) do
        local s = shelf({ c[1] }, 1)
        s:onBSKbHold()
        eq(s.opened, { c[2] })
    end
end)

t.test("right to left, Left and Right trade places where the bar or shelf is mirrored", function()
    local went = {}
    for _i, n in ipairs({ "Up", "Down", "Left", "Right" }) do
        BW["onBSFocus" .. n] = function() went[#went + 1] = n; return true end
    end
    chunk("local _bs_left, _bs_right =", "\nfunction BookshelfWidget:onBSKbPress()")
    local s = shelf({ { filepath = "/b" } }, 1)
    local function press(zone, n) s._focus_zone = zone; went = {}; s["onBSFocus" .. n](s); return went[1] end
    eq({ press("grid", "Left"), press("footer", "Right") }, { "Left", "Right" })
    mirrored = true
    eq({ press("grid", "Left"), press("grid", "Right"), press("footer", "Left"), press("selection_overlay", "Left") },
        { "Right", "Left", "Right", "Right" })
    eq({ press("chips", "Left"), press("hero", "Right"), press("grid", "Up") }, { "Left", "Right", "Up" })
    mirrored = false
end)

t.test("the tiles register themselves and draw the cursor", function()
    local box = io.open("lib/bookshelf_series_box_widget.lua"):read("*a")
    assert(box:find("if note then note(self.book, self) end", 1, true))
    assert(box:find("if self.key_focus and self.key_focus() then", 1, true))
    for _i, f in ipairs({ "shelf_row", "spine_shelf", "list_group" }) do
        assert(io.open("lib/bookshelf_" .. f .. ".lua"):read("*a"):find("note_key_cell%s*="), f .. " leaves the add button out")
    end
end)

t.done()
