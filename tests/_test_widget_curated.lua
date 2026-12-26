-- tests/_test_widget_curated.lua
-- lib/bookshelf_widget_curated: the shelf's side of Curated shelves (issue
-- 390). A book moves along the shelf it stands on, among the pinned pieces;
-- it comes off; an ornament is stood beside it. The methods are installed on
-- a bare table here, with the real list module and the real step rules
-- behind them, and the tab model in memory.
package.path = "./?.lua;./?/init.lua;" .. package.path

local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ffi/util"] = { template = function(s, a) return (s:gsub("%%1", tostring(a))) end }
-- due: what a menu scheduled (a redraw it owes, lib/bookshelf_settle);
-- runDue() is the UI loop getting to it once the taps waiting are dealt with.
local due = {}
package.loaded["ui/uimanager"] = { setDirty = function() end, close = function() end, show = function() end,
    isWidgetShown = function() return true end,
    scheduleIn = function(_u, delay, fn) due[#due + 1] = { fn = fn, delay = delay } end,
    unschedule = function(_u, fn)
        for i = #due, 1, -1 do if due[i].fn == fn then table.remove(due, i) end end
    end }
local function runDue()
    local now = due
    due = {}
    for _i, e in ipairs(now) do e.fn() end
end
package.loaded["device"] = { screen = { getWidth = function() return 600 end, scaleBySize = function(_s, n) return n end } }
package.loaded["readcollection"] = { default_collection_name = "favorites" }

-- The collection, in memory, with lib/bookshelf_curated's contract; and the
-- repository handing the shelf its books as the shelf's sort says.
local coll, orders
local epoch, fetches, unordered = 0, 0, false
package.loaded["lib/bookshelf_curated"] = {
    exists = function(name) return name == "mine" or name == "favorites" end,
    has = function(_n, fp) for _i, f in ipairs(coll) do if f == fp then return true end end return false end,
    remove = function(_n, fp)
        for i, f in ipairs(coll) do if f == fp then table.remove(coll, i); return true end end
        return false
    end,
    setOrder = function(_n, fps) coll = fps; orders = orders + 1; epoch = epoch + 1; unordered = false; return true end,
    books = function()
        local out = {}
        for i, f in ipairs(coll) do out[i] = f end
        return out
    end,
    ordered = function() return not unordered end,
}
package.loaded["lib/bookshelf_book_repository"] = {
    cacheEpoch = function() return epoch end,
    getBySource = function(_source, _filter, sort)
        fetches = fetches + 1
        local out = {}
        local rev = sort and sort[1] and sort[1].reverse
        for i = 1, #coll do
            local fp = rev and coll[#coll + 1 - i] or coll[i]
            -- A file the shelf does not show (gone from the device, not a book).
            -- A book the shelf's filter hides ("hid..."), with a filter on.
            if not fp:find("^gone") and not (filter_on and fp:find("^hid")) then
                out[#out + 1] = { filepath = fp }
            end
        end
        return out, #out
    end,
    invalidateBookCache = function() end,
}
package.loaded["lib/bookshelf_chip_editor"] = {
    sourceSortDefaults = function() return { { key = "collection_order", reverse = false } } end,
    editTab = function() end,
}

local tabs, saves, deferred, flushed
package.loaded["lib/bookshelf_tab_model"] = {
    load = function() return tabs end,
    save = function(tb) tabs = tb; saves = saves + 1 end,
    saveDeferred = function(tb) tabs = tb; deferred = (deferred or 0) + 1 end,
    flush = function() flushed = (flushed or 0) + 1 end,
    getById = function(id) for _i, x in ipairs(tabs) do if x.id == id then return x end end end,
    generation = function() return saves end,
    isCardOnly = function() return false end,
}
-- Arrange's looks and Sizes (lib/bookshelf_shelf_looks), kept on the test's
-- shelf records so the checks below can read them there.
local looks = dofile("tests/_fake_shelf_looks.lua")(function(id)
    for _i, x in ipairs(tabs or {}) do if x.id == id then return x end end
end)
local filter_on = false
package.loaded["lib/bookshelf_filter"] = { isActive = function() return filter_on end }
-- The real module (it is plain list work): the swaps run through it.
package.loaded["lib/bookshelf_shelf_modules"] = dofile("lib/bookshelf_shelf_modules.lua")
package.loaded["lib/bookshelf_settings_store"] = package.loaded["lib/bookshelf_settings_store"] or {
    read = function() return nil end, save = function() end, flush = function() end,
    isTrue = function() return false end, nilOrTrue = function() return true end,
}

local BW = {}
dofile("lib/bookshelf_widget_curated.lua")(BW)

local function shelf(opts)
    opts = opts or {}
    saves, orders, fetches = 0, 0, 0
    epoch = epoch + 1
    unordered = opts.unordered == true
    filter_on = opts.filter == true
    coll = {}
    for i, n in ipairs(opts.books or { "A", "B", "C", "D" }) do coll[i] = n end
    tabs = {
        { id = "home", label = "Home", source = { kind = "all" } },
        { id = "mine", label = "Mine", source = { kind = "collection", id = "mine" }, filter = {},
          sort_priority = opts.sort or { { key = "collection_order", reverse = opts.reversed == true } },
          shelf_modules = opts.mods },
        { id = "tag", label = "A tag", source = { kind = "collection", id = "space-opera" },
          sort_priority = { { key = "collection_order" } } },
    }
    local self = setmetatable({ chip = opts.chip or "mine", rebuilt = 0 }, { __index = BW })
    self._rebuild = function(s) s.rebuilt = s.rebuilt + 1 end
    self._swapShelvesInPlace = function(s) s.swapped = (s.swapped or 0) + 1 end
    self._goToItem = function(s, c) s._cursor = c end
    self._viewSize = function() return 3 end
    self._expireSpineFetch = function(s) s.expired = (s.expired or 0) + 1 end
    self._isSpineMode = function() return opts.spines ~= false end
    self._viewMode = function() return opts.view or "spines" end
    self._activeShelfModules = function()
        if opts.pieces_hidden then return nil end
        return tabs[2].shelf_modules
    end
    tabs[2].series_boxes = opts.boxes
    -- The planner's face-out decision (SpineShelf.faceOutPaths, tested on its
    -- own): here, the books the shelf's reasons stand out, by name.
    local reason_out = opts.reason_out or {}
    self._curatedReasonOut = function(_s, fp, tab)
        local v = tab and tab.spine_face_out
        if v == "all" or (type(v) == "table" and (v.chosen or v.all)) then return true end
        return reason_out[fp] == true
    end
    return self
end
-- The shelf as it would stand: books by name, pieces by id.
local function look(self)
    local tab = tabs[2]
    local books = {}
    for i = 1, #coll do books[i] = tab.sort_priority[1].reverse and coll[#coll + 1 - i] or coll[i] end
    local by = {}
    for _i, m in ipairs(tab.shelf_modules or {}) do by[m.after] = by[m.after] or {}; table.insert(by[m.after], m.id) end
    local out = {}
    for _i, id in ipairs(by[0] or {}) do out[#out + 1] = id end
    for i, b in ipairs(books) do
        out[#out + 1] = b
        for _j, id in ipairs(by[i] or {}) do out[#out + 1] = id end
    end
    return table.concat(out, " ")
end
local function has(fp) for _i, f in ipairs(coll) do if f == fp then return true end end return false end

t.test("only a shelf with a collection behind it can be ordered by hand", function()
    local self = shelf({ chip = "home" })
    eq(self:_curatedList(), nil)
    eq((self:_curatedArrangeable()), false)
    eq(self:_curatedStep("A", 1), false)
    self = shelf({ chip = "tag" })       -- a pinned tag: kind "collection", no collection
    eq(self:_curatedList(), nil)
end)

t.test("a move writes the whole shelf's order to the collection, once", function()
    local self = shelf()
    self:_curatedStep("B", 1)
    eq(orders, 1)
    eq(table.concat(coll, " "), "A C B D")
end)

t.test("a step swaps the book with the one beside it", function()
    local self = shelf()
    eq(self:_curatedStep("B", 1), true)
    eq(look(self), "A C B D")
    eq(self:_curatedStep("B", -1), true)
    eq(look(self), "A B C D")
end)

t.test("a step at the shelf's end does nothing", function()
    local self = shelf()
    eq(self:_curatedStep("D", 1), false)
    eq(self:_curatedStep("A", -1), false)
    eq(self:_curatedCanStep("D", 1), false)
    eq(self:_curatedCanStep("D", -1), true)
    eq(look(self), "A B C D")
end)

t.test("a step past a pinned piece moves the piece, saved on the shelf's record", function()
    local self = shelf({ mods = { { id = "x", after = 2 } } })
    eq(look(self), "A B x C D")
    eq(self:_curatedStep("B", 1), true)
    eq(look(self), "A x B C D")
    eq(saves, 1)
    eq(self:_curatedStep("B", 1), true)
    eq(look(self), "A x C B D")
end)

t.test("on a reversed shelf right is still right on screen", function()
    local self = shelf({ reversed = true })
    eq(look(self), "D C B A")
    eq(self:_curatedStep("C", 1), true)
    eq(look(self), "D B C A")
    eq(table.concat(coll, " "), "A C B D", "the collection's own order is the reverse of the screen's")
    eq(self:_curatedToEdge("A", -1), true)
    eq(look(self), "A D B C")
end)

t.test("to the start and to the end, the pieces keeping their left-hand books", function()
    local self = shelf({ mods = { { id = "x", after = 1 } } })
    eq(look(self), "A x B C D")
    eq(self:_curatedToEdge("C", -1), true)
    eq(look(self), "C A x B D")
    eq(self:_curatedToEdge("C", 1), true)
    eq(look(self), "A x B D C")
    eq(self:_curatedToEdge("C", 1), false, "already there")
    -- A piece standing first: the first BOOK can still go to the start.
    self = shelf({ mods = { { id = "w", after = 0 } } })
    eq(look(self), "w A B C D")
    eq(self:_curatedAtEdge("A", -1), false)
    eq(self:_curatedToEdge("A", -1), true)
    eq(look(self), "A w B C D")
    eq(orders, 0, "the books did not move: the collection is not rewritten")
    eq(self:_curatedAtEdge("A", -1), true)
end)

t.test("taking a book off closes the pieces up behind it", function()
    local self = shelf({ mods = { { id = "x", after = 2 } } })
    eq(self:_curatedTakeOff("B"), true)
    eq(look(self), "A x C D")
    eq(has("B"), false)
    eq(self:_curatedTakeOff("B"), false)
end)

t.test("an ornament stands to the right of the book, touching it", function()
    local self = shelf({ mods = { { id = "sm_1", after = 2 } } })
    local m = self:_curatedStandPiece("B", { name = "Cats/Lucky Cat", tap = "zoom" })
    assert(m, "nothing made")
    eq(m.module, "ornament"); eq(m.ornament, "Cats/Lucky Cat"); eq(m.after, 2); eq(m.id, "sm_2")
    eq(look(self), "A B sm_2 sm_1 C D")
end)

t.test("an ornament on a shelf with no pieces yet makes the list", function()
    local self = shelf()
    assert(self:_curatedStandPiece("A", { name = "p" }))
    eq(look(self), "A sm_1 B C D")
end)

t.test("a shelf sorted another way cannot be arranged by hand, and says why", function()
    local self = shelf({ sort = { { key = "title" } } })
    local ok, why = self:_curatedArrangeable()
    eq(ok, false); eq(why, "sort")
    eq(self:_curatedStep("A", 1), false)
    eq(self:_curatedPlace("A"), nil)
    self:_curatedUseShelfOrder()
    eq((self:_curatedArrangeable()), true)
end)

-- Maintainer, PW5: a Home shelf on a collection, filtered to hide On hold
-- books, opened the book menu on a long-press, not Arrange. A book the
-- filter hides keeps its slot in the collection (writeOrder), as a file gone
-- from the device does, so a filter is no reason to stop.
t.test("one with a filter can be arranged; a book it hides keeps its place", function()
    local self = shelf({ filter = true, books = { "A", "hid1", "B", "C" } })
    eq((self:_curatedArrangeable()), true)
    eq(self:_curatedStep("B", 1), true)
    eq(table.concat(coll, " "), "A hid1 C B")
    eq(self:_curatedTakeOff("A"), true)
end)

t.test("a collection KOReader sorts itself is not rearranged without being asked", function()
    -- The first move used to write the order on screen as the collection's
    -- and switch KOReader's own sorting of it off, with no word.
    local self = shelf({ unordered = true })
    local ok, why = self:_curatedArrangeable()
    eq(ok, false); eq(why, "unordered")
    eq(self:_curatedStep("A", 1), false)
    eq(orders, 0, "the collection was rewritten unasked")
    -- Asked: the order on screen becomes the collection's, and moves work.
    eq(self:_curatedStartOrder(), true)
    eq(orders, 1)
    eq(table.concat(coll, " "), "A B C D")
    eq((self:_curatedArrangeable()), true)
    eq(self:_curatedStep("A", 1), true)
end)

t.test("the shelf's order is read once between changes, however often it is asked", function()
    -- A step asked for it five times, each building a record a book.
    local self = shelf()
    fetches = 0
    self:_curatedPlace("A"); self:_curatedPlace("B"); self:_curatedCanStep("A", 1); self:_curatedAtEdge("D", 1)
    eq(fetches, 1)
    self:_curatedStep("A", 1)
    self:_curatedPlace("A"); self:_curatedCanStep("A", 1)
    eq(fetches, 2, "once more after the change, and no more")
    eq(look(self), "B A C D")
end)

t.test("a book can be sent straight to another book's place", function()
    -- Tap where it should go: stepping a book twenty places is twenty waits.
    local self = shelf({ books = { "A", "B", "C", "D", "E" } })
    eq(self:_curatedMoveTo("A", "D"), true)
    eq(look(self), "B C D A E")
    eq(orders, 1, "one write, however far it went")
    eq(self:_curatedMoveTo("E", "B"), true)
    eq(look(self), "E B C D A")
    eq(self:_curatedMoveTo("E", "E"), false)
    eq(self:_curatedMoveTo("E", "nope"), false)
    eq(self:_curatedMoveTo("nope", "E"), false)
end)

t.test("sent to another place, the pieces keep the books on their left", function()
    local self = shelf({ books = { "A", "B", "C", "D" }, mods = { { id = "x", after = 2 } } })
    eq(look(self), "A B x C D")
    eq(self:_curatedMoveTo("D", "A"), true)
    eq(look(self), "D A B x C")
    eq(self:_curatedMoveTo("D", "C"), true)
    eq(look(self), "A B x C D")
end)

t.test("on a reversed shelf it lands where it was sent on screen", function()
    local self = shelf({ books = { "A", "B", "C", "D" }, reversed = true })
    eq(look(self), "D C B A")
    eq(self:_curatedMoveTo("D", "A"), true)
    eq(look(self), "C B A D")
end)

t.test("a move expires the spine shelf's own list, or the old order is redrawn", function()
    local self = shelf()
    self:_curatedStep("A", 1); self:_curatedShow("A")
    assert((self.expired or 0) >= 1, "the 30 second list cache was left to serve the old order")
end)

t.test("pieces that are not on screen do not swallow a step", function()
    -- List view, or Modules > On the shelf off: the list is still on the
    -- shelf's record, and a step used to hop a piece nobody could see.
    local self = shelf({ mods = { { id = "x", after = 1 } }, pieces_hidden = true })
    eq(self:_curatedStep("A", 1), true)
    eq(table.concat(coll, " "), "B A C D", "the book did not move")
end)

t.test("a book the shelf does not show keeps its place in the collection", function()
    -- A file gone from the device stays in the collection; a move used to
    -- push it to the end of KOReader's own view of it.
    local self = shelf({ books = { "A", "gone1", "B", "C" } })
    eq(self:_curatedStep("C", -1), true)
    eq(table.concat(coll, " "), "A gone1 C B")
    self = shelf({ books = { "A", "gone1", "B", "C" }, reversed = true })
    eq(self:_curatedStep("C", 1), true)       -- screen: C B A > B C A
    eq(table.concat(coll, " "), "A gone1 C B")
end)

t.test("a shelf that boxes series cannot be placed book by book, in any view", function()
    local self = shelf({ boxes = "spines" })
    local ok, why = self:_curatedArrangeable()
    eq(ok, false); eq(why, "boxes")
    self = shelf({ boxes = true, spines = false })     -- covers and lists box too
    ok, why = self:_curatedArrangeable()
    eq(ok, false); eq(why, "boxes")
end)

t.test("a move made here stands: the pieces do not snap back to their old books", function()
    -- X Y [p] C, X stepped right: Y X [p] C. Reading the pieces again used
    -- to send p back beside Y (Y [p] X C): one press passed a book AND a piece.
    local self = shelf({ books = { "X", "Y", "C" }, mods = { { id = "p", after = 2 } } })
    self:_curatedPieces()
    eq(self:_curatedStep("X", 1), true)
    self:_curatedPieces()
    eq(look(self), "Y X p C")
    -- Right then left is a round trip.
    eq(self:_curatedStep("X", -1), true)
    self:_curatedPieces()
    eq(look(self), "X Y p C")
    -- To the start, and sent to a place, stand too.
    self = shelf({ books = { "A", "B", "C" }, mods = { { id = "p", after = 2 } } })
    self:_curatedPieces()
    eq(self:_curatedToEdge("B", -1), true)
    self:_curatedPieces()
    eq(look(self), "B A p C")
    eq(self:_curatedMoveTo("C", "B"), true)
    self:_curatedPieces()
    eq(look(self), "C B A p")
end)

t.test("pieces follow their books when the collection changed somewhere else", function()
    local self = shelf({ mods = { { id = "x", after = 2 } } })     -- A B [x] C D
    self:_curatedPieces()                                           -- first shown: anchored to B
    table.insert(coll, 1, "N"); epoch = epoch + 1                   -- KOReader's own view added N first
    local mods = self:_curatedPieces()
    eq(mods[1].after, 3, "the piece slid to between A and B")
    eq(look(self), "N A B x C D")
end)

t.test("showing a book turns to its page and picks it out", function()
    local self = shelf({ books = { "A", "B", "C", "D", "E", "F", "G" }, spines = false })
    self._cursor = 1
    self:_curatedShow("E")          -- view of 3: page two starts at 4
    eq(self._cursor, 4)
    eq(self._tap_selected_fp, "E")
    eq(self.swapped, 1, "the rows were not redrawn")
    eq(self.rebuilt, 0, "the whole shelf was rebuilt for one book's move")
    self:_curatedShow("F")          -- same page: stays
    eq(self._cursor, 4)
    self:_curatedShow("A")
    eq(self._cursor, 1)
end)

-- ── Face out or spine out, book by book ───────────────────────────────────

t.test("Face out and Lay flat are on offer on any Spines shelf", function()
    local self = shelf()
    tabs[2].spine_face_out = { favorites = true }
    eq(self:_curatedPoseOffered(), true, "a shelf facing out by reasons")
    tabs[2].spine_face_out = nil
    eq(self:_curatedPoseOffered(), true)
    tabs[2].spine_face_out = { chosen = true }
    eq(self:_curatedPoseOffered(), true)
    eq(self:_curatedFaceChoice(), true, "Choose for each book is still told apart")
    tabs[2].spine_face_out = { favorites = true }
    eq(self:_curatedFaceChoice(), false)
    self = shelf({ spines = false })
    eq(self:_curatedPoseOffered(), false, "covers or a list: nothing to turn")
    self = shelf({ chip = "home" })
    eq(self:_curatedPoseOffered(), true, "a sorted shelf: looks, if not moves")
    self._inBoxSet = function() return true end
    eq(self:_curatedPoseOffered(), false, "inside a box set every book faces out")
    local src = io.open("lib/bookshelf_widget_curated.lua"):read("*a")
    local menu = src:match("\nfunction BookshelfWidget:_curatedMoveMenu%(book%)\n(.-)\nend\n")
    assert(menu:find("if bw:_curatedPoseOffered() then", 1, true), "the menu still asks for Choose for each book")
end)

t.test("All books: every book faces out until it is turned; turning it is saved", function()
    local self = shelf()
    tabs[2].spine_face_out = "all"
    eq(self:_curatedFacesOut("B"), true)
    local w0 = looks.writes
    eq(self:_curatedSetFaceOut("B", false), true)
    eq(saves, 0, "a row, not the settings file")
    eq(looks.writes - w0, 1)
    eq(self:_curatedFacesOut("B"), false)
    eq(self:_curatedFacesOut("A"), true)
    eq(tabs[2].spine_poses.B, "spine")
    eq(self:_curatedSetFaceOut("B", false), false, "already spine out")
    eq(looks.writes - w0, 1, "nothing changed, nothing written")
    eq(self:_curatedSetFaceOut("B", true), true)
    eq(self:_curatedFacesOut("B"), true)
    eq(tabs[2].spine_poses, nil, "back to what the shelf says: no exception kept")
    eq(orders, 0, "the collection's order was written for a turn")
end)

t.test("pose_round_trip: out, spine and flat are exclusive and saved on the shelf", function()
    local self = shelf({ reason_out = { A = true } })
    tabs[2].spine_face_out = { favorites = true }
    eq(self:_curatedPose("A"), "out", "faces out by a reason")
    eq(self:_curatedPose("B"), "spine")
    eq(self:_curatedSetPose("B", "flat"), true)
    eq(self:_curatedPose("B"), "flat")
    eq(tabs[2].spine_poses.B, "flat")
    eq(self:_curatedFacesOut("B"), false, "a flat book is not standing cover forward")
    eq(self:_curatedSetPose("B", "flat"), false, "already flat")
    eq(self:_curatedSetPose("B", "out"), true)
    eq(self:_curatedPose("B"), "out")
    eq(tabs[2].spine_poses.B, "out", "faced out by hand, over the reasons")
    eq(self:_curatedSetPose("B", "out"), false, "a second identical call changes nothing")
    eq(self:_curatedSetPose("A", "spine"), true, "a book out by a reason can be turned spine out")
    eq(tabs[2].spine_poses.A, "spine")
    eq(self:_curatedSetPose("A", "reason"), true)
    eq(tabs[2].spine_poses.A, nil, "back as the reasons say: nothing kept")
    eq(self:_curatedPose("A"), "out")
    eq(tabs[2].spine_face_out.favorites, true, "the shelf's own choice is left as it was")
end)

t.test("a Choose for each book shelf from 6.7.0 keeps its turned and flat books", function()
    local self = shelf()
    tabs[2].spine_face_out = { chosen = true, spine = { C = true }, flat = { D = true } }
    eq(self:_curatedPose("C"), "spine")
    eq(self:_curatedPose("D"), "flat")
    eq(self:_curatedSetPose("A", "flat"), true)
    eq(tabs[2].spine_poses.A, "flat")
    eq(tabs[2].spine_poses.C, "spine", "moved into the map on the first change")
    eq(tabs[2].spine_poses.D, "flat")
    eq(tabs[2].spine_face_out, "all", "Choose for each book is All books now")
end)

t.test("Arrange's pose row: Spine, Face out and Lay flat, one always lit", function()
    local self = shelf({ reason_out = { A = true } })
    tabs[2].spine_face_out = { favorites = true }
    local items = self:_curatedPoseItems()
    eq(#items, 3)
    eq(items[1].key, "spine"); eq(items[2].key, "out"); eq(items[3].key, "flat")
    eq(items[1].label, "Spine"); eq(items[2].label, "Face out"); eq(items[3].label, "Lay flat")
    eq(self:_curatedPose("B"), "spine", "spine out by the reasons: Spine lit")
    eq(self:_curatedPose("A"), "out", "out by a reason: Face out lit")
end)

t.test("a book taken off the shelf takes its look with it", function()
    local self = shelf()
    tabs[2].spine_face_out = { chosen = true }
    self:_curatedSetFaceOut("B", false)
    self:_curatedSetPose("C", "flat")
    self:_curatedTakeOff("B")
    eq(tabs[2].spine_poses.B, nil, "added again later it would come back spine out")
    self:_curatedTakeOff("C")
    eq(tabs[2].spine_poses, nil)
end)

t.test("a flat book from before taken off the shelf goes too", function()
    local self = shelf()
    tabs[2].spine_face_out = { chosen = true, flat = { B = true } }
    self:_curatedTakeOff("B")
    eq(tabs[2].spine_face_out.flat.B, nil)
end)

t.test("a redraw drops the composed pages kept for page turns", function()
    -- Maintainer, on the PW5: Face out turned a book once and then seemed
    -- dead. The page cache's key knows nothing of which books are turned, so
    -- the shelf was handed the picture from before the press.
    local self = shelf()
    local cleared = 0
    self._pageCacheClear = function() cleared = cleared + 1 end
    self:_curatedRedraw()
    eq(cleared, 1)
    eq(self.swapped, 1)
end)

-- ── Arranging: books and pinned pieces, one way of working ────────────────

t.test("the piece drawn under a point is found, by the shelf's own record of it", function()
    local self = shelf({ mods = { { id = "sm_1", module = "ornament", ornament = "cactus.png", after = 1 },
                                  { id = "sm_2", module = "ornament", ornament = "fern.png", after = 3 },
                                  { id = "sm_3", module = "ornament", ornament = "fig.png", after = 30 } } })
    local function rect(x) return { x = x, y = 500, w = 100, h = 300 } end
    local c1, c2, c_gone = { dimen = rect(200) }, { dimen = rect(700) }, { dimen = rect(400) }
    -- sm_3 is first on the NEXT page, built ahead for a quick turn: its cell
    -- was noted at the place it will take, which is a book's on this page.
    local c3_ahead = { dimen = rect(450) }
    self._spine_module_cells = { sm_1 = c1, sm_2 = c2, sm_gone = c_gone, sm_3 = c3_ahead }
    -- The page on screen holds the drawn cells, nested as rows hold them.
    self._inner_vgroup = { { "plank", { { c1 }, "book", { c2, c_gone } } } }
    local function at(x)
        return { x = x, y = 600, intersectWith = function(p, r)
            return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h end }
    end
    eq(self:_shelfPieceAt(at(250)).id, "sm_1")
    eq(self:_shelfPieceAt(at(750)).ornament, "fern.png")
    eq(self:_shelfPieceAt(at(410)), nil, "a piece that is no longer on the shelf")
    eq(self:_shelfPieceAt(at(480)), nil, "a piece on the page built ahead took a tap on this one")
    eq(self:_shelfPieceAt(at(50)), nil)
    self._spine_module_cells = nil
    eq(self:_shelfPieceAt(at(250)), nil, "covers or a list: no pieces drawn this way")
end)

local WSRC = io.open("lib/bookshelf_widget_curated.lua"):read("*a")
local MSRC = io.open("lib/bookshelf_widget.lua"):read("*a")

t.test("arranging a book: a tap on a pinned piece opens that piece's menu", function()
    local menu = WSRC:match("\nfunction BookshelfWidget:_curatedMoveMenu%(book%)\n(.-)\nend\n")
    assert(menu, "_curatedMoveMenu moved")
    local tap = menu:match("local function onTapPiece%(ges%)(.-)\n    end\n")
    assert(tap, "a tap on a piece closes the menu and nothing more (maintainer)")
    assert(tap:find("bw:_shelfPieceAt(ges.pos)", 1, true))
    assert(tap:find("d:_dismiss()", 1, true), "the book stays lifted under the piece's menu")
    assert(tap:find("bw:_spineModuleMenu(piece)", 1, true))
    -- Ahead of "a tap on another book": a piece is not a place to put one.
    local a, b = menu:find('ev.ges == "tap" and onTapPiece(ev)', 1, true), menu:find('ev.ges == "tap" and onTapBook(ev)', 1, true)
    assert(a and b and a < b, "the piece's tap is not tried first")
    -- A long-press on a piece swaps the two now (maintainer); see below.
    assert(menu:find('ev.ges == "hold" and onHoldPiece(ev)', 1, true), "a long-press on a piece does nothing")
end)

t.test("a piece's menu: a tap on a book Arrange can open on picks that book up", function()
    local menu = MSRC:match("\nfunction BookshelfWidget:_spineModuleMenu%(entry[^)]*%)\n(.-)\nend\n")
    assert(menu, "_spineModuleMenu moved")
    local tap = menu:match("local function onTapOther%(ges%)(.-)\n    end\n")
    assert(tap, "from a piece's menu there is no way to a book but closing it")
    assert(tap:find("bw:_shelfPieceAt(ges.pos)", 1, true), "nor to another piece")
    assert(tap:find("bw:_curatedMoveMenu(", 1, true))
    -- Any Spines shelf, sorted ones too, but only a book Arrange opens on.
    assert(tap:find("bw:_canArrangeBook(item)", 1, true), "a box or a folder taken for a book")
    assert(not tap:find("bw:_curatedList()", 1, true), "back to Arrange on hand-ordered shelves only")
    assert(tap:find("bw:_bookOnPage(fp)", 1, true), "a book standing in a run is not found")
    -- A tap switches; a hold swaps now (onHoldOther).
    assert(menu:find('ev.ges == "tap" and onTapOther(ev)', 1, true))
end)

t.test("the two menus are laid out alike: move first, then what else it can do", function()
    local menu = MSRC:match("\nfunction BookshelfWidget:_spineModuleMenu%(entry[^)]*%)\n(.-)\nend\n")
    local page = menu:match("local function page%(%)(.-)\n    end\n    d = require")
    assert(page, "the piece menu's page moved")
    local move = page:find('{ type = "chips", fill = true, items = {', 1, true)
    local acts = page:find('blocks[#blocks + 1] = { type = "chips", fill = "wrap", items = bar }', 1, true)
    assert(move and acts and move < acts, "the piece's actions lead its menu; the book's follow the move buttons")
    -- No heading over the buttons in either (maintainer): the title names the menu.
    assert(not menu:find('_("Move it', 1, true))
    assert(not WSRC:find('_("Move it', 1, true))
    assert(not page:find('strip[#strip + 1] = { type = "chips", items = bar }', 1, true))
end)

t.test("Add ornament wears the ornaments' own icon, the coffee cup", function()
    -- Maintainer: a flower pot stood there; everywhere else ornaments are
    -- the cup (bookshelf_ornaments.COLLECTION_ICON).
    local menu = WSRC:match("\nfunction BookshelfWidget:_curatedMoveMenu%(book%)\n(.-)\nend\n")
    -- Maintainer: "'Ornament beside it..' could just be 'Add ornament...'"
    local line = menu:match('[^\n]*_%("Add ornament"%)[^\n]*')
    assert(line and line:find("icon = UI.ICON_ORNAMENT", 1, true), line)
    assert(not WSRC:find("E949", 1, true), "the flower is still used")
    local ui = io.open("lib/bookshelf_curated_ui.lua"):read("*a")
    assert(ui:find('UI.ICON_ORNAMENT = "\\u{F0F4}"', 1, true), "not the cup")
    local orn = io.open("lib/bookshelf_ornaments.lua"):read("*a")
    assert(orn:find('COLLECTION_ICON = "\\u{F0F4}"', 1, true) or orn:find("COLLECTION_ICON", 1, true),
        "the ornaments' icon moved: keep the two the same")
end)

-- ── A book stepped across a page boundary ─────────────────────────────────
-- Maintainer, on the PW5: a book at the end of page 1, stepped right, came up
-- SECOND on page 2; stepped back left it was on neither page shown. The rig
-- traced it: _curatedShow put the page start on the book (10), then the
-- shelf's refetch "anchored" the cursor to where the OLD page-2 first book
-- now stood (9), as it does for a list that reordered itself.

local function spineShelf(books, cursor, shown, firsts)
    local self = shelf({ books = books })
    local calls = {}
    self._cursor, self._spine_shown = cursor, shown
    self._expireSpineFetch = function() calls[#calls + 1] = "expire" end
    self._spineCachedFetch = function() calls[#calls + 1] = "fetch" end
    self._spinePageFirsts = function(_s, build)
        calls[#calls + 1] = build and "map" or "peek"
        return firsts
    end
    self._syncPageFromCursor = function() end
    self._swapShelvesInPlace = function(s)
        s.swapped = (s.swapped or 0) + 1
        s.kept_during_swap = s._spine_keep_cursor
    end
    return self, calls
end
local NINE = { "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N" }

t.test("stepped off the page's end, the book leads the next page", function()
    -- Page 1 shows nine; the book is now 10th, the first of page 2.
    local self, calls = spineShelf(NINE, 1, 9, { 1, 10 })
    self:_curatedShow("J")
    eq(self._cursor, 10)
    -- The map is of the NEW order: the list is fetched again before it is asked.
    local seq = table.concat(calls, " ")
    local e, f, m = seq:find("expire", 1, true), seq:find("fetch", 1, true), seq:find("map", 1, true)
    assert(e and f and m and e < f and f < m, "page starts read from the list before the move: " .. seq)
end)

t.test("stepped back over the page's start, the view follows to the page before", function()
    local self = spineShelf(NINE, 10, 5, { 1, 10 })
    self:_curatedShow("I")      -- 9th: the last of page 1
    eq(self._cursor, 1)
end)

t.test("the page breaks moved with the book: the page starts where the new map says", function()
    -- The book is the page's first (10th) but page 1 now holds ten: page 2
    -- starts at 11, and the book is the last of page 1.
    local self = spineShelf(NINE, 10, 5, { 1, 11 })
    self:_curatedShow("J")
    eq(self._cursor, 1)
end)

t.test("a move inside the page builds no page map", function()
    -- The map plans the whole shelf: not for a step that leaves the page be.
    local self, calls = spineShelf(NINE, 1, 9, { 1, 10 })
    self:_curatedShow("D")
    eq(self._cursor, 1)
    assert(not table.concat(calls, " "):find("map", 1, true), "the whole shelf planned for a mid-page step")
end)

t.test("the page chosen for a moved book is not re-anchored by the refetch", function()
    local self = spineShelf(NINE, 1, 9, { 1, 10 })
    self:_curatedShow("J")
    eq(self.kept_during_swap, true, "the shelf's refetch may move the cursor back")
    eq(self._spine_keep_cursor, nil, "left set: a later refetch that should anchor would not")
    local fetch = MSRC:match("\nfunction BookshelfWidget:_spineCachedFetch%(n%)\n(.-)\nend\n")
    assert(fetch, "_spineCachedFetch moved")
    assert(fetch:find("if not self._spine_keep_cursor then\n            self:_anchorSpineCursor(c.items, items)", 1, true),
        "the anchor runs whatever was asked")
end)

-- ── A book to the next or the previous page ───────────────────────────────

-- The shelf's list as the spine fetch keeps it: books in shelf order, a
-- piece standing after so many of them.
local function cacheList(self, books, mods)
    local out = {}
    for i = 0, #books do
        for _j, m in ipairs(mods or {}) do
            if (m.after or 0) == i then out[#out + 1] = { shelf_module = m } end
        end
        if i < #books then out[#out + 1] = { filepath = books[i + 1] } end
    end
    self._spine_fetch_cache = { items = out }
end
local function order() return table.concat(coll, " ") end

t.test("next page: the book goes first on the page after, by the breaks without it here", function()
    local self = spineShelf(NINE, 1, 9, { 1, 10 })
    cacheList(self, NINE)
    local planned
    self._spineFirstsOf = function(_s, items) planned = #items; return { 1, 10 } end
    eq(self:_curatedToPage("D", 1), true)
    eq(planned, 13, "the breaks were worked out with the book still on this page")
    eq(order(), "A B C E F G H I J D K L M N")
    eq(orders, 1, "one write")
end)

t.test("previous page: first on the page before", function()
    local self = spineShelf(NINE, 10, 5, { 1, 10 })
    cacheList(self, NINE)
    eq(self:_curatedToPage("L", -1), true)
    eq(order(), "L A B C D E F G H I J K M N")
end)

t.test("no page that way: nothing moves, nothing is written", function()
    local self = spineShelf(NINE, 1, 9, { 1, 10 })
    cacheList(self, NINE)
    self._spineFirstsOf = function() return { 1 } end
    eq(self:_curatedToPage("D", 1), false)
    eq(self:_curatedToPage("D", -1), false, "already on the first page")
    eq(orders, 0)
    eq(self:_curatedCanPage("D", -1), false)
end)

t.test("next page: a piece standing first on that page lets the book lead", function()
    -- A piece after the 8th book left: it opens page 2 (position 9 of the
    -- list without the book). The book goes in front of it.
    local mods = { { id = "sm_1", module = "ornament", ornament = "c.png", after = 9 } }
    local self = shelf({ books = NINE, mods = mods })
    self._cursor, self._spine_shown = 1, 9
    self._expireSpineFetch, self._spineCachedFetch = function() end, function() end
    self._spinePageFirsts = function() return { 1, 9 } end
    self._syncPageFromCursor = function() end
    cacheList(self, NINE, mods)
    self._spineFirstsOf = function() return { 1, 9 } end
    eq(self:_curatedToPage("D", 1), true)
    eq(order(), "A B C E F G H I D J K L M N")
    eq(tabs[2].shelf_modules[1].after, 9, "the piece is in front of the book: it leads the page")
end)

t.test("covers and lists page by a fixed count", function()
    local self = shelf({ books = { "A", "B", "C", "D", "E", "F", "G" }, spines = false, pieces_hidden = true })
    self._cursor = 1
    eq(self:_curatedToPage("B", 1), true)        -- three a page: first of page 2 is place 4
    eq(order(), "A C D B E F G")
    eq(self:_curatedToPage("E", -1), true)       -- E is 5th, on page 2: first of page 1
    eq(order(), "E A C D B F G")
    eq(self:_curatedToPage("G", 1), false, "the last page")
    eq(self:_curatedCanPage("E", -1), false); eq(self:_curatedCanPage("E", 1), true)
end)

t.test("the Arrange menu's buttons do one of three things each", function()
    local menu = WSRC:match("\nfunction BookshelfWidget:_curatedMoveMenu%(book%)\n(.-)\nend\n")
    assert(menu:find("bw:_curatedToPage(fp, c.page)", 1, true), "the Page buttons do nothing")
    assert(menu:find("bw:_curatedCanPage(fp, c.page)", 1, true), "a Page button lit with no page to go to")
    -- One row, Start and End at its ends (maintainer): the menu's whole
    -- width in equal cells, so End no longer wraps alone.
    assert(menu:find('blocks[#blocks + 1] = { type = "chips", fill = true, items = chips }', 1, true))
    assert(not menu:find("c.edge and ends", 1, true), "Start and End on a row of their own")
end)

t.test("the Arrange menu is titled for itself and the book picked up", function()
    local menu = WSRC:match("\nfunction BookshelfWidget:_curatedMoveMenu%(book%)\n(.-)\nend\n")
    assert(menu:find('template(_("Arrange: %1"), title)', 1, true), "the book's title alone")
    assert(menu:find("title = titleText,", 1, true), "a title fixed at opening: a hold picks up another book")
end)

-- Maintainer: "remove [the Arrange card] and have long press on a collection
-- shelf open the nudge position window, with a button in there to open the
-- edit book menu".
t.test("a long-press on a shelf that can be arranged opens Arrange; elsewhere the book menu", function()
    local opened
    local function wire(self)
        self._curatedMoveMenu = function(_s, b) opened = "arrange:" .. b.filepath end
        self._showBookDetail = function(_s, b, o) opened = "book:" .. b.filepath .. ":" .. tostring(o and o.active) end
        return self
    end
    wire(shelf()):_holdBook({ filepath = "B" })
    eq(opened, "arrange:B")
    -- Waiting only for "Place by hand": Arrange, which offers it.
    wire(shelf({ unordered = true })):_holdBook({ filepath = "B" })
    eq(opened, "arrange:B")
    -- Filtered: Arrange too.
    wire(shelf({ filter = true })):_holdBook({ filepath = "B" })
    eq(opened, "arrange:B")
    -- Nothing to nudge, off Spines: the book menu, as before.
    for _i, o in ipairs({ { sort = { { key = "title" } } }, { boxes = true }, { chip = "home" } }) do
        o.spines = false
        opened = nil
        wire(shelf(o)):_holdBook({ filepath = "B" })
        eq(opened, "book:B:edit")
    end
    -- A book that is not on this shelf's collection (a pinned tag shelf).
    opened = nil
    wire(shelf({ spines = false })):_holdBook({ filepath = "Z" })
    eq(opened, "book:Z:edit")
end)

-- Maintainer (option A): a long-press is how books get arranged, so on any
-- Spines shelf it opens Arrange for the book's looks; Arrange's
-- "Edit/view book details" goes on to the book menu.
t.test("a long-press on a Spines shelf opens Arrange, even with nothing to move", function()
    local opened
    local function wire(self)
        self._curatedMoveMenu = function(_s, b) opened = "arrange:" .. b.filepath end
        self._showBookDetail = function(_s, b) opened = "book:" .. b.filepath end
        return self
    end
    wire(shelf({ sort = { { key = "title" } } })):_holdBook({ filepath = "B" })
    eq(opened, "arrange:B", "a sorted Spines shelf")
    wire(shelf()):_holdBook({ filepath = "Z" })
    eq(opened, "arrange:Z", "a book outside the collection, on Spines")
    -- Not a plain book (a series box, a folder): the book menu.
    wire(shelf({ sort = { { key = "title" } } })):_holdBook({ filepath = "F", is_folder = true })
    eq(opened, "book:F")
    -- Inside a box set: no looks to set.
    local s = shelf({ sort = { { key = "title" } } })
    s._inBoxSet = function() return true end
    wire(s):_holdBook({ filepath = "B" })
    eq(opened, "book:B")
end)

-- Maintainer, PW5: "tapping another book should switch to arranging the
-- tapped book ... 'Long press another book to swap position' is perhaps
-- all we need to say ... Instead of 'Take off shelf' say 'Remove from
-- collection'. Add a strip at the top of the menu with 'This shelf uses the
-- [collection] collection'. Edit shelf and Edit book ... in that strip."
t.test("a long-press swaps a book and a piece, or two pieces", function()
    local self = shelf({ mods = { { id = "cup", after = 1 }, { id = "pot", after = 3 } } })
    eq(self:_shelfSwap({ book = "C" }, { piece = "cup" }), true)
    eq(look(self), "A C B cup pot D")
    eq(table.concat(coll, " "), "A C B D", "the collection's order")
    self = shelf({ mods = { { id = "cup", after = 1 }, { id = "pot", after = 3 } } })
    eq(self:_shelfSwap({ piece = "cup" }, { piece = "pot" }), true)
    eq(look(self), "A pot B C cup D")
    eq(orders, 0, "two pieces trading places rewrote the collection")
    eq(shelf({ sort = { { key = "title" } }, mods = { { id = "cup", after = 1 } } })
        :_shelfSwap({ book = "C" }, { piece = "cup" }), false, "a book moved on a shelf sorted another way")
end)

t.test("a long-press swaps two books, the pieces staying where they stand", function()
    local self = shelf({ mods = { { id = "cup", after = 1 } } })
    eq(self:_curatedSwap("A", "C"), true)
    eq(look(self), "C cup B A D")
    eq(orders, 1)
    eq(self:_curatedSwap("A", "A"), false)
    eq(shelf({ sort = { { key = "title" } } }):_curatedSwap("A", "C"), false, "swapped on a shelf sorted another way")
    -- Reversed on screen: the two still trade places.
    self = shelf({ reversed = true })
    eq(self:_curatedSwap("B", "D"), true)
    eq(table.concat(coll, " "), "A D C B")
end)

t.test("in list view a tap anywhere on a book's row finds the book, not only its cover", function()
    local self = shelf({ view = "list" })
    self._page_items = { { filepath = "A" }, { filepath = "B" } }
    local rows = { A = { x = 45, y = 600, w = 100, h = 150 }, B = { x = 45, y = 767, w = 100, h = 150 } }
    self._shelfSlotRect = function(_s, fp) return rows[fp] end
    eq(self:_curatedBookAt({ x = 900, y = 800 }), "B", "the row's text did not count")
    eq(self:_curatedBookAt({ x = 900, y = 640 }), "A")
    eq(self:_curatedBookAt({ x = 900, y = 2000 }), nil)
end)

t.test("the Arrange menu: a tap picks a book up, a hold swaps, one line says so", function()
    local menu = WSRC:match("\nfunction BookshelfWidget:_curatedMoveMenu%(book%)\n(.-)\nend\n")
    local tap = menu:match("local function onTapBook%(ges%)(.-)\n    end\n")
    assert(tap and tap:find("pickUp(target)", 1, true), "a tap does not pick the book up")
    local hold = menu:match("local function onHoldBook%(ges%)(.-)\n    end\n")
    assert(hold and hold:find("bw:_curatedSwap(fp, other)", 1, true), "a hold does not swap")
    -- A hold on a pinned piece swaps the book with it (maintainer), ahead
    -- of the tap's switch to the piece's menu.
    local hp = menu:match("local function onHoldPiece%(ges%)(.-)\n    end\n")
    assert(hp and hp:find("bw:_shelfSwap({ book = fp }, { piece = piece.id })", 1, true), "a hold on a piece does not swap")
    assert(menu:find('ev.ges == "hold" and onHoldPiece(ev)', 1, true)
        and not menu:find('ev.ges == "hold" and onTapPiece(ev)', 1, true), "a hold on a piece still opens its menu")
    assert(menu:find('_("Long-press another book or ornament to swap their places.")', 1, true), "the one line")
    assert(not menu:find("Or tap another book", 1, true), "the old instructions are still there")
    assert(not menu:find("Tap a pinned ornament", 1, true), "the ornament line is still there")
    -- Maintainer: Add ornament last, so it does not split two book actions.
    local rm, add = menu:find('text = _("Remove from collection"), callback = takeOff }', 1, true),
        menu:find('UI.ICON_ORNAMENT, text = _("Add ornament")', 1, true)
    assert(rm and add and rm < add, "Add ornament comes before Remove from collection")
    assert(menu:find('_("Remove from collection")', 1, true) and not menu:find('_("Take off shelf")', 1, true))
end)

t.test("the Arrange menu: Book details and Edit [shelf] shelf at its foot, no strip", function()
    local menu = WSRC:match("\nfunction BookshelfWidget:_curatedMoveMenu%(book%)\n(.-)\nend\n")
    assert(not menu:find('_("This shelf uses the %1 collection.")', 1, true), "the strip still names the collection")
    assert(not menu:find('sortLine(', 1, true), "the strip still names the sort")
    assert(menu:find('edit = { text = T(_("Edit %1 shelf"), name) .. "\\xE2\\x80\\xA6",', 1, true),
        "Edit shelf not named with the shelf")
    assert(not menu:find('_("Book menu")', 1, true), "Book menu is still a chip")
    assert(not menu:find("strip = strip()", 1, true), "a strip at the top again")
end)

-- Maintainer, PW5: Home changed to another collection from the editor kept
-- showing the old one until a swipe down. Edit shelf in both Arrange menus
-- opened the editor with an on_change that did nothing, so the shelf never
-- dropped its list or rebuilt.
t.test("Edit shelf from either Arrange menu rebuilds the shelf after an edit", function()
    for _i, f in ipairs({ "lib/bookshelf_widget_curated.lua", "lib/bookshelf_widget.lua" }) do
        local src = io.open(f):read("*a")
        for call in src:gmatch('chip_editor"%):editTab%(.-%)\n') do
            assert(not call:find("on_change = function() end", 1, true), f .. ": an editor whose changes the shelf never hears")
        end
    end
    local cur = io.open("lib/bookshelf_widget_curated.lua"):read("*a")
    assert(cur:find("on_change = function(info) bw:_afterChipEdit(info) end", 1, true), "the book's Arrange menu")
    local w = io.open("lib/bookshelf_widget.lua"):read("*a")
    local es = w:match("local function editShelf%(%)(.-)\n    end\n")
    assert(es and es:find("on_change = function(info) bw:_afterChipEdit(info) end", 1, true), "the piece's Arrange menu")
end)

-- Arrange on a sorted shelf: the looks and ornaments, no moves.
t.test("a sorted shelf's books take looks set by hand, kept on that shelf", function()
    local self = shelf({ chip = "home", reason_out = {} })
    tabs[1].spine_face_out = { favorites = true }
    eq(self:_curatedSetPose("B", "flat"), true)
    eq(tabs[1].spine_poses.B, "flat")
    eq(tabs[2].spine_poses, nil, "written to another shelf")
    eq(self:_curatedPose("B"), "flat")
    eq(self:_curatedSetPose("B", "reason"), true)
    eq(tabs[1].spine_poses, nil)
end)

t.test("_arrangeShelf opens Arrange on the book picked out, else the first on the page", function()
    local self = shelf({ chip = "home" })
    local opened
    self._curatedMoveMenu = function(_s, item) opened = item.filepath; return {} end
    self._page_items = { { shelf_module = true, filepath = "M" }, { filepath = "A" }, { filepath = "B" },
                         { filepath = "S", _series_box = true, books = {} } }
    assert(self:_arrangeShelf())
    eq(opened, "A", "not the first book (a piece or a box taken for one)")
    self._tap_selected_fp = "B"
    self:_arrangeShelf()
    eq(opened, "B", "not the book picked out")
    self = shelf({ chip = "home", spines = false })
    self._page_items = { { filepath = "A" } }
    eq(self:_arrangeShelf(), nil, "covers or a list: nothing to arrange")
end)

-- press(pg, text): a menu page's button, found by its words (a chip's text
-- or a strip action's label), pressed.
local function press(pg, text)
    for _i, s in ipairs(pg.strip or {}) do
        for _j, a in ipairs(s.actions or {}) do
            -- "Edit shelf": the shelf's editor, named with the shelf.
            if a.label == text or (text == "Edit shelf" and a.template) then return a.callback() end
        end
    end
    for _i, b in ipairs(pg.blocks or {}) do
        for _j, it in ipairs(b.items or {}) do
            if it.text == text or (text == "Edit shelf" and it.template) then return it.callback() end
        end
    end
    error("no button " .. text)
end

-- Arrange opened for real: the dialog hands back what it was given, and a
-- stand-in for it takes the gestures. Every book on the page has a slot 100
-- wide, side by side; a tap that reaches the dialog's own handler closes it.
local function openArrange(self, book, page)
    local spec
    local d = { refreshed = 0 }
    function d:refresh() self.refreshed = self.refreshed + 1 end
    -- As lib/bookshelf_page_dialog closes it from within (PageDialog:_dismiss).
    function d:_dismiss() self.dismissed = true; if spec.on_close then spec.on_close() end end
    function d.handleEvent() return "dialog" end
    package.loaded["lib/bookshelf_page_dialog"] = { show = function(sp) spec = sp; return d end }
    package.loaded["lib/bookshelf_module_grid_session"] = {
        PAGE_PREV = "pp", PAGE_NEXT = "pn", CHEV_LEFT = "<", CHEV_RIGHT = ">" }
    package.loaded["device"].isTouchDevice = function() return true end
    package.loaded["lib/bookshelf_chip_editor"].sortLine = function(tab)
        return tab and tab.sort_priority and ("Shelf sort: " .. tab.sort_priority[1].key) or nil
    end
    self._page_items = page
    local rects = {}
    for i, it in ipairs(page) do rects[it.filepath or it.id] = { x = (i - 1) * 100, y = 0, w = 100, h = 100 } end
    self._shelfSlotRect = function(_s, fp) return rects[fp] end
    if not self:_curatedMoveMenu(book) then return nil end
    local m = { d = d }
    function m.texts()
        local out = {}
        for _i, b in ipairs(spec.page().blocks) do
            if b.type == "summary" then out[#out + 1] = "[why]" end
            if b.type == "hint" then out[#out + 1] = "[hint]" end
            if b.type == "stepper" and b.seg then out[#out + 1] = "[pose+size]" end
            for _j, it in ipairs(b.items or {}) do out[#out + 1] = it.text end
        end
        return table.concat(out, ",")
    end
    function m.item(text)
        for _i, b in ipairs(spec.page().blocks) do
            for _j, it in ipairs(b.items or {}) do if it.text == text then return it end end
        end
    end
    function m.page() return spec.page() end
    function m.title() return spec.title() end
    -- As lib/bookshelf_page_dialog closes it.
    function m.close() spec.on_close() end
    function m.press(text) return press(spec.page(), text) end
    -- A gesture on the slot of the k-th thing on the page.
    function m.on(ges, k, dir)
        local pos = { x = (k - 1) * 100 + 50, y = 50 }
        function pos.intersectWith(p, r) return r ~= nil and p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h end
        return d:handleEvent({ handler = "onGesture", args = { { ges = ges, pos = pos, direction = dir } } })
    end
    return m
end

t.test("Arrange on a sorted shelf: the looks and an ornament, nothing that moves", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    tabs[1].sort_priority = { { key = "title" } }
    local m = openArrange(self, { filepath = "A", title = "A" }, { { filepath = "A" }, { filepath = "B" } })
    assert(m, "Arrange did not open on a sorted shelf")
    eq(m.texts(), "[pose+size],Add ornament\xE2\x80\xA6,Book details\xE2\x80\xA6,Edit Home shelf\xE2\x80\xA6")
    eq(m.page().strip, nil, "a strip at the top again")
    eq(m.item("Edit Home shelf\xE2\x80\xA6").shelf, "Home", "the shelf's name not drawn as the bar draws it")
    eq(m.item("Edit Home shelf\xE2\x80\xA6").template, "Edit %1 shelf\xE2\x80\xA6")
    -- A level inside the shelf: pieces stand on the top level only.
    self._drilldown_path = { { kind = "author" } }
    m = openArrange(self, { filepath = "A", title = "A" }, { { filepath = "A" } })
    eq(m.texts(), "[pose+size],Book details\xE2\x80\xA6,Edit Home shelf\xE2\x80\xA6")
end)

t.test("Arrange: a pick on the pose row stands the book so, and no Reset", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    tabs[1].sort_priority = { { key = "title" } }
    self._curatedShow = function() end
    local m = openArrange(self, { filepath = "A", title = "A" }, { { filepath = "A" }, { filepath = "B" } })
    local function row()
        for _i, b in ipairs(m.page().blocks) do if b.type == "stepper" and b.seg then return b end end
    end
    eq(row().seg.active, "spine")
    row().seg.on_pick("flat")
    eq(self:_curatedPose("A"), "flat")
    eq(row().seg.active, "flat", "the page does not read the pose back")
    row().seg.on_pick("spine")
    eq(self:_curatedPose("A"), "spine")
    eq(m.item("Reset"), nil, "Reset is back (maintainer: not needed)")
end)

-- Untidy shelf > Leaning books: the books stand upright while one is
-- arranged among them, and lean again once it is put down.
t.test("arranging a book stands the shelf's books up; closing leans them again", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    local lean_on = true
    self._spineLean = function(s) return lean_on and not s._arranging end
    local m = openArrange(self, { filepath = "A", title = "A" }, { { filepath = "A" }, { filepath = "B" } })
    eq(self._arranging, true, "the books lean while one is moved among them")
    eq(self.swapped, 1, "the shelf was not drawn again upright")
    -- Put down by something else meanwhile: the shelf still leans again.
    self._tap_selected_fp = nil
    m.close()
    eq(self._arranging, nil)
    eq(self.swapped, 2, "the books stay upright after Arrange closed")
    -- A shelf whose books do not lean has nothing to draw again for it.
    lean_on = false
    m = openArrange(self, { filepath = "A", title = "A" }, { { filepath = "A" }, { filepath = "B" } })
    self._tap_selected_fp = nil
    m.close()
    eq(self.swapped, 3, "drawn again for nothing")
end)

-- Every way out of Arrange puts the book down alike (_arrangeClose): the
-- dialog closing itself (a tap outside, X, Back: on_close) or one of its
-- buttons closing it. A leaning shelf's books lean again, in one redraw.
-- leanShelf(opts) -> a shelf whose books lean, and a record of each redraw
-- (draws: "up" or "lean", as the books were drawn in it).
local function leanShelf(opts)
    local self = shelf(opts)
    self._drilldown_path = {}
    local st = { lean = true, draws = {} }
    self._spineLean = function(s) return st.lean and not s._arranging end
    self._swapShelvesInPlace = function(s) st.draws[#st.draws + 1] = s:_spineLean() and "lean" or "up" end
    self._showBookDetail = function() end
    function st.drawn() return table.concat(st.draws, " ") end
    return self, st
end
local AB = { { filepath = "A", title = "A" }, { filepath = "B", title = "B" } }

t.test("_arrangeOpen and _arrangeClose: a redraw only when the books change how they stand", function()
    local self, st = leanShelf({})
    eq(self:_arrangeOpen(), true, "leaning books not stood up")
    eq(self:_arrangeOpen(), false, "the other Arrange menu opening stood them up again")
    eq(self:_arrangeClose(), true, "the books not leant again")
    eq(self:_arrangeClose(), false, "put down twice: drawn again for nothing")
    st.lean = false
    eq(self:_arrangeOpen(), false)
    eq(self:_arrangeClose(), false)
    eq(self._arranging, nil)
end)

t.test("Arrange left by Remove from collection: one redraw, and the books lean again", function()
    local self, st = leanShelf({})
    local m = openArrange(self, { filepath = "B", title = "B" }, AB)
    eq(st.drawn(), "up")
    m.press("Remove from collection")
    eq(has("B"), false, "the book stayed in the collection")
    eq(self._arranging, nil, "the shelf plans its books upright from now on")
    eq(st.drawn(), "up lean", "drawn twice, or left upright")
end)

t.test("Arrange left by Edit shelf or Edit: the books lean again, drawn only if they lean", function()
    for _i, button in ipairs({ "Edit shelf", "Book details\xE2\x80\xA6" }) do
        local self, st = leanShelf({})
        local m = openArrange(self, { filepath = "B", title = "B" }, AB)
        m.press(button)
        eq(self._arranging, nil, button .. ": the shelf plans its books upright from now on")
        eq(st.drawn(), "up lean", button)
        -- A shelf whose books stand: nothing to draw again for it.
        self, st = leanShelf({})
        st.lean = false
        m = openArrange(self, { filepath = "B", title = "B" }, AB)
        m.press(button)
        eq(self._arranging, nil, button)
        eq(st.drawn(), "up", button .. ": drawn again for nothing")
    end
end)

t.test("Arrange handing over to a piece's menu keeps the books upright", function()
    local self, st = leanShelf({})
    local at_open
    self._shelfPieceAt = function(_s, pos) if pos.x >= 200 then return { id = "p1" } end end
    self._spineModuleMenu = function(s) at_open = s._arranging; return {} end
    local m = openArrange(self, { filepath = "B", title = "B" }, AB)
    eq(m.on("tap", 3), true, "the piece's menu did not open")
    eq(at_open, true, "the piece's menu opened on a shelf leaning again")
    eq(self._arranging, true)
    eq(self._tap_selected_fp, nil, "the book was not put down")
    eq(st.drawn(), "up up", "the books leaned between the two menus")
    -- A piece whose menu does not open after all: Arrange is left.
    self, st = leanShelf({})
    self._shelfPieceAt = function(_s, pos) if pos.x >= 200 then return { id = "p1" } end end
    self._spineModuleMenu = function() return nil end
    m = openArrange(self, { filepath = "B", title = "B" }, AB)
    m.on("tap", 3)
    eq(self._arranging, nil, "the books stay upright with no menu open")
    eq(st.draws[#st.draws], "lean")
end)

-- The real methods (lib/bookshelf_widget.lua), each as a method of the
-- shelf here.
local function method(name, args)
    local body = MSRC:match("\nfunction BookshelfWidget:" .. name .. "%(" .. args:gsub("%W", "%%%0") .. "%)\n(.-)\nend\n")
    assert(body, name .. " moved")
    local code = "local self" .. (args ~= "" and (", " .. args) or "") .. " = ...\n" .. body
    local env = setmetatable({}, { __index = _G })
    local f
    if _G.setfenv then f = assert(loadstring(code, name)); setfenv(f, env)
    else f = assert(load(code, name, "t", env)) end
    return f
end
local REAL = {
    _spineStep             = method("_spineStep", "direction"),
    _setSpineCursor        = method("_setSpineCursor", "cursor, skip"),
    _spineSkip             = method("_spineSkip", ""),
    _spineListKey          = method("_spineListKey", ""),
    _spineHist             = method("_spineHist", ""),
    _goToItem              = method("_goToItem", "cursor, place"),
    _spineFollowPage       = method("_spineFollowPage",
        "items, all_items, total_hint, view, content_w, shelf_h, n_rows, turning, ahead"),
    _composeFollowing      = method("_composeFollowing", "follow, compose"),
    _spineModuleOnPage     = method("_spineModuleOnPage", "id"),
    _spineModulePageStart  = method("_spineModulePageStart", "id"),
    _planPageBooks         = method("_planPageBooks", "plan"),
}

-- A pinned piece's Arrange menu (lib/bookshelf_widget.lua), run for real:
-- the modules it asks for are stand-ins, and each dialog shown is one of
-- its own, closing as lib/bookshelf_page_dialog does.
local pieceMenu
do
    local body = MSRC:match("\nfunction BookshelfWidget:_spineModuleMenu%(entry[^)]*%)\n(.-)\nend\n")
    assert(body, "_spineModuleMenu moved")
    local env = setmetatable({
        UIManager = { close = function() end, show = function() end, setDirty = function() end,
                      isWidgetShown = function() return true end,
                      nextTick = function(_u, fn) fn() end },
        Screen = { getWidth = function() return 600 end, scaleBySize = function(_s, n) return n end },
        _ = function(s) return s end,
    }, { __index = _G })
    local code = "local self, entry, how = ...\n" .. body
    if _G.setfenv then pieceMenu = assert(loadstring(code, "_spineModuleMenu")); setfenv(pieceMenu, env)
    else pieceMenu = assert(load(code, "_spineModuleMenu", "t", env)) end
end
local function piece(id, after) return { id = id, module = "ornament", ornament = "x/Cup.png", after = after } end
local shown
-- withPieceMenu(fn): fn run with the piece menu's modules stood in, put
-- back after.
local function withPieceMenu(fn)
    local stand = {
        ["lib/bookshelf_start_menu_modules"] = { get = function() return { title = "Ornament" } end,
                                                 notifyRemoved = function() end },
        ["lib/bookshelf_hero_modules"] = {},
        ["lib/bookshelf_module_card"] = { rows = function() return {} end },
        ["lib/bookshelf_module_grid_session"] = { PAGE_PREV = "pp", PAGE_NEXT = "pn", CHEV_LEFT = "<", CHEV_RIGHT = ">" },
        ["lib/bookshelf_ornaments"] = { listAll = function() return { { name = "x/Cup.png" } } end,
                                        displayName = function() return "Cup" end },
        ["lib/bookshelf_ornament_menu"] = { show = function() end },
        ["lib/bookshelf_page_dialog"] = { show = function(sp)
            local d = { spec = sp }
            function d:refresh() end
            function d:_dismiss() if sp.on_close then sp.on_close() end end
            function d.handleEvent() return "dialog" end
            shown[#shown + 1] = d
            return d
        end },
    }
    local old = {}
    for k, v in pairs(stand) do old[k] = package.loaded[k]; package.loaded[k] = v end
    shown = {}
    local ok, err = pcall(fn)
    for k in pairs(stand) do package.loaded[k] = old[k] end
    if not ok then error(err, 0) end
end
-- tapAt(d, k): a tap on the slot of the k-th thing on the page, as openArrange's.
local function tapAt(d, k)
    local pos = { x = (k - 1) * 100 + 50, y = 50 }
    function pos.intersectWith(p, r) return r ~= nil and p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h end
    return d:handleEvent({ handler = "onGesture", args = { { ges = "tap", pos = pos } } })
end
-- pieceShelf(lean) -> a leaning shelf (or one whose books stand) with two
-- pinned pieces, p1 drawn in the third slot and p2 in the fourth, and its record.
local function pieceShelf(lean)
    local self, st = leanShelf({ mods = { piece("p1", 2), piece("p2", 3) } })
    st.lean = lean
    self._spineModulePageMove = function() return nil end
    self._spineModuleMenu = pieceMenu
    self._spineModuleOnPage = REAL._spineModuleOnPage
    self._spineModulePageStart = REAL._spineModulePageStart
    self._shelfPieceAt = function(_s, pos)
        if pos.x >= 300 then return piece("p2", 3) elseif pos.x >= 200 then return piece("p1", 2) end
    end
    return self, st
end

t.test("a piece's Arrange menu stands the books up too, and every way out leans them again", function()
    withPieceMenu(function()
        local self, st = pieceShelf(true)
        assert(self:_spineModuleMenu(piece("p1", 2)), "the piece's menu did not open")
        eq(self._arranging, true, "the books lean while a piece is moved among them")
        eq(st.drawn(), "up", "the shelf was not drawn again upright")
        -- Another piece's menu from this one: the books stay as they are.
        eq(tapAt(shown[1], 4), true, "the other piece's menu did not open")
        eq(#shown, 2)
        eq(self._arranging, true)
        eq(st.drawn(), "up", "drawn again between two pieces' menus")
        -- A tap outside, X or Back.
        shown[2]:_dismiss()
        eq(self._arranging, nil)
        eq(st.drawn(), "up lean")
        -- A shelf whose books stand: nothing to draw again, either way.
        self, st = pieceShelf(false)
        self:_spineModuleMenu(piece("p1", 2))
        shown[#shown]:_dismiss()
        eq(self._arranging, nil)
        eq(st.drawn(), "", "drawn again for nothing")
        -- Edit shelf, and Edit: the ornament's own menu, which is no Arrange
        -- menu (its X never comes back here).
        for _i, button in ipairs({ "Edit shelf", "Edit" }) do
            self, st = pieceShelf(true)
            self:_spineModuleMenu(piece("p1", 2))
            press(shown[#shown].spec.page(), button)
            eq(self._arranging, nil, button .. ": the shelf plans its books upright from now on")
            eq(st.drawn(), "up lean", button)
        end
    end)
end)

t.test("a piece's menu: Remove ornament leans the books again in the one redraw it has", function()
    withPieceMenu(function()
        local self, st = pieceShelf(true)
        -- As lib/bookshelf_widget: the list rewritten, then the shelf drawn again.
        self._changeShelfModule = function(s, id, fn)
            local l = tabs[2].shelf_modules
            for i, m in ipairs(l) do if m.id == id then fn(l, i); break end end
            s:_swapShelvesInPlace()
        end
        self:_spineModuleMenu(piece("p1", 2))
        press(shown[1].spec.page(), "Remove ornament")
        eq(#tabs[2].shelf_modules, 1, "the piece is still pinned")
        eq(self._arranging, nil)
        eq(st.drawn(), "up lean", "drawn twice, or upright")
    end)
end)

-- The controller's ruling: from a book's Arrange menu to a piece's and back
-- the shelf is not planned again leaning in between, so its books do not
-- shift under the reader twice.
t.test("book menu > piece menu > book menu: the books stay upright all the way", function()
    withPieceMenu(function()
        local self, st = pieceShelf(true)
        local m = openArrange(self, { filepath = "B", title = "B" }, AB)
        package.loaded["lib/bookshelf_page_dialog"] = { show = function(sp)
            local d = { spec = sp }
            function d:refresh() end
            function d:_dismiss() if sp.on_close then sp.on_close() end end
            function d.handleEvent() return "dialog" end
            shown[#shown + 1] = d
            return d
        end }
        eq(m.on("tap", 3), true, "the piece's menu did not open")
        eq(#shown, 1)
        eq(self._arranging, true)
        -- A tap on a book: its Arrange menu, that book picked up.
        eq(tapAt(shown[1], 1), true, "the book's Arrange menu did not open")
        eq(#shown, 2)
        eq(self._tap_selected_fp, "A")
        eq(self._arranging, true)
        eq(st.drawn(), "up up up", "the books leaned between the menus")
        -- Closed at last: one redraw, the book put down and the books leaning.
        shown[2]:_dismiss()
        eq(self._arranging, nil)
        eq(st.drawn(), "up up up lean")
    end)
end)

-- Untidy shelf > Leaning books: a leaning page holds fewer books than the
-- same page with them standing, as they stand while Arrange is open. A book
-- or piece set down in one of the places only the standing page has is over
-- the page's end once the books lean again: the page follows it there, in
-- the one compose that leans them (_spineFollowPage), not in a second one.

-- composeShelf(spec) -> a leaning shelf whose every compose is counted, and
-- its record. Its list is spec.names (default A to F; "pN" a pinned piece,
-- spec.mods its modules), and a page holds spec.per of it, standing (up)
-- or leaning (default 3 and 2): standing A B C | D E F, leaning A B | C D |
-- E F. A compose is _swapShelvesInPlace as lib/bookshelf_widget runs it: the
-- list fetched, the page cut at the cursor, the REAL follow hook, then the
-- page planned (the hook's plan taken when it hands one over) and what the
-- rows build leaves behind written. spec.window: the list comes back as a
-- window from the cursor to its end (Spines search results past page 1),
-- with spec.total as the source's count. spec.live: the list is made again
-- at each fetch from the collection's books and the shelf's modules as they
-- now stand (ShelfModules.insertItems), so a move or a new piece shows. A
-- module that is not a pinned piece takes its width (w) of a page's places.
-- st counts composes, fetches, page plans, page maps (and whether the books
-- leaned for each), full rebuilds, and the list fetches made outside a
-- compose (cached); st.per can be changed (a look widening a book).
local function composeShelf(spec)
    spec = spec or {}
    local names = spec.names or { "A", "B", "C", "D", "E", "F" }
    local books, list = {}, {}
    for i, n in ipairs(names) do
        if n:match("^p%d") then
            for _j, m in ipairs(spec.mods or {}) do if m.id == n then list[i] = { shelf_module = m } end end
        else
            list[i] = { filepath = n, title = n }
            books[#books + 1] = n
        end
    end
    local self, st = leanShelf({ books = books, mods = spec.mods })
    for k, f in pairs(REAL) do self[k] = f end
    st.lean = spec.lean ~= false
    local per = spec.per or { up = 3, lean = 2 }
    st.per = per
    local VIEW = spec.live and 100 or #list
    st.list = list
    local book_of = {}
    for _i, it in ipairs(list) do if it.filepath then book_of[it.filepath] = it end end
    local function relist()
        local items = {}
        for i, n in ipairs(coll) do
            book_of[n] = book_of[n] or { filepath = n, title = n }
            items[i] = book_of[n]
        end
        local now = require("lib/bookshelf_shelf_modules").insertItems(items, tabs[2].shelf_modules)
        for i = #list, 1, -1 do list[i] = nil end
        for i, it in ipairs(now) do list[i] = it end
        self._total_items = #list
    end
    -- What a page holds from items[from]: as many as fill its places.
    local function cost(it)
        local m = it.shelf_module
        return (m and m.module ~= "ornament") and math.max(1, tonumber(m.w) or 1) or 1
    end
    local function fit(items, from, n)
        local used, k = 0, 0
        for i = from, #items do
            local c = cost(items[i])
            if k > 0 and used + c > n then break end
            used, k = used + c, k + 1
        end
        return k
    end
    function st.reset()
        st.composes, st.fetches, st.plans, st.maps, st.rebuilt, st.cached = 0, 0, 0, 0, 0, 0
        st.map_lean, st.draws, st.follows = {}, {}, {}
    end
    self._cursor = spec.cursor or 1
    self._total_items = spec.total or #list
    self._viewSize = function() return VIEW end
    self._isSpineMode = function() return true end
    self._syncPageFromCursor = function(s) s.page = s._cursor end
    self._askDirections = function() end
    self._takeFetchedPage = function(s, all, hint, view)
        s:_syncPageFromCursor()
        local items = {}
        if hint then
            items = all
        else
            for i = 0, (view or VIEW) - 1 do items[i + 1] = all[s._cursor + i] end
        end
        s._page_items = items
        return items
    end
    local function window(s)
        local w = {}
        for i = s._cursor, #list do w[#w + 1] = list[i] end
        return w
    end
    -- The list as the shelf fetches it. A compose fetches it once; anything
    -- else that does (the edge rule's in _curatedShow) is counted apart.
    local function fetch(s)
        if spec.live then relist() end
        if spec.window then return window(s), spec.total or #list end
        return list, nil
    end
    self._spineCachedFetch = function(s)
        st.cached = st.cached + 1
        return fetch(s)
    end
    self._spinePagePlan = function(s, items)
        st.plans = st.plans + 1
        local n = fit(items, 1, per[s:_spineLean() and "lean" or "up"])
        local entries = {}
        for i = 1, math.min(n, #items) do
            entries[i] = { book = items[i], shelf_module = items[i].shelf_module }
        end
        return { entries = entries, rows = { { first = 1, last = #entries } }, shown = #entries,
                 next_item = items[n + 1] and (n + 1) or nil, next_skip = 0 }, { gap = 0 }
    end
    self._spinePageFirsts = function(s, build)
        if build then
            st.maps = st.maps + 1
            st.map_lean[#st.map_lean + 1] = s:_spineLean()
        end
        local n, out, c = per[s:_spineLean() and "lean" or "up"], {}, 1
        while c <= #list do
            out[#out + 1] = c
            c = c + math.max(1, fit(list, c, n))
        end
        return out
    end
    self._swapShelvesInPlace = function(s)
        st.composes = st.composes + 1
        st.follows[#st.follows + 1] = s._spine_follow or false
        st.draws[#st.draws + 1] = s:_spineLean() and "lean" or "up"
        st.fetches = st.fetches + 1
        local all, hint = fetch(s)
        local items = s:_takeFetchedPage(all, hint, VIEW)
        items = s:_spineFollowPage(items, all, hint, VIEW, 600, 100, 2, false, false)
        local h = s._spine_plan_handoff
        s._spine_plan_handoff = nil
        local plan
        if h and h.items == items and h.cursor == s._cursor and h.skip == s:_spineSkip()
                and h.page == s.page then
            plan = h.plan
        else
            plan = s:_spinePagePlan(items, 600, 100, 2)
        end
        s._spine_shown = plan.shown
        s._spine_next_item, s._spine_next_skip = plan.next_item, plan.next_skip or 0
        s._spine_page_books = (s:_planPageBooks(plan))
    end
    -- A whole rebuild (as the old followers made) is counted apart.
    self._rebuild = function(s)
        st.rebuilt = st.rebuilt + 1
        s:_swapShelvesInPlace()
    end
    self._shelfModuleOwner = function(s) return { refresh = function() s:_swapShelvesInPlace() end } end
    self._spineModuleMenu = pieceMenu
    self._spineModulePageMove = function() return nil end
    self._shelfPieceAt = function() return nil end
    st.reset()
    self:_swapShelvesInPlace()       -- the page on screen
    st.reset()
    return self, st
end
local function hist(self)
    local h = self._spine_hist and self._spine_hist[#self._spine_hist]
    return h and (h.c .. ":" .. h.s) or "-"
end
local function bookOf(st, fp) for _i, it in ipairs(st.list) do if it.filepath == fp then return it end end end
-- arrangeOn(self, st, fp) -> Arrange opened on that book, and the counts
-- started afresh.
local function arrangeOn(self, st, fp)
    local m = openArrange(self, bookOf(st, fp), self._spine_page_books)
    assert(m, "Arrange did not open")
    eq(st.composes, 1, "Arrange opened in other than one compose")
    eq(st.drawn(), "up")
    eq(st.maps, 0)
    assert(self:_bookOnPage(fp), fp .. " is not on the standing page")
    st.reset()
    return m
end

-- 1-4
t.test("Arrange opens on a leaning shelf: one compose, standing", function()
    local self, st = composeShelf()
    arrangeOn(self, st, "B")
end)

t.test("Arrange closes on a book the leaning page holds: one compose, cursor kept", function()
    local self, st = composeShelf()
    local m = arrangeOn(self, st, "B")
    m.close()
    eq(st.composes, 1)
    eq(st.plans, 1, "the page was planned again after the follow's plan")
    eq(self._cursor, 1)
    eq(self:_spineSkip(), 0)
    eq(#(self._spine_hist or {}), 0, "a page that stayed was pushed onto the history")
    eq(st.drawn(), "lean")
end)

t.test("Arrange closes on a book over the leaning page's end: one compose, on its page", function()
    local self, st = composeShelf()
    local m = arrangeOn(self, st, "C")
    m.close()
    eq(st.composes, 1, "the shelf was composed again to follow the book")
    eq(st.fetches, 1)
    eq(st.cached, 0, "the list was fetched outside the compose")
    eq(st.plans, 2)
    eq(st.maps, 0)
    eq(self._cursor, 3)
    eq(hist(self), "1:0", "a back swipe does not return to the page left")
    assert(self:_bookOnPage("C"), "the book set down is off the page")
    eq(st.drawn(), "lean")
end)

t.test("Arrange closes on a book two pages over the leaning page's end: still one compose", function()
    local self, st = composeShelf({ per = { up = 5, lean = 2 } })
    local m = arrangeOn(self, st, "E")
    m.close()
    eq(st.composes, 1)
    eq(st.plans, 3)
    eq(st.maps, 0)
    eq(self._cursor, 5)
    assert(self:_bookOnPage("E"), "the book set down is off the page")
end)

-- 5-6
t.test("Edit shelf and Edit, the book over the end: one compose, then the editor", function()
    for _i, button in ipairs({ "Edit shelf", "Book details\xE2\x80\xA6" }) do
        local self, st = composeShelf()
        local at
        local real = package.loaded["lib/bookshelf_chip_editor"].editTab
        package.loaded["lib/bookshelf_chip_editor"].editTab = function() at = st.composes end
        self._showBookDetail = function() at = st.composes end
        local m = arrangeOn(self, st, "C")
        m.press(button)
        package.loaded["lib/bookshelf_chip_editor"].editTab = real
        eq(st.composes, 1, button)
        eq(self._cursor, 3, button .. " left the book off the page")
        eq(at, 1, button .. ": the editor opened before the shelf was drawn")
    end
end)

t.test("Remove from collection: one compose, nothing followed", function()
    local self, st = composeShelf()
    local m = arrangeOn(self, st, "C")
    m.press("Remove from collection")
    eq(st.composes, 1)
    eq(st.plans, 1)
    eq(st.follows[1], false, "a book taken off the shelf was followed")
    eq(self._cursor, 1)
end)

-- 7
t.test("search results past page 1: the fallen book is followed inside the window", function()
    -- A window from the cursor to the list's end, as Spines search results
    -- come back past page 1: D E F standing, D E leaning.
    local self, st = composeShelf({ window = true, cursor = 4, total = 6 })
    local m = arrangeOn(self, st, "F")
    m.close()
    eq(st.composes, 1)
    eq(st.fetches, 1)
    eq(st.cached, 0, "the follow fetched the window again")
    eq(self._cursor, 6, "the book was not followed forward")
    eq(hist(self), "4:0")
    assert(self:_bookOnPage("F"), "the book set down is off the page")
    -- A window that stops short of the list's end is not followed.
    self, st = composeShelf({ window = true, cursor = 4, total = 9 })
    m = arrangeOn(self, st, "F")
    m.close()
    eq(st.composes, 1)
    eq(self._cursor, 4)
    eq(#(self._spine_hist or {}), 0)
end)

-- 8-11: a pinned piece's menu. A B p1 C p2 D: the standing page holds the
-- first five, the leaning page the first four (p2 starts the page after).
local function pieceCompose(spec)
    spec = spec or {}
    spec.names = spec.names or { "A", "B", "p1", "C", "p2", "D" }
    spec.mods = spec.mods or { piece("p1", 2), piece("p2", 3) }
    spec.per = spec.per or { up = 5, lean = 4 }
    return composeShelf(spec)
end

t.test("a piece's menu opens on a leaning shelf: one compose, standing", function()
    withPieceMenu(function()
        local self, st = pieceCompose()
        assert(self:_spineModuleMenu(piece("p2", 3)), "the piece's menu did not open")
        eq(st.composes, 1)
        eq(st.drawn(), "up")
    end)
end)

t.test("a piece's menu closes on a piece the leaning page holds: one compose, no map, no rebuild", function()
    withPieceMenu(function()
        local self, st = pieceCompose()
        self:_spineModuleMenu(piece("p1", 2))
        st.reset()
        shown[#shown]:_dismiss()
        eq(st.composes, 1)
        eq(st.maps, 0)
        eq(st.rebuilt, 0)
        eq(self._cursor, 1)
        eq(st.drawn(), "lean")
    end)
end)

t.test("a piece's menu closes on a piece over the leaning page's end: one rows-only compose", function()
    withPieceMenu(function()
        local self, st = pieceCompose()
        self:_spineModuleMenu(piece("p2", 3))
        st.reset()
        shown[#shown]:_dismiss()
        eq(st.composes, 1)
        eq(st.rebuilt, 0, "a whole rebuild to follow the piece")
        eq(st.maps, 0, "the whole shelf planned to follow the piece")
        eq(self._cursor, 5)
        eq(hist(self), "1:0")
        eq(st.drawn(), "lean")
    end)
end)

t.test("every way out of a piece's menu follows in one compose", function()
    withPieceMenu(function()
        -- A module that is not a pinned piece (a clock) has Settings and
        -- Style where a piece has Swap and Remove; a piece's Edit is Adjust
        -- ornament (its own ornament menu).
        local clock = { id = "p2", module = "clock", after = 3 }
        local Mods = package.loaded["lib/bookshelf_start_menu_modules"]
        Mods.get = function(name)
            if name == "clock" then return { title = "Clock", show_settings = function() end } end
            return { title = "Ornament" }
        end
        package.loaded["lib/bookshelf_hero_modules"]._ctx = function() return {} end
        package.loaded["lib/bookshelf_hero_modules"].adopt = function(m) return m end
        package.loaded["lib/bookshelf_module_card"].rows = function(def)
            return def and def.title == "Clock" and { {} } or {}
        end
        local had_style = package.loaded["lib/bookshelf_module_card_menu"]
        package.loaded["lib/bookshelf_module_card_menu"] = { show = function() end }
        local ways = {
            X = function() shown[#shown]:_dismiss() end,
            ["Edit shelf"] = function() press(shown[#shown].spec.page(), "Edit shelf") end,
            ["Edit (Adjust ornament)"] = function() press(shown[#shown].spec.page(), "Edit") end,
            Settings = function() press(shown[#shown].spec.page(), "Settings") end,
            Style = function() press(shown[#shown].spec.page(), "Style") end,
        }
        local ok, err = pcall(function()
            for name, out in pairs(ways) do
                local m = (name == "Settings" or name == "Style") and clock or piece("p2", 3)
                local self, st = pieceCompose({ mods = { piece("p1", 2), m } })
                self:_spineModuleMenu(m)
                st.reset()
                out()
                eq(self._arranging, nil, name)
                eq(st.composes, 1, name)
                eq(st.rebuilt, 0, name)
                eq(self._cursor, 5, name .. " left the piece off the page")
            end
        end)
        package.loaded["lib/bookshelf_module_card_menu"] = had_style
        if not ok then error(err, 0) end
    end)
end)

-- 12-13
t.test("Pin here, the piece on the page: one compose, standing", function()
    withPieceMenu(function()
        local self, st = composeShelf()
        tabs[2].shelf_modules = {}
        method("_pinOrnament", "entry, piece")(self, { name = "x/Vase.png" }, { pin_after_idx = 1 })
        eq(#shown, 1, "the piece's menu did not open")
        eq(st.composes, 1)
        eq(st.rebuilt, 0)
        eq(st.drawn(), "up")
    end)
end)

t.test("Add module: one compose", function()
    withPieceMenu(function()
        local had = package.loaded["lib/bookshelf_hero_modules_edit"]
        package.loaded["lib/bookshelf_hero_modules_edit"] = { showAdd = function(_bw, _x, done)
            done({ type = "module", module = "ornament", ornament = "x/Cup.png" })
        end }
        local ok, err = pcall(function()
            local self, st = composeShelf()
            method("_addSpineModule", "pick")(self)
            eq(#shown, 1, "the new module's menu did not open")
            eq(st.composes, 1)
            eq(st.drawn(), "up")
        end)
        package.loaded["lib/bookshelf_hero_modules_edit"] = had
        if not ok then error(err, 0) end
    end)
end)

-- 14
t.test("editor > Modules > a module off the page: the leaning map's page, then one compose", function()
    withPieceMenu(function()
        -- A B C D p1 E, leaning A B | C D | p1 E: p1 is on the third page.
        local spec = function(o)
            o.names, o.mods = { "A", "B", "C", "D", "p1", "E" }, { piece("p1", 4) }
            return o
        end
        local self, st = composeShelf(spec({}))
        assert(self:_spineModuleMenu(piece("p1", 4), { show = true }), "the piece's menu did not open")
        eq(st.maps, 1)
        eq(st.map_lean[1], true, "the page was chosen from a standing map")
        eq(self._cursor, 5)
        eq(st.composes, 1)
        eq(st.rebuilt, 0, "a whole rebuild to show the module")
        eq(st.drawn(), "up")
        -- On the page: no map; a leaning shelf stands up, one that does not
        -- lean has nothing to draw.
        self, st = composeShelf({ names = { "A", "p1", "B", "C", "D", "E" }, mods = { piece("p1", 1) } })
        self:_spineModuleMenu(piece("p1", 1), { show = true })
        eq(st.maps, 0)
        eq(st.composes, 1)
        self, st = composeShelf({ names = { "A", "p1", "B", "C", "D", "E" }, mods = { piece("p1", 1) }, lean = false })
        self:_spineModuleMenu(piece("p1", 1), { show = true })
        eq(st.maps, 0)
        eq(st.composes, 0, "drawn again for nothing")
        -- Off the page of a shelf that does not lean: A B C | D p1 E.
        self, st = composeShelf(spec({ lean = false }))
        self:_spineModuleMenu(piece("p1", 4), { show = true })
        eq(st.maps, 1)
        eq(self._cursor, 4)
        eq(st.composes, 1)
        eq(st.rebuilt, 0)
    end)
    local ed = io.open("lib/bookshelf_chip_editor.lua"):read("*a")
    assert(ed:find("opts.bw:_spineModuleMenu(m, { show = true })", 1, true),
        "the editor's Modules row does not ask the menu to show its module")
    assert(not ed:find("_spineShowModule", 1, true), "the editor's Modules row composes the shelf before its menu")
end)

-- 15
t.test("a follow leaves nothing behind", function()
    local self, st = composeShelf()
    self:_curatedRedraw({ fp = "C" })
    eq(self._spine_follow, nil)
    eq(self._spine_plan_handoff, nil)
    -- A compose that never reached the follow (a list mode, an empty page)
    -- leaves none behind either.
    local swap = self._swapShelvesInPlace
    self._swapShelvesInPlace = function(s) s._spine_plan_handoff = {} end
    self:_curatedRedraw({ fp = "C" })
    self._swapShelvesInPlace = swap
    eq(self._spine_follow, nil, "a follow outlived its redraw")
    eq(self._spine_plan_handoff, nil, "a handoff outlived its redraw")
    -- An owner gone: the refresh composes nothing.
    self:_composeFollowing({ piece = "p1" }, function() end)
    eq(self._spine_follow, nil)
    eq(self._spine_plan_handoff, nil)
    -- A stray follow reaching a page turn's compose is used up, and nothing moves.
    st.reset()
    self._cursor = 1
    self._spine_follow = { fp = "C" }
    local items = self:_takeFetchedPage(st.list, nil, 6)
    self:_spineFollowPage(items, st.list, nil, 6, 600, 100, 2, true, false)
    eq(self._spine_follow, nil, "a page turn left the follow for the next compose")
    eq(self._cursor, 1)
    eq(st.plans, 0)
end)

-- 21
t.test("the follow runs in every compose and nowhere else", function()
    local function body(name)
        local b = MSRC:match("\nfunction BookshelfWidget:" .. name .. "%(.-%)\n(.-)\nend\n")
        assert(b, name .. " moved")
        return b
    end
    for _i, name in ipairs({ "_pageCompose", "_rebuild" }) do
        local b = body(name)
        local cut = b:find("self:_takeFetchedPage(", 1, true)
        local hook = b:find("self:_spineFollowPage(", 1, true)
        local key = b:find("self:_pageCacheKey(", 1, true)
        assert(cut and hook and key, name .. ": the cut, the follow or the page key is missing")
        assert(cut < hook and hook < key, name .. ": the follow runs before the cut or after the page key")
    end
    assert(body("_pageCompose"):find("self:_spineFollowPage%([^)]*turning, ahead%)"),
        "a page turn's compose does not tell the follow it is one")
    local h = body("_spineFollowPage")
    local first = h:find("return", 1, true)
    local used = h:find("self._spine_follow = nil", 1, true)
    assert(used and used < first, "a follow can outlive the compose that met it")
end)

-- Commit 2: the older paths, which drew the shelf and then turned the page
-- in a second compose (or a whole rebuild).
-- liveShelf(mods[, o]) -> composeShelf over A to H, its list following its
-- modules (spec.live), the books standing three a page: A B C | D E F | G H.
local function liveShelf(mods, o)
    o = o or {}
    local self, st = composeShelf({ names = { "A", "B", "C", "D", "E", "F", "G", "H" }, mods = mods,
                                    live = true, lean = o.lean == true, cursor = o.cursor })
    self._spineLiesFlatAt = function() return nil end
    self._spineModuleNextPage = function() return nil end
    self._spineModulePageMove = method("_spineModulePageMove", "id, dir")
    self._changeShelfModule = method("_changeShelfModule", "id, fn, follow, later")
    return self, st
end
-- openPiece(self, st, id) -> the piece's menu open, its page as it stands,
-- and the counts started afresh.
local function openPiece(self, st, id)
    local m
    for _i, x in ipairs(tabs[2].shelf_modules) do if x.id == id then m = x end end
    assert(self:_spineModuleMenu(m), "the piece's menu did not open")
    local pg = shown[#shown].spec.page()
    st.reset()
    return pg
end
local function pressIcon(pg, icon)
    for _i, b in ipairs(pg.blocks or {}) do
        for _j, it in ipairs(b.items or {}) do if it.icon == icon then return it.callback() end end
    end
    error("no button " .. icon)
end
local function withBrowser(fn)
    local had = package.loaded["lib/bookshelf_ornament_browser"]
    package.loaded["lib/bookshelf_ornament_browser"] = { show = function(_x, o) o.pick({ name = "x/Bowl.png" }) end }
    local ok, err = pcall(fn)
    package.loaded["lib/bookshelf_ornament_browser"] = had
    if not ok then error(err, 0) end
end

-- 23
t.test("Pin here, the piece pushed over the page's end: one compose, no rebuild", function()
    withPieceMenu(function()
        local self, st = liveShelf(nil, { lean = true })
        st.reset()
        -- Beside C, the standing page's last book: fourth, over its end.
        method("_pinOrnament", "entry, piece")(self, { name = "x/Vase.png" }, { pin_after_idx = 3 })
        eq(#shown, 1, "the piece's menu did not open")
        eq(st.composes, 1)
        eq(st.rebuilt, 0, "a whole rebuild to show the piece")
        eq(st.maps, 0, "the whole shelf planned to follow the piece")
        eq(self._cursor, 4)
        eq(self:_spineModuleOnPage("sm_1"), true, "the piece is not on the page")
        eq(st.drawn(), "up")
    end)
end)

-- 25
t.test("a move past the page's last place: one compose, one fetch", function()
    local self, st = composeShelf({ live = true })
    local m = arrangeOn(self, st, "C")
    self.expired = 0
    m.press("Right")
    runDue()
    eq(order(), "A B D C E F")
    eq(st.composes, 1)
    eq(self.expired, 1, "the list expired twice")
    eq(st.cached, 1, "the edge rule's own fetch")
    eq(st.maps, 1, "the edge rule's own map")
    eq(self._cursor, 4)
    assert(self:_bookOnPage("C"), "the book is not on the page")
end)

-- A shelf takes about half a second to draw on a Kindle: a run of taps is
-- drawn once (lib/bookshelf_settle).
t.test("a run of taps on Right: every one moves the book, the shelf drawn once", function()
    local self, st = composeShelf({ live = true })
    local m = arrangeOn(self, st, "A")
    m.press("Right"); m.press("Right"); m.press("Right"); m.press("Right")
    eq(order(), "B C D E A F")
    eq(st.composes, 0, "drawn between the taps")
    eq(due[1].delay, 0, "a single tap waits for nothing")
    runDue()
    eq(st.composes, 1)
    assert(self:_bookOnPage("A"), "the book is not on the page")
end)

t.test("a run of taps on Size: the menu follows each, the shelf drawn once after", function()
    local self, st = composeShelf({ live = true })
    local m = arrangeOn(self, st, "B")
    local function size()
        for _i, b in ipairs(m.page().blocks) do if b.type == "stepper" and b.seg then return b end end
    end
    for i = 1, 3 do
        local n = m.d.refreshed
        size().on_dec()
        eq(m.d.refreshed, n + 1, "the size in the menu lags behind the tap")
        eq(size().value, (100 - 5 * i) .. "%")
    end
    eq(st.composes, 0, "drawn between the taps")
    eq(#due, 1)
    runDue()
    eq(st.composes, 1)
    -- Closed with a redraw still owed: drawn as the menu goes, and not twice.
    st.reset()
    m = arrangeOn(self, st, "B")
    size().on_inc()
    m.close()
    eq(st.composes, 1)
    eq(#due, 0, "drawn again after the menu closed")
    -- Another book picked up, or the pose changed: its own redraw is enough.
    st.reset()
    m = arrangeOn(self, st, "B")
    size().on_inc()
    size().seg.on_pick("out")
    eq(st.composes, 1)
    eq(#due, 0)
    size().on_inc()
    m.on("tap", 1)
    eq(self._tap_selected_fp, "A")
    eq(st.composes, 2)
    eq(#due, 0)
end)

t.test("a run of taps on a pinned piece's Right: past a book each, one compose", function()
    withPieceMenu(function()
        local self, st = liveShelf({ piece("p1", 1) }, { cursor = 1 })
        local pg = openPiece(self, st, "p1")
        pressIcon(pg, ">"); pressIcon(pg, ">"); pressIcon(pg, ">")
        eq(tabs[2].shelf_modules[1].after, 4)
        eq(st.composes, 0)
        runDue()
        eq(st.composes, 1)
        eq(self:_spineModuleOnPage("p1"), true, "the piece is not on the page")
        -- Closed before it was drawn.
        pressIcon(shown[#shown].spec.page(), "<")
        shown[#shown]:_dismiss()
        eq(st.composes, 2, "the last tap never showed")
        eq(#due, 0)
    end)
end)

-- 26
t.test("Add ornament from a book's Arrange, the piece over the end: one compose", function()
    withBrowser(function()
        local self, st = composeShelf({ live = true })
        local m = arrangeOn(self, st, "C")
        m.press("Add ornament\xE2\x80\xA6")
        local id = tabs[2].shelf_modules and tabs[2].shelf_modules[1] and tabs[2].shelf_modules[1].id
        assert(id, "no piece stood beside the book")
        eq(st.composes, 1)
        eq(st.rebuilt, 0, "a whole rebuild to show the piece")
        eq(self._cursor, 4)
        eq(self:_spineModuleOnPage(id), true, "the piece is not on the page")
    end)
end)

-- 27
t.test("every piece-menu change follows its piece in one compose", function()
    local function start(pg) press(pg, "Start") end
    local function finish(pg) press(pg, "End") end
    local function hold()
        local pos = { x = 50, y = 50 }
        function pos.intersectWith() return false end
        shown[#shown]:handleEvent({ handler = "onGesture", args = { { ges = "hold", pos = pos } } })
    end
    -- name, the shelf's modules, the cursor, the press, then the cursor it
    -- ends on, the maps the follow made and the history's top.
    local cases = {
        { "Right, over the page's end", { piece("p1", 2) }, 1, function(pg) pressIcon(pg, ">") end, 4, 0, "1:0" },
        { "Left, before the page's start", { piece("p1", 3) }, 4, function(pg) pressIcon(pg, "<") end, 1, 1, "-" },
        { "Start, the piece elsewhere", { piece("p1", 4) }, 4, start, 1, 1, "-" },
        { "Start, held where it is", { piece("p1", 1) }, 1, start, 1, 0, "-" },
        { "End, the piece elsewhere", { piece("p1", 1) }, 1, finish, 7, 1, "-" },
        { "End, held where it is", { piece("p1", 6) }, 7, finish, 7, 0, "-" },
        { "Page on", { piece("p1", 1) }, 1, function(pg) pressIcon(pg, "pn") end, 3, 0, "-" },
        { "Width +, at the page's end", { { id = "p1", module = "clock", after = 2, w = 1 } }, 1, function(pg)
            for _i, b in ipairs(pg.blocks) do if b.type == "stepper" then return b.on_inc() end end
            error("no Width")
        end, 3, 0, "1:0" },
        { "Swap ornament", { piece("p1", 2) }, 1, function(pg) press(pg, "Swap ornament\xE2\x80\xA6") end, 1, 0, "-" },
        { "Add ornament", { piece("p1", 2) }, 1, function(pg) press(pg, "Add ornament\xE2\x80\xA6") end, 1, 0, "-" },
        { "long-press swap", { piece("p1", 1), piece("p2", 5) }, 1, hold, 7, 0, "4:0" },
    }
    withPieceMenu(function() withBrowser(function()
        for _i, c in ipairs(cases) do
            local name = c[1]
            local self, st = liveShelf(c[2], { cursor = c[3] })
            self._shelfPieceAt = function() return { id = "p2" } end
            eq(self._cursor, c[3], name)
            local pg = openPiece(self, st, "p1")
            c[4](pg)
            runDue()
            eq(st.composes, 1, name)
            eq(st.rebuilt, 0, name .. ": a whole rebuild")
            eq(st.maps, c[6], name .. ": maps")
            eq(self._cursor, c[5], name .. ": the page")
            eq(self:_spineModuleOnPage("p1"), true, name .. ": the piece is not on the page")
            eq(hist(self), c[7], name .. ": history")
            eq(self._spine_follow, nil, name)
        end
    end) end)
end)

-- The follow's page-map branch: a jump to the page that starts with the
-- cursor's own item, the cursor partway through its run (a skip): the page
-- starts at the run's start again, not left where the skip hid the piece.
t.test("a jump onto the cursor's own item from partway through its run drops the skip", function()
    -- Two a page: A B | p1 C | D E, the map's starts 1, 3, 5.
    local self, st = composeShelf({ names = { "A", "B", "p1", "C", "D", "E" }, mods = { piece("p1", 2) },
                                    per = { up = 2, lean = 2 }, lean = false })
    local plan = self._spinePagePlan
    -- From partway through the run at 3 the page does not show p1.
    self._spinePagePlan = function(s, items, ...)
        local p, o = plan(s, items, ...)
        if s:_spineSkip() > 0 then
            for i, e in ipairs(p.entries) do if e.shelf_module then p.entries[i] = { book = { filepath = "x" } } end end
        end
        return p, o
    end
    self:_setSpineCursor(3, 2)
    st.reset()
    self:_composeFollowing({ piece = "p1", jump = true }, function() self:_swapShelvesInPlace() end)
    eq(st.composes, 1)
    eq(st.maps, 1)
    eq(self._cursor, 3)
    eq(self:_spineSkip(), 0, "left partway through the run, the piece hidden")
    eq(self:_spineModuleOnPage("p1"), true)
end)

-- 28
t.test("no caller of the old followers is left", function()
    local files = io.popen("ls lib/*.lua lib/*/*.lua 2>/dev/null")
    local n = 0
    for f in files:lines() do
        n = n + 1
        local src = io.open(f):read("*a")
        for _j, name in ipairs({ "_spineShowModule(", "_spineFollowModule(", "_spineShowFrom(", "followBook(" }) do
            assert(not src:find(name, 1, true), f .. " still calls " .. name)
        end
    end
    files:close()
    assert(n > 10, "lib/ not read")
end)

-- 29: a swipe in Arrange turns the page with the book still lifted (the
-- turn keeps the selection while arranging); onto the book's page it is
-- that one turn, not a turn and then a redraw.
t.test("an Arrange swipe onto the book's page draws once", function()
    local self, st = composeShelf({ live = true })
    local m = arrangeOn(self, st, "B")
    self.expired = 0
    local during = {}
    local function turn(s)
        st.composes = st.composes + 1
        during[#during + 1] = tostring(s._tap_selected_fp)
    end
    self._paginateNext, self._paginatePrev = turn, turn
    eq(m.on("swipe", 3, "west"), true, "the swipe did not turn the page")
    eq(m.on("swipe", 3, "east"), true, "the swipe did not turn the page")
    eq(st.composes, 2, "a turn and then a redraw")
    eq(self.expired, 0, "the list expired to draw the turned page again")
    eq(table.concat(during, ","), "B,B", "the book was put down for the turn")
    local src = MSRC
    for _i, name in ipairs({ "_paginateNext", "_paginatePrev" }) do
        local body = src:match("\nfunction BookshelfWidget:" .. name .. "%(%)\n(.-)\nend\n")
        assert(body, name .. " moved")
        assert(body:find("if not self._arranging then self._tap_selected_fp = nil end", 1, true),
            name .. " puts the lifted book down")
        assert(not body:find("\n    self._tap_selected_fp = nil", 1, true), name .. " puts the lifted book down")
    end
end)

t.test("a book set down at the page's end stays in sight when the books lean again", function()
    local self, st = composeShelf()
    local m = openArrange(self, bookOf(st, "C"), self._spine_page_books)
    assert(self:_bookOnPage("C"), "C is not on the standing page")
    m.close()
    eq(self._cursor, 3, "the page did not follow the book over its end")
    assert(self:_bookOnPage("C"), "the book set down is off the page")
    eq(st.drawn(), "up lean")
    -- B, still on the leaning page: left where it is, drawn once.
    self, st = composeShelf()
    m = openArrange(self, bookOf(st, "B"), self._spine_page_books)
    m.close()
    eq(self._cursor, 1, "the page turned away from a book still on it")
    eq(st.drawn(), "up lean", "drawn again for nothing")
end)

t.test("a piece set down at the page's end stays in sight when the books lean again", function()
    withPieceMenu(function()
        local self, st = pieceCompose()
        assert(self:_spineModuleMenu(piece("p2", 3)), "the piece's menu did not open")
        shown[#shown]:_dismiss()
        eq(self._cursor, 5, "the page did not follow the piece over its end")
        eq(st.rebuilt, 0)
        eq(st.drawn(), "up lean")
        -- p1, still on the leaning page: left where it is, drawn once.
        self, st = pieceCompose()
        self:_spineModuleMenu(piece("p1", 2))
        shown[#shown]:_dismiss()
        eq(self._cursor, 1, "the page turned away from a piece still on it")
        eq(st.drawn(), "up lean", "drawn again for nothing")
    end)
end)

-- Pin here, or a module added: the piece's menu opens at once, and the books
-- stand under it (_arrangeOpen). Stood up before the shelf is drawn with the
-- piece on it, the shelf is drawn once, not leaning and then standing.
t.test("pinning or adding a piece draws a leaning shelf once, standing", function()
    withPieceMenu(function()
        local function shelfOf()
            local self, st = pieceShelf(true)
            self._shelfModuleOwner = function(s) return { refresh = function() s:_swapShelvesInPlace() end } end
            self._composeFollowing = REAL._composeFollowing
            return self, st
        end
        local self, st = shelfOf()
        method("_pinOrnament", "entry, piece")(self, { name = "x/Vase.png" }, { pin_after_idx = 1 })
        eq(#shown, 1, "the piece's menu did not open")
        eq(self._arranging, true, "the books lean under the piece's menu")
        eq(st.drawn(), "up", "drawn leaning, then standing")
        shown[1]:_dismiss()
        eq(self._arranging, nil)
        eq(st.drawn(), "up lean")
        local had = package.loaded["lib/bookshelf_hero_modules_edit"]
        package.loaded["lib/bookshelf_hero_modules_edit"] = { showAdd = function(_bw, _x, done)
            done({ type = "module", module = "ornament", ornament = "x/Cup.png" })
        end }
        local ok, err = pcall(function()
            self, st = shelfOf()
            method("_addSpineModule", "pick")(self)
            eq(#shown, 2, "the new module's menu did not open")
            eq(self._arranging, true)
            eq(st.drawn(), "up", "drawn leaning, then standing")
        end)
        package.loaded["lib/bookshelf_hero_modules_edit"] = had
        if not ok then error(err, 0) end
    end)
end)

t.test("Arrange on a collection's shelf: moves when it is in its own order, else why", function()
    local self = shelf({})
    self._drilldown_path = {}
    local m = openArrange(self, { filepath = "B", title = "B" }, { { filepath = "A" }, { filepath = "B" } })
    eq(m.texts(), "Start,Page,Left,Right,Page,End,[hint],[pose+size],Remove from collection,Add ornament\xE2\x80\xA6,Book details\xE2\x80\xA6,Edit Mine shelf\xE2\x80\xA6")
    local foot = m.page().blocks
    eq(#foot[#foot].items, 4, "the buttons not one block, two and two")
    self = shelf({ sort = { { key = "title" } } })
    self._drilldown_path = {}
    m = openArrange(self, { filepath = "B", title = "B" }, { { filepath = "A" }, { filepath = "B" } })
    eq(m.texts(), "[why],Sort by collection order,[pose+size],Remove from collection,Add ornament\xE2\x80\xA6,Book details\xE2\x80\xA6,Edit Mine shelf\xE2\x80\xA6")
end)

t.test("Arrange on a sorted shelf: a tap picks up a book, never a box; a swipe turns the page", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    local turned = 0
    self._paginateNext = function() turned = turned + 1 end
    local m = openArrange(self, { filepath = "A", title = "A" },
        { { filepath = "A", title = "A" }, { filepath = "B", title = "B" },
          { filepath = "S", _series_box = true, books = {} }, { filepath = "N", is_opds_nav = true } })
    eq(m.on("tap", 2), true)
    eq(self._tap_selected_fp, "B", "a tap on another book did not pick it up")
    eq(m.title(), "Arrange: B")
    eq(m.on("tap", 3), "dialog", "a series box was picked up")
    eq(m.on("tap", 4), "dialog", "a source's folder was picked up")
    eq(self._tap_selected_fp, "B")
    -- On the picked-up book a swipe does not step it: it turns the page.
    local before = saves
    eq(m.on("swipe", 2, "west"), true)
    eq(turned, 1, "the page did not turn")
    eq(saves, before, "a sorted shelf's book was moved")
    -- A hold swaps nothing on a sorted shelf.
    eq(m.on("hold", 1), "dialog")
    eq(saves, before)
end)

t.test("Arrange on a collection's own order: a swipe on the book steps it", function()
    local self = shelf({})
    self._drilldown_path = {}
    self._curatedShow = function() end
    local m = openArrange(self, { filepath = "B", title = "B" }, { { filepath = "A" }, { filepath = "B" } })
    eq(m.on("swipe", 2, "east"), true)
    eq(table.concat(coll, " "), "A C B D", "a swipe did not step the book")
end)

t.test("Arrange opens only on a plain book of a Spines shelf, and not inside a box set", function()
    local self = shelf({ chip = "home" })
    eq(self:_canArrangeBook({ filepath = "A" }), true)
    eq(self:_canArrangeBook({ filepath = "T", is_folder = true }), false, "a MangaDex title")
    eq(self:_canArrangeBook({ filepath = "id://nav/x", is_opds_nav = true, source_nav = true }), false)
    eq(self:_canArrangeBook({ filepath = "S", _series_box = true }), false)
    eq(self:_canArrangeBook({ filepath = "+", add_subshelf = true }), false)
    self._page_items = { { filepath = "N", is_opds_nav = true }, { filepath = "A" } }
    eq(self:_arrangeTarget().filepath, "A", "a source's folder taken for a book")
    self._inBoxSet = function() return true end
    eq(self:_arrangeTarget(), nil, "inside a box set no look can be set")
    eq(self:_arrangeShelf(), nil)
    -- A collection's shelf opens on one of its own books first.
    self = shelf({})
    self._page_items = { { filepath = "X" }, { filepath = "B" } }
    eq(self:_arrangeTarget().filepath, "B")
    -- Not inside one of its box sets either: Arrange opens there with no
    -- look to set.
    self._inBoxSet = function() return true end
    eq(self:_arrangeTarget(), nil, "a collection's box set: a looks-only Arrange lands on a menu with no looks")
    -- Only what the page shows.
    self = shelf({ chip = "home" })
    self._page_items = { { shelf_module = true, filepath = "M" }, { filepath = "A" } }
    self._spine_shown = 1
    eq(self:_arrangeTarget(), nil, "a book past the page's end")
end)

t.test("a look that pushes the book over the page's end: one compose, on its page", function()
    -- A sorted shelf (no place of its own): A B C | D E F standing.
    local self, st = composeShelf({ lean = false })
    self._curatedPlace = function() return nil end
    self:_curatedShow("C")
    eq(self._cursor, 1, "the page turned with the book still on it")
    eq(st.composes, 1)
    -- C faced out: too wide for page 1 now, which holds A B.
    st.reset()
    st.per.up = 2
    self:_curatedShow("C")
    eq(st.composes, 1, "drawn, looked at and drawn again")
    eq(st.fetches, 1)
    eq(st.cached, 0, "the list fetched again to follow the book")
    eq(self._cursor, 3, "the page did not follow the book")
    eq(hist(self), "1:0", "not turned as a swipe turns")
    eq(self._tap_selected_fp, "C")
end)

-- A group's run cut by a page break (a big author, a MangaDex title with
-- series boxes off): the page holds only some of its books.
t.test("a run cut by a page break: only its books drawn here count as on the page", function()
    local self = shelf({ chip = "home" })
    local v = {}
    for i = 1, 6 do v[i] = { filepath = "V" .. i, title = "Vol. " .. i } end
    local g = { filepath = "G", is_folder = true, books = v }
    -- Page 2 starts partway through G: V1 and V2 stood on page 1.
    self._page_items = { g }
    self._spine_page_books = { v[3], v[4], v[5], v[6] }
    eq(self:_arrangeTarget().filepath, "V3", "opened on a book drawn on the page before")
    eq(self:_bookOnPage("V1"), nil)
    -- A page ending partway through G: A, then V1 and V2; V2 picked out.
    self._page_items = { { filepath = "A" }, g }
    self._spine_page_books = { { filepath = "A" }, v[1], v[2] }
    self._spine_shown = 1
    self._tap_selected_fp = "V2"
    eq(self:_arrangeTarget(true).filepath, "V2", "the book picked out passed over")
end)

t.test("a book in a run cut by the page's end: held only while the page draws it", function()
    local self = shelf({ chip = "home" })
    self._planPageBooks = REAL._planPageBooks
    local v = { { filepath = "V1" }, { filepath = "V2" }, { filepath = "V3" } }
    local entries = { { book = { filepath = "A" } }, { book = v[1] }, { book = v[2] }, { book = v[3] } }
    eq(self:_planHolds({ entries = entries, rows = { { first = 1, last = 3 } } }, { fp = "V2" }), true,
        "turned away from a page the book is on")
    eq(self:_planHolds({ entries = entries, rows = { { first = 1, last = 2 } } }, { fp = "V2" }), false,
        "a book pushed onto the next page counted as on this one")
end)

t.test("a book from before the page's skip lies back a page", function()
    local self = shelf({ chip = "home" })
    local v = { { filepath = "V1" }, { filepath = "V2" }, { filepath = "V3" } }
    local list = { { filepath = "G", books = v } }
    self._cursor = 1
    self._spineSkip = function() return 2 end
    local pos, dir = self:_followWhere({ fp = "V2" }, list, 1)
    eq(pos, 1)
    eq(dir, -1, "not turned back to the page it stands on")
    self._spineSkip = function() return 1 end
    pos, dir = self:_followWhere({ fp = "V2" }, list, 1)
    eq(dir, 1, "a book the page shows turned back from")
end)

t.test("a tap finds the book under it by position on Spines, a box set's books left out", function()
    local self = shelf({ chip = "home" })
    local at
    self._shelfBookAtPos = function() return at end
    self._shelfSlotRect = function() return nil end
    self._spine_page_books = { { filepath = "X" }, { filepath = "X" } }
    at = "X"
    eq(self:_curatedBookAt({}), "X", "the second copy of a book standing twice missed")
    at = "INBOX"
    eq(self:_curatedBookAt({}), nil, "a book inside a box set picked up")
end)

t.test("a look set by hand is kept under the book's own key, which survives a download", function()
    local self = shelf({ chip = "home" })
    tabs[1].spine_face_out = { favorites = true }
    self._spine_page_books = { { filepath = "/dl/ch1.cbz", pose_key = "mangadex://chapter/1" } }
    eq(self:_curatedSetPose("/dl/ch1.cbz", "flat"), true)
    eq(tabs[1].spine_poses["mangadex://chapter/1"], "flat")
    eq(tabs[1].spine_poses["/dl/ch1.cbz"], nil, "kept under the path the download changes")
    eq(self:_curatedPose("/dl/ch1.cbz"), "flat")
end)

t.test("_arrangeShelf: any view for View mode's Arrange books card, looks only without any", function()
    local self = shelf({ spines = false })
    local opened
    self._curatedMoveMenu = function(_s, item) opened = item.filepath; return {} end
    self._page_items = { { filepath = "A" } }
    eq(self:_arrangeShelf(), nil, "a looks-only Arrange opened on a Covers shelf")
    assert(self:_arrangeShelf(true), "the card closed the editor onto nothing")
    eq(opened, "A")
    -- Off Spines a Spines page's count is left over: it does not cut the page.
    self._spine_shown = 1
    self._page_items = { { filepath = "X" }, { filepath = "B" } }
    eq(self:_arrangeTarget(true).filepath, "B")
end)

t.test("an author's run with series boxes: its loose books, never one in its box", function()
    local self = shelf({ chip = "home" })
    local b1, b2, b3 = { filepath = "b1" }, { filepath = "b2" }, { filepath = "b3" }
    self._page_items = { { filepath = "AU", books = { b1, b2, b3 },
        _series_display_books = { { _series_box = true, books = { b1, b2 } }, b3 } } }
    eq(self:_arrangeTarget().filepath, "b3")
    eq(self:_bookOnPage("b1"), nil, "a book inside the box taken as on the shelf")
end)


t.test("a book standing twice (a shelf of shelves): the copy on the page on screen", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    self._spineCachedFetch = function() return {
        { filepath = "A" }, { filepath = "B" }, { shelf_module = true, id = "sm_1" }, { filepath = "A" }, { filepath = "C" } } end
    self._cursor, self._spine_shown = 3, 3
    eq((self:_shelfPos("A")), 4)
    eq(self:_shelfBookPlace("A"), 3, "the first copy, on another page")
    self._cursor = 1
    eq((self:_shelfPos("A")), 1)
end)

t.test("an ornament added inside a stack of flat books goes past it", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    self._spineCachedFetch = function() return {
        { filepath = "A" }, { filepath = "B" }, { filepath = "C" }, { filepath = "D" } } end
    self._spineLiesFlatAt = function() return function(k) return k == 2 or k == 3 end end
    eq(self:_shelfStandPiece("B", { name = "x.png" }).after, 3, "B and C split by the piece")
    eq(self:_shelfStandPiece("A", { name = "x.png" }).after, 1, "moved off a book outside the stack")
    -- A piece already standing in the stack split it: the new one joins it.
    tabs[1].shelf_modules = { { id = "sm_9", after = 2 } }
    eq(self:_shelfStandPiece("B", { name = "x.png" }).after, 2)
end)

-- A group's books side by side on Spines (an author, a series, a MangaDex
-- title with series boxes off): the page item is the group, its books stand
-- as a run, and Arrange reaches each of them.
t.test("a book standing in a group's run can be found, picked up and given a look", function()
    local self = shelf({ chip = "home" })
    local vol1, vol2 = { filepath = "md://v1", title = "Vol. 1", md_volume_book = true },
                       { filepath = "md://v2", title = "Vol. 2", md_volume_book = true }
    local title = { filepath = "mangadex://manga/x", is_folder = true, is_opds_nav = true,
                    source_nav = true, source_series = true, books = { vol1, vol2 } }
    self._page_items = { title, { filepath = "B", title = "B" } }
    eq(self:_bookOnPage("md://v2"), vol2)
    eq(self:_arrangeTarget(), vol1, "the title's volumes not taken for books")
    self._tap_selected_fp = "md://v2"
    eq(self:_arrangeTarget(), vol2)
    -- A box set stands whole: no book of it is on the shelf.
    self._page_items = { { _series_box = true, books = { vol1 } }, { filepath = "B" } }
    eq(self:_bookOnPage("md://v1"), nil)
    -- Nor on Covers or in a list, where a group is one tile.
    self = shelf({ chip = "home", spines = false })
    self._page_items = { title }
    eq(self:_bookOnPage("md://v1"), nil)
end)

t.test("Arrange on a run: a tap on another of its books picks that one up", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    local vol1, vol2 = { filepath = "V1", title = "Vol. 1" }, { filepath = "V2", title = "Vol. 2" }
    local m = openArrange(self, vol1, { vol1, vol2 })
    -- The page as the shelf has it: the group, its books in its run.
    self._page_items = { { filepath = "T", is_folder = true, is_opds_nav = true, books = { vol1, vol2 } } }
    eq(m.on("tap", 2), true, "a tap on a book of the run did nothing")
    eq(self._tap_selected_fp, "V2")
    eq(m.title(), "Arrange: Vol. 2")
end)

t.test("a piece stood beside a book in a run goes after the whole run", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    self._spineCachedFetch = function() return {
        { filepath = "A" }, { filepath = "T", books = { { filepath = "V1" }, { filepath = "V2" } } }, { filepath = "C" } } end
    eq(self:_shelfBookPlace("V1"), 2)
    eq(self:_shelfStandPiece("V1", { name = "x.png" }).after, 2)
end)

t.test("Arrange books opens on a collection's shelf in any view, looks only on Spines", function()
    local self = shelf({ spines = false })
    self._page_items = { { filepath = "A" }, { filepath = "B" } }
    eq(self:_arrangeTarget(), nil, "a looks-only Arrange on a shelf whose books take no look")
    eq(self:_arrangeTarget(true).filepath, "A", "a collection's Covers shelf cannot be arranged")
    self = shelf({ chip = "home", spines = false })
    self._page_items = { { filepath = "A" } }
    eq(self:_arrangeTarget(true), nil, "a sorted Covers shelf has nothing to arrange")
    -- Inside a box set on a collection's shelf: its moves (and why not), no looks.
    self = shelf({})
    self._inBoxSet = function() return true end
    self._page_items = { { filepath = "B" } }
    eq(self:_arrangeTarget(), nil)
    eq(self:_arrangeTarget(true).filepath, "B")
end)

t.test("an ornament stood beside a book on a sorted shelf goes after its place", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    self._spineCachedFetch = function() return {
        { filepath = "A" }, { shelf_module = true, id = "sm_1" }, { filepath = "B" }, { filepath = "C" } } end
    tabs[1].shelf_modules = { { id = "sm_1", type = "module", module = "ornament", ornament = "x.png", after = 1, w = 1 } }
    local made = self:_shelfStandPiece("C", { name = "Festive/Nutcracker.png" })
    assert(made, "no piece")
    eq(made.after, 3, "a pinned piece counted as a book")
    eq(made.id, "sm_2")
    eq(tabs[1].shelf_modules[1], made, "not first of the pieces after the book")
    eq(self:_shelfStandPiece("Z", { name = "x" }), nil, "a book not on the shelf")
    self._drilldown_path = { { kind = "author" } }
    eq(self:_shelfBookPlace("C"), nil, "pieces stand on a shelf's top level only")
end)

-- Size, from Arrange: a book larger or smaller than the shelf makes it, kept
-- on the shelf (tab.spine_sizes), 70% to 130% in steps of 5.
t.test("Size: stepped, held to 70..130, saved on the shelf, 100 stored as nothing", function()
    local self = shelf({ chip = "home" })
    eq(self:_curatedSize("A"), 100)
    eq(self:_curatedSetSize("A", 90), true)
    eq(tabs[1].spine_sizes.A, 90)
    eq(self:_curatedSize("A"), 90)
    eq(self:_curatedSetSize("A", 90), false, "unchanged: nothing saved")
    eq(self:_curatedSetSize("A", 93), true); eq(tabs[1].spine_sizes.A, 95, "not snapped to a step")
    eq(self:_curatedSetSize("A", 500), true); eq(tabs[1].spine_sizes.A, 130)
    eq(self:_curatedSetSize("A", 10), true); eq(tabs[1].spine_sizes.A, 70)
    eq(self:_curatedSetSize("A", 100), true)
    eq(tabs[1].spine_sizes, nil, "the usual size left a map behind")
    eq(self:_curatedSetSize("A", "x"), false)
end)

-- A tap on the stepper writes one row (lib/bookshelf_shelf_looks), never the
-- settings file (Store.save rewrites the whole file: seconds on a Kindle
-- once thousands of books are arranged).
t.test("Size: a step writes a row, not the settings file", function()
    local self = shelf({ chip = "home" })
    local s0, w0 = saves, looks.writes
    deferred = 0
    eq(self:_curatedSetSize("A", 90), true)
    eq(self:_curatedSetSize("A", 85), true)
    eq(saves, s0, "no settings write per tap")
    eq(deferred, 0, "nor a deferred one")
    eq(looks.writes - w0, 2)
    eq(tabs[1].spine_sizes.A, 85, "the shelf sees it at once")
end)

t.test("Size: none on a shelf without spines", function()
    local self = shelf({ chip = "home", spines = false })
    eq(self:_curatedSetSize("A", 90), false)
    eq(tabs[1].spine_sizes, nil)
end)

t.test("Arrange: a Size stepper, its buttons a step either way", function()
    local self = shelf({ chip = "home" })
    self._drilldown_path = {}
    tabs[1].sort_priority = { { key = "title" } }
    self._curatedShow = function() end
    local m = openArrange(self, { filepath = "A", title = "A" }, { { filepath = "A" }, { filepath = "B" } })
    local function stepper()
        for _i, b in ipairs(m.page().blocks) do
            if b.type == "stepper" and b.seg then return b end
        end
    end
    local st = assert(stepper(), "no pose and Size row")
    eq(st.value, "100%")
    eq(st.on_reset, nil, "at 100% the value is a plain label")
    st.on_inc()
    eq(tabs[1].spine_sizes.A, 105)
    eq(stepper().value, "105%", "the page does not read the new size back")
    stepper().on_dec(); stepper().on_dec()
    eq(tabs[1].spine_sizes.A, 95)
    assert(m.d.refreshed >= 3, "the menu was not refreshed after a step")
    local before = m.d.refreshed
    stepper().on_reset()
    eq(tabs[1].spine_sizes, nil, "a tap on the value does not put it back to 100%")
    eq(stepper().value, "100%")
    assert(m.d.refreshed > before, "the menu was not refreshed after the reset")
end)

t.done()
