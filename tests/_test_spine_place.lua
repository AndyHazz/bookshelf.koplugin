-- tests/_test_spine_place.lua
-- Where a Spines shelf stands belongs to the list it stands in.
--
-- The cursor counts ITEMS, and a grouped shelf's item is a whole group, so a
-- page inside a big group is the cursor plus an offset into that item. The
-- offset used to be dropped only when the cursor's NUMBER changed. Page 3 of
-- the first genre is still item 1, and so is the first page of everything
-- else: opening the genre started at its 96th book, another shelf tapped
-- opened 95 books in, and the footer's first page button did nothing. The
-- way back (the pages a back swipe retraces) went the same way: it was kept
-- by shelf alone, so a page turned inside a group was retraced outside it.
--
-- The widget's own methods, compiled from the source.
--
-- Usage (from plugin root): lua tests/_test_spine_place.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local SRC = io.open("lib/bookshelf_widget.lua"):read("*a")
local ENV = setmetatable({ BookshelfSettings = { saveDeferred = function() end } }, { __index = _G })
local function method(name)
    local args, body = SRC:match("\nfunction BookshelfWidget:" .. name .. "%((.-)%)\n(.-)\nend\n")
    if not body then return nil end
    local code = "local self" .. (args ~= "" and (", " .. args) or "") .. " = ...\n" .. body
    if _G.setfenv then
        local f = assert(loadstring(code, name)); setfenv(f, ENV); return f
    end
    return assert(load(code, name, "t", ENV))
end
local W = {}
for _i, n in ipairs({ "_spineStep", "_setSpineCursor", "_spineSkip", "_spineListKey", "_spineHist",
                      "_goToItem", "_spinePlace", "_drillInto", "_drillBackTo", "_selectChip",
                      "_openShelf", "_pageBackPossible" }) do
    W[n] = method(n)
end
for _i, n in ipairs({ "_clearDpadFocus", "_syncPageFromCursor", "_rebuildRefreshBelowHero",
                      "_markOpdsNav", "_noteBusy" }) do
    W[n] = function() end
end
W._isSpineMode = function() return true end
W._spinePrevPageCursor = function(self) self.maps = (self.maps or 0) + 1; return 1 end

-- A Genres shelf whose first item is a genre bigger than a page.
local function shelf()
    return setmetatable({ chip = "genres", _cursor = 1, _drilldown_path = {}, _total_items = 400,
                          _spine_shown = 1 }, { __index = W })
end
-- turn(w, item, skip): a swipe on, the page's plan saying the next page
-- starts skip books into the item'th item from here.
local function turn(w, item, skip)
    w._spine_next_item, w._spine_next_skip = item, skip
    w:_spineStep(1)
end
local function at(w, cursor, skip, what)
    eq(w._cursor .. "/" .. w:_spineSkip(), cursor .. "/" .. skip, what)
end
local function onPage3()
    local w = shelf()
    turn(w, 1, 46); turn(w, 1, 95)
    at(w, 1, 95, "the page under test")
    return w
end

t.test("a group opened from inside itself starts at its first book", function()
    local w = onPage3()
    w:_drillInto{ kind = "genre", label = "Fiction" }
    at(w, 1, 0)
end)

t.test("coming back out returns to the page it was opened from", function()
    local w = onPage3()
    w:_drillInto{ kind = "genre", label = "Fiction" }
    turn(w, 47, 0)
    w:_drillBackTo(0)
    at(w, 1, 95)
end)

t.test("and the way back from there is the shelf's, not the group's", function()
    local w = onPage3()
    w:_drillInto{ kind = "genre", label = "Fiction" }
    turn(w, 47, 0); turn(w, 40, 0)
    w:_drillBackTo(0)
    w:_spineStep(-1); at(w, 1, 46, "one page back")
    w:_spineStep(-1); at(w, 1, 0, "and one more")
    eq(w.maps, nil, "the page map was built for pages already walked")
end)

t.test("a group's own way back holds only its own pages", function()
    local w = onPage3()
    w:_drillInto{ kind = "genre", label = "Fiction" }
    turn(w, 47, 0)
    w:_spineStep(-1); at(w, 1, 0)
    eq(w:_pageBackPossible(), false, "the group's first page")
end)

t.test("a level inside a level comes back out a level at a time", function()
    local w = onPage3()
    w:_drillInto{ kind = "folder", label = "A" }
    turn(w, 3, 7)
    w:_drillInto{ kind = "series", label = "B" }
    turn(w, 20, 0)
    w:_drillBackTo(1); at(w, 3, 7, "in A")
    w:_spineStep(-1); at(w, 1, 0, "A's first page")
    w:_drillBackTo(0); at(w, 1, 95, "the shelf")
end)

t.test("out of two levels at once lands where the shelf was", function()
    local w = onPage3()
    w:_drillInto{ kind = "folder", label = "A" }
    turn(w, 3, 7)
    w:_drillInto{ kind = "series", label = "B" }
    w:_drillBackTo(0)
    at(w, 1, 95)
end)

t.test("another shelf opens at its first book", function()
    local w = onPage3()
    w:_selectChip("authors")
    at(w, 1, 0)
end)

t.test("however the shelf was switched", function()
    -- Some switches set the fields themselves (a shelf made from a genre).
    local w = onPage3()
    w._drilldown_path, w.chip, w._cursor = {}, "new", 1
    at(w, 1, 0)
end)

t.test("the shelf's own tab goes to its first page", function()
    local w = onPage3()
    w:_selectChip("genres")
    at(w, 1, 0)
end)

t.test("a sub-shelf starts at its first book, and its parent is as it was", function()
    local w = onPage3()
    w:_openShelf("sub", true); at(w, 1, 0, "the sub-shelf")
    turn(w, 1, 30)
    w:_openShelf("genres"); at(w, 1, 95, "the parent")
    w:_spineStep(-1); at(w, 1, 46, "the parent's way back")
end)

t.test("a borrowed shelf (the preloader) leaves the offset where it was", function()
    local w = onPage3()
    w.chip = "authors"; eq(w:_spineSkip(), 0)
    w.chip = "genres"; at(w, 1, 95)
end)

t.test("a jump on the same shelf starts at the item, with no way back kept", function()
    local w = onPage3()
    assert(w._goToItem, "_goToItem")
    w:_goToItem(1); at(w, 1, 0)
    turn(w, 1, 46)
    w:_goToItem(30); at(w, 30, 0)
    w:_spineStep(-1)
    eq(w.maps, 1, "a page walked before the jump was taken for the one before it")
end)

-- The jumps that live inside bigger functions: each goes through _goToItem.
t.test("no jump on the shelf sets the cursor by hand", function()
    local function body(name)
        return assert(SRC:match("\nfunction BookshelfWidget:" .. name .. "%(.-%)\n(.-)\nend\n"), name .. " moved")
    end
    for _i, n in ipairs({ "_buildPaginationFooter", "_openPageJump", "_paginateNext", "_paginatePrev",
                          "_selectChip", "_drillInto", "_drillBackTo", "_openShelf" }) do
        for line in body(n):gmatch("[^\n]+") do
            assert(not line:match("^[^%-]*[%.]_cursor%s*=[^=]"), n .. ": " .. line)
        end
    end
end)

t.done()
