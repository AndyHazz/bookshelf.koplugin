-- lib/bookshelf_widget_curated.lua
-- The shelf's side of hand-ordered shelves (issue 390): moving a book along
-- the shelf it stands on, taking it off, and standing an ornament beside it.
-- Installed onto BookshelfWidget (see the end of lib/bookshelf_widget.lua).
--
-- A hand-ordered shelf is a KOReader collection shown as a shelf (one
-- collection's shelf, or Favorites). Two things are kept in step:
--   the BOOKS and their order      the collection (lib/bookshelf_curated)
--   the PIECES standing among them tab.shelf_modules, each `after` so many
--                                  books (pinned ornaments, other modules)
-- Everything here works in SHELF ORDER, the order on screen, read from the
-- repository exactly as the shelf reads it: so a collection KOReader sorts
-- itself, a reversed shelf and a book whose file has gone all come out as
-- the reader sees them. A move writes that order, changed, back to the
-- collection. Arranging is offered only when the screen is the collection:
-- sorted by Collection order, with no filter.

local UIManager = require("ui/uimanager")
local Device    = require("device")
local Screen    = Device.screen
local _         = require("lib/bookshelf_i18n").gettext

return function(BookshelfWidget)

local function Curated()  return require("lib/bookshelf_curated") end
local function CuratedUI() return require("lib/bookshelf_curated_ui") end
local function TabModel() return require("lib/bookshelf_tab_model") end

-- _curatedList() -> collection name, tab when the shelf on screen can be
-- ordered by hand.
function BookshelfWidget:_curatedList()
    local tab = TabModel().getById(self.chip)
    local list = CuratedUI().listOf(tab)
    if not list then return nil end
    return list, tab
end

-- _curatedArrangeable() -> true, reversed | false, why ("sort" | "unordered"
-- | "boxes").
-- A filter does not stop it: a book the filter hides keeps its slot in the
-- collection when the order is written (writeOrder), as a file gone from the
-- device does, and the moves are among the books on screen (maintainer,
-- PW5: a Home shelf on a collection, hiding On hold books, gave the book
-- menu on a long-press, not Arrange).
function BookshelfWidget:_curatedArrangeable()
    local list, tab = self:_curatedList()
    if not list then return false, "kind" end
    local first = type(tab.sort_priority) == "table" and tab.sort_priority[1]
    if not (first and first.key == "collection_order") then return false, "sort" end
    -- A collection with no order of its own (KOReader sorts it, by title
    -- say): placing a book would write the order on screen as the
    -- collection's and switch that sorting off. Only when asked
    -- (_curatedStartOrder).
    if not Curated().ordered(list) then return false, "unordered" end
    -- A shelf that boxes its series stands a whole series as one thing, in
    -- every view: the pieces count boxes there, the collection counts books.
    if tab.series_boxes then return false, "boxes" end
    return true, first.reverse == true
end

-- The books in shelf order, as the shelf fetches them, and this book's
-- place among them.
-- Read once between changes: every change to a collection or to a shelf's
-- record moves the repository's cache epoch or the tab model's generation,
-- and a step asks for the order several times (the move, the page to show,
-- each button's state), each a record a book.
local _shown = {}
local function shelfOrder(tab, fp)
    local Repo = require("lib/bookshelf_book_repository")
    local TM = TabModel()
    local key
    if Repo.cacheEpoch and TM.generation then
        key = tostring(tab.id) .. "|" .. tostring(Repo.cacheEpoch()) .. "|" .. tostring(TM.generation())
    end
    local books
    if key and _shown.key == key then
        books = {}
        for i, f in ipairs(_shown.books) do books[i] = f end
    else
        books = {}
        local page = Repo.getBySource(tab.source, tab.filter, tab.sort_priority, 0, 100000, { light_only = true })
        for i, b in ipairs(page or {}) do books[i] = b.filepath end
        if key then
            local keep = {}
            for i, f in ipairs(books) do keep[i] = f end
            _shown = { key = key, books = keep }
        end
    end
    local at
    if fp then
        for i, f in ipairs(books) do if f == fp then at = i; break end end
    end
    return books, at
end

-- The shelf order, changed, written back as the collection's. The
-- collection may hold files the shelf does not show (gone from the device,
-- not a book): each keeps the slot it had, and the books shown are dealt
-- into the other slots in their new order. Left to the end, a move pushed
-- them to the back of KOReader's own view of the collection.
local function writeOrder(list, books, reversed)
    local n = #books
    local shown, seq = {}, {}
    for i = 1, n do
        local fp = reversed and books[n + 1 - i] or books[i]
        seq[i] = fp
        shown[fp] = true
    end
    local out, k = {}, 0
    for _i, fp in ipairs(Curated().books(list)) do
        if shown[fp] then
            k = k + 1
            out[#out + 1] = seq[k]
        else
            out[#out + 1] = fp
        end
    end
    -- Anything shown that the collection's own list did not name (it should
    -- not happen): after the rest, never dropped.
    for i = k + 1, n do out[#out + 1] = seq[i] end
    return Curated().setOrder(list, out)
end

-- After a move made here: every piece notes the book now on its left, so
-- the next reading of the pieces (CuratedUI.reconcilePieces) leaves the
-- move standing; with the old note it sent each piece back beside the book
-- it had stood by. In memory, on the shelf's own record: the next save of
-- it carries the note, and no write is spent on it here.
local function reanchor(self, books)
    local tab = TabModel().getById(self.chip)
    local mods = tab and tab.shelf_modules
    if type(mods) == "table" and #mods > 0 then CuratedUI().anchorPieces(mods, books) end
end

-- Are the shelf's pieces on screen? Not in list view, nor with Modules > On
-- the shelf off: the list stays on the shelf's record, and a step must not
-- hop a piece nobody can see.
local function piecesShown(self)
    if not self._activeShelfModules then return true end
    return self:_activeShelfModules() ~= nil
end

-- withMods(self, fn, deferred) -> fn(mods) on the shelf's own module list
-- (raw, so it stays right while Modules > On the shelf is off); saved when fn
-- returns true. deferred: kept in memory only, for a run of taps (written as
-- Arrange closes, and at every settings flush).
local function withMods(self, fn, deferred)
    local TM = TabModel()
    local tabs = TM.load()
    for _i, t in ipairs(tabs) do
        if t.id == self.chip then
            local mods = type(t.shelf_modules) == "table" and t.shelf_modules or nil
            if fn(mods, t) then
                if deferred then TM.saveDeferred(tabs) else TM.save(tabs) end
            end
            return
        end
    end
end

-- _curatedStartOrder() -> true: the order on screen becomes the collection's
-- own, so its books can be placed by hand. For a collection KOReader was
-- sorting itself this switches that off: the reader asked.
function BookshelfWidget:_curatedStartOrder()
    local list, tab = self:_curatedList()
    local ok, why = self:_curatedArrangeable()
    if not list or ok or why ~= "unordered" then return false end
    local first = tab.sort_priority[1]
    return writeOrder(list, (shelfOrder(tab)), first.reverse == true)
end

-- _curatedPlace(fp) -> the book's place in shelf order, of how many.
function BookshelfWidget:_curatedPlace(fp)
    local list, tab = self:_curatedList()
    if not (list and self:_curatedArrangeable()) then return nil end
    local books, at = shelfOrder(tab, fp)
    return at, #books
end

-- _curatedCanStep(fp, dir) -> would a step do anything?
function BookshelfWidget:_curatedCanStep(fp, dir)
    local at, n = self:_curatedPlace(fp)
    if not at then return false end
    local tab = TabModel().getById(self.chip)
    return CuratedUI().step(n, piecesShown(self) and tab and tab.shelf_modules or nil, at, dir) ~= nil
end

-- _curatedStep(fp, dir) -> true when the book moved one place along the
-- shelf (1 right, -1 left): past the book beside it, or past the piece.
function BookshelfWidget:_curatedStep(fp, dir)
    local list, tab = self:_curatedList()
    local ok, reversed = self:_curatedArrangeable()
    if not (list and ok) then return false end
    local books, at = shelfOrder(tab, fp)
    if not at then return false end
    local UI, moved = CuratedUI(), false
    local shown = piecesShown(self)
    withMods(self, function(mods)
        if not shown then mods = nil end
        local st = UI.step(#books, mods, at, dir)
        if not st then return false end
        moved = true
        if st.kind == "piece" then return UI.applyStep(mods, st) end
        books[at], books[st.to] = books[st.to], books[at]
        writeOrder(list, books, reversed)
        return false
    end)
    if moved then reanchor(self, books) end
    return moved
end

-- _curatedToEdge(fp, dir) -> true when the book went to the shelf's start
-- (-1) or end (1). The pieces keep the books on their left.
function BookshelfWidget:_curatedToEdge(fp, dir)
    local list, tab = self:_curatedList()
    local ok, reversed = self:_curatedArrangeable()
    if not (list and ok) then return false end
    local books, at = shelfOrder(tab, fp)
    if not at then return false end
    local UI, to, moved = CuratedUI(), nil, false
    local shown = piecesShown(self)
    withMods(self, function(mods)
        if not shown then mods = nil end
        if UI.atEdge(mods, #books, at, dir) then return false end
        moved = true
        to = UI.toEdge(mods, #books, at, dir)
        return mods ~= nil
    end)
    if not moved then return false end
    if to ~= at then
        table.insert(books, to, table.remove(books, at))
        writeOrder(list, books, reversed)
    end
    reanchor(self, books)
    return true
end

-- _curatedMoveTo(fp, target) -> true when the book went straight to the
-- place another book holds (that one and the books between move up one):
-- one write however far, where a step a place was a wait a place.
function BookshelfWidget:_curatedMoveTo(fp, target)
    local list, tab = self:_curatedList()
    local ok, reversed = self:_curatedArrangeable()
    if not (list and ok) or fp == target then return false end
    local books, at = shelfOrder(tab, fp)
    local to
    for i, f in ipairs(books) do if f == target then to = i; break end end
    if not (at and to) then return false end
    local UI = CuratedUI()
    local shown = piecesShown(self)
    withMods(self, function(mods)
        if not (shown and mods) then return false end
        UI.shiftForRemove(mods, at)
        UI.shiftForInsert(mods, to)
        return true
    end)
    table.insert(books, to, table.remove(books, at))
    writeOrder(list, books, reversed)
    reanchor(self, books)
    return true
end

-- _curatedSwap(fp, other) -> true when the two books traded places (a
-- long-press on another book while arranging). No place changes hands but
-- theirs, so the pinned pieces stay where they stand.
function BookshelfWidget:_curatedSwap(fp, other)
    local list, tab = self:_curatedList()
    local ok, reversed = self:_curatedArrangeable()
    if not (list and ok) or fp == other then return false end
    local books, at = shelfOrder(tab, fp)
    local to
    for i, f in ipairs(books) do if f == other then to = i; break end end
    if not (at and to) then return false end
    books[at], books[to] = books[to], books[at]
    writeOrder(list, books, reversed)
    reanchor(self, books)
    return true
end

-- _shelfSwap(a, b) -> true when two things on the shelf traded places: a
-- book and a pinned piece, or two pieces ({ book = fp } / { piece = id }).
-- Long-press while arranging (maintainer: "the same with ornaments, between
-- ornaments and between ornaments and books"). A book only moves on a shelf
-- that can be arranged; two pieces trade places on any shelf showing them.
function BookshelfWidget:_shelfSwap(a, b)
    if not piecesShown(self) then return false end
    local SM = require("lib/bookshelf_shelf_modules")
    local list, tab = self:_curatedList()
    local books, reversed
    if a.book or b.book then
        local ok
        ok, reversed = self:_curatedArrangeable()
        if not (list and ok) then return false end
        books = shelfOrder(tab)
    elseif list then
        books = shelfOrder(tab)
    else
        -- Pieces alone: their places count books, and the books stay.
        books = {}
        local n = 0
        for _i, m in ipairs((tab or TabModel().getById(self.chip) or {}).shelf_modules or {}) do
            n = math.max(n, math.floor(tonumber(m.after) or 0))
        end
        for i = 1, n do books[i] = "\0" .. i end
    end
    local swapped
    withMods(self, function(mods, t)
        local nb, nm = SM.swapPlaces(books, mods or {}, a, b)
        if not nb then return false end
        t.shelf_modules = #nm > 0 and nm or nil
        swapped = nb
        return true
    end)
    if not swapped then return false end
    if a.book or b.book then writeOrder(list, swapped, reversed) end
    if list then reanchor(self, swapped) end
    return true
end

-- _curatedCanPage(fp, dir) -> is there a page before (-1) / after (1) the
-- one the book is on? An estimate from the page on screen, cheap enough to
-- light a button with; _curatedToPage works the place out.
function BookshelfWidget:_curatedCanPage(fp, dir)
    local at, n = self:_curatedPlace(fp)
    if not at then return false end
    local cursor = self._cursor or 1
    if self._isSpineMode and self:_isSpineMode() then
        if dir < 0 then return cursor > 1 end
        local c = self._spine_fetch_cache
        local total = (c and type(c.items) == "table" and #c.items) or self._total_items or n
        return cursor + (self._spine_shown or 0) <= total
    end
    -- Covers with pieces among them page by slots, not books.
    if self._activeShelfModules and self:_activeShelfModules() then return false end
    local view = math.max(1, self:_viewSize())
    local page = math.floor((at - 1) / view)
    if dir < 0 then return page >= 1 end
    return (page + 1) * view + 1 <= n
end

-- _curatedToPage(fp, dir) -> true when the book went FIRST on the page after
-- (1) or before (-1) the one it is on. On a spine shelf the pages are what
-- the shelf plans: the next page's start is taken from the shelf WITHOUT the
-- book where it is now (the pages before its new place are then exactly
-- those, so the break in front of it holds); the previous page's from the
-- shelf as it stands. Covers and lists page by a fixed count.
function BookshelfWidget:_curatedToPage(fp, dir)
    local list, tab = self:_curatedList()
    local ok, reversed = self:_curatedArrangeable()
    if not (list and ok) then return false end
    local books, at = shelfOrder(tab, fp)
    if not at then return false end
    local to, lead_from, without
    if self._isSpineMode and self:_isSpineMode() then
        local c = self._spine_fetch_cache
        local items = c and c.items
        if type(items) ~= "table" then return false end
        local mypos
        without = {}
        for i = 1, #items do
            local it = items[i]
            if type(it) == "table" and it.filepath == fp then mypos = i
            else without[#without + 1] = it end
        end
        if not mypos then return false end
        local start
        if dir > 0 then
            local firsts = self._spineFirstsOf and self:_spineFirstsOf(without)
            if type(firsts) ~= "table" then return false end
            local cursor = self._cursor or 1
            local here = cursor - ((mypos < cursor) and 1 or 0)
            for i = 1, #firsts do
                if firsts[i] > here then start = firsts[i]; break end
            end
        else
            local ok_f, firsts = pcall(self._spinePageFirsts, self, true)
            if not ok_f or type(firsts) ~= "table" then return false end
            local page_start = 1
            for i = 1, #firsts do if firsts[i] <= mypos then page_start = firsts[i] end end
            for i = 1, #firsts do if firsts[i] < page_start then start = firsts[i] end end
            -- A place before the book's own: the same with or without it.
        end
        if not start then return false end
        local before = 0
        for i = 1, start - 1 do
            local it = without[i]
            if not (type(it) == "table" and it.shelf_module) then before = before + 1 end
        end
        to, lead_from = before + 1, start
    else
        if self._activeShelfModules and self:_activeShelfModules() then return false end
        local view = math.max(1, self:_viewSize())
        local page = math.floor((at - 1) / view)
        if dir > 0 then
            to = (page + 1) * view + 1
            if to > #books then return false end
        else
            if page < 1 then return false end
            to = (page - 1) * view + 1
        end
    end
    if to == at then return false end
    local UI = CuratedUI()
    local shown = piecesShown(self)
    withMods(self, function(mods)
        if not (shown and mods) then return false end
        UI.shiftForRemove(mods, at)
        UI.shiftForInsert(mods, to)
        -- A piece standing at the page's start, between the book and the
        -- books before it: the book goes in front, to lead the page.
        if lead_from and without then
            local at_or_after = {}
            for i = lead_from, #without do
                local it = without[i]
                if type(it) == "table" and it.shelf_module then at_or_after[it.shelf_module.id] = true end
            end
            for _i, m in ipairs(mods) do
                if at_or_after[m.id] and (tonumber(m.after) or 0) == to - 1 then m.after = to end
            end
        end
        return true
    end)
    table.insert(books, to, table.remove(books, at))
    writeOrder(list, books, reversed)
    reanchor(self, books)
    return true
end

-- runOf(item) -> the books a page item stands as a run of, or nil: a
-- group's books side by side on Spines (an author, a series, a MangaDex
-- title with series boxes off), as SpineShelf._flattenItems lays them out.
-- Not a box set's: the box stands whole.
local function runOf(item)
    if type(item) ~= "table" or item._series_box then return nil end
    local members = item._series_display_books or item.books
    if type(members) == "table" and #members > 0 then return members end
    return nil
end

-- eachOnPage(self, n, fn) -> the first book on the page fn(book) answers
-- true for. On Spines, the books the page DRAWS (the plan's records,
-- _spine_page_books: each book of a run or of a stack), since a page can
-- start or end partway through a group's run, and a box set's books stand in
-- it, not on the shelf. Else (and before a Spines page is drawn) the page's
-- first n items (all when n is nil), a run's books one by one: runs are a
-- Spines shelf's, on Covers and in a list a group is one tile.
local function eachOnPage(self, n, fn)
    local spine = self._isSpineMode and self:_isSpineMode()
    local drawn = spine and self._spine_page_books
    if type(drawn) == "table" then
        for _i, b in ipairs(drawn) do
            if type(b) == "table" and fn(b) then return b end
        end
        return nil
    end
    local items = self._page_items or {}
    for i = 1, math.min(n or #items, #items) do
        local it = items[i]
        if type(it) == "table" then
            local run = spine and runOf(it)
            if run then
                for _j, b in ipairs(run) do
                    if type(b) == "table" and fn(b) then return b end
                end
            elseif fn(it) then
                return it
            end
        end
    end
    return nil
end

-- _bookOnPage(fp) -> the record of the book with this path standing on the
-- page on screen (a book in a run too), or nil.
function BookshelfWidget:_bookOnPage(fp)
    if not fp then return nil end
    return eachOnPage(self, nil, function(b) return b.filepath == fp end)
end

-- _curatedBookAt(pos) -> the path of the book drawn under a point on this
-- page, or nil.
function BookshelfWidget:_curatedBookAt(pos)
    if not (pos and self._shelfSlotRect) then return nil end
    -- In list view a book's slot is its cover thumbnail at the row's left;
    -- the row is the book (PW5: a tap on a title missed, and the tap went
    -- through to the list). The row is the cover's height, and the gap to
    -- the next row's cover belongs half to each.
    local list = self._viewMode and self:_viewMode() == "list"
    local slack = 0
    if list then
        local ok, Device = pcall(require, "device")
        slack = ok and Device.screen and Device.screen.scaleBySize
            and Device.screen:scaleBySize(8) or 8
    end
    -- On Spines, by where the point falls in the rows: a book standing
    -- twice on a page (in two genres, under two authors) has two slots, and
    -- a slot looked up by path is always the first. Only a book the page
    -- stands as one (not one inside a box set).
    if not list and self._isSpineMode and self:_isSpineMode() and self._shelfBookAtPos then
        local fp = self:_shelfBookAtPos(pos)
        return (fp and self:_bookOnPage(fp)) and fp or nil
    end
    local hit = eachOnPage(self, nil, function(b)
        local r = b.filepath and self:_shelfSlotRect(b.filepath)
        if not (r and r.x) then return false end
        if list then return pos.y >= r.y - slack and pos.y < r.y + r.h + slack end
        return pos:intersectWith(r) and true or false
    end)
    return hit and hit.filepath or nil
end

-- _shelfPieceAt(pos) -> the shelf module (a pinned ornament, say) drawn
-- under a point on this page, as the shelf's record has it, or nil. A spine
-- shelf notes each piece's cell as it draws it (_spine_module_cells, which
-- can outlive a piece: only one still on the shelf's record counts, and only
-- a cell in the page on screen).
function BookshelfWidget:_shelfPieceAt(pos)
    local cells = self._spine_module_cells
    if not (pos and type(cells) == "table") then return nil end
    local ok, SM = pcall(require, "lib/bookshelf_shelf_modules")
    local mods = ok and SM and SM.list(TabModel().getById(self.chip)) or nil
    -- Only a cell drawn on the page on screen. A page built ahead (the next
    -- one, for a quick turn) notes its pieces' cells too, at the places they
    -- will take on the screen: a piece first on the next page was found
    -- under the first book on this one, and a tap on that book opened the
    -- piece (maintainer's Arrange tutorial).
    local shown = {}
    local function walk(node, depth)
        if type(node) ~= "table" or depth > 12 or shown[node] then return end
        shown[node] = true
        for i = 1, #node do walk(node[i], depth + 1) end
    end
    walk(self._inner_vgroup, 0)
    for _i, m in ipairs(mods or {}) do
        local cell = cells[m.id]
        local r = cell and shown[cell] and cell.dimen
        if r and r.x and pos:intersectWith(r) then return m end
    end
    return nil
end

-- _curatedAtEdge(fp, dir) -> is the book already first (-1) / last (1)?
function BookshelfWidget:_curatedAtEdge(fp, dir)
    local at, n = self:_curatedPlace(fp)
    if not at then return true end
    local tab = TabModel().getById(self.chip)
    return CuratedUI().atEdge(piecesShown(self) and tab and tab.shelf_modules or nil, n, at, dir)
end

-- _curatedTakeOff(fp) -> true when the book came off this shelf.
function BookshelfWidget:_curatedTakeOff(fp)
    local list, tab = self:_curatedList()
    if not (list and Curated().has(list, fp)) then return false end
    -- Its place on screen, when the screen is the list: the pieces close up.
    local at = self:_curatedPlace(fp)
    if at then
        local UI = CuratedUI()
        withMods(self, function(mods)
            if not mods then return false end
            UI.shiftForRemove(mods, at)
            return true
        end)
    end
    local gone = Curated().remove(list, fp)
    if gone and at then reanchor(self, (shelfOrder(tab))) end
    -- Its pose (spine out or flat) goes with it: added again, it faces out.
    if gone then
        withMods(self, function(_mods, t)
            local v = t.spine_face_out
            local dirty = false
            if type(v) == "table" then
                for _i, k in ipairs({ "spine", "flat" }) do
                    if type(v[k]) == "table" and v[k][fp] then
                        v[k][fp] = nil
                        dirty = true
                    end
                end
            end
            if type(t.spine_poses) == "table" and t.spine_poses[fp] then
                t.spine_poses[fp] = nil
                if not next(t.spine_poses) then t.spine_poses = nil end
                dirty = true
            end
            return dirty
        end)
    end
    return gone
end

-- Face out or spine out, book by book: a spine shelf whose Face out is
-- "Choose for each book" (spine_face_out = { chosen = true, ... }, read by
-- SpineShelf.faceOutSpec). Every book faces out until it is turned.
local function faceChoice(tab)
    local v = tab and tab.spine_face_out
    if type(v) == "table" and v.chosen == true and not v.all then return v end
    return nil
end

-- _curatedFaceChoice() -> is this shelf set to Choose for each book, now?
function BookshelfWidget:_curatedFaceChoice()
    local list, tab = self:_curatedList()
    if not list then return false end
    if not (self._isSpineMode and self:_isSpineMode()) then return false end
    return faceChoice(tab) ~= nil
end

-- _poseShelf() -> the shelf on screen when its books' looks can be set by
-- hand (Face out, Lay flat): any shelf on Spines, at any level but inside a
-- box set, where every book stands cover forward. The looks are the
-- shelf's own (tab.spine_poses), whatever its source.
function BookshelfWidget:_poseShelf()
    if not (self._isSpineMode and self:_isSpineMode()) then return nil end
    if self._inBoxSet and self:_inBoxSet() then return nil end
    return TabModel().getById(self.chip)
end

-- _curatedPoseOffered() -> are Face out and Lay flat on offer (_poseShelf).
function BookshelfWidget:_curatedPoseOffered()
    return self:_poseShelf() ~= nil
end

-- _curatedReasonOut(fp, tab) -> would the shelf's own choice stand this
-- book face out, its hand-set look left aside? The planner's decision
-- (SpineShelf.faceOutPaths), over the shelf's whole run, since reasons like
-- first in series are decided along it.
function BookshelfWidget:_curatedReasonOut(fp, tab)
    local SS = require("lib/bookshelf_spine_shelf")
    local face_out = SS.faceOutFor(tab)
    if type(face_out) == "table" and type(face_out.poses) == "table" then
        local c, poses = {}, {}
        local key = self:_poseKey(fp)
        for k, x in pairs(face_out) do c[k] = x end
        for k, x in pairs(face_out.poses) do if k ~= key then poses[k] = x end end
        c.poses = poses
        face_out = c
    end
    if type(face_out) == "table" and face_out.chosen then
        -- Choose for each book: out unless turned, and its turned sets are
        -- poses here, so with this book's left out it faces out.
        return true
    end
    local items = (self._spineCachedFetch and self:_spineCachedFetch(400)) or {}
    local opts = { face_out = face_out,
                   face_recent_set = self._spineFaceRecent and self:_spineFaceRecent(items) or nil }
    local ok, fps = pcall(SS.faceOutPaths, items, opts)
    if not (ok and type(fps) == "table") then return false end
    for _i, p in ipairs(fps) do if p == fp then return true end end
    return false
end

-- _poseKey(fp) -> what this book's hand-set look is kept under
-- (SpineShelf.poseKey): the key its source gives it when its path changes
-- under it (a MangaDex chapter's, downloaded or not), else its path. From
-- its record on the page, else on the shelf (Arrange keeps a book picked up
-- across page turns).
function BookshelfWidget:_poseKey(fp)
    local b = self:_bookOnPage(fp)
    if not b and self._spineCachedFetch then
        for _i, it in ipairs(self:_spineCachedFetch(100000) or {}) do
            if type(it) == "table" then
                if it.filepath == fp then b = it end
                for _j, m in ipairs(runOf(it) or {}) do
                    if not b and type(m) == "table" and m.filepath == fp then b = m end
                end
                if b then break end
            end
        end
    end
    return (b and b.pose_key) or fp
end

-- _curatedPose(fp) -> "out" | "spine" | "flat": how the book stands now,
-- by its hand-set look or else the shelf's reasons.
function BookshelfWidget:_curatedPose(fp)
    local tab = self:_poseShelf()
    local p = (require("lib/bookshelf_shelf_poses").posesOf(tab) or {})[self:_poseKey(fp)]
    if p then return p end
    return self:_curatedReasonOut(fp, tab) and "out" or "spine"
end

-- _curatedFacesOut(fp) -> does this book stand cover forward?
function BookshelfWidget:_curatedFacesOut(fp)
    return self:_curatedPose(fp) == "out"
end

-- _curatedSetPose(fp, pose) -> true when the book's look changed (and was
-- saved). pose: "out", "spine", "flat", or "reason" (back to whatever the
-- shelf's Face out says). Kept in tab.spine_poses, and only where it differs
-- from the reasons, so a book turned back is no exception. A Choose for each
-- book shelf's own sets (spine_face_out.spine / .flat, from before) move into
-- the map on the first change.
function BookshelfWidget:_curatedSetPose(fp, pose)
    if not fp or not self:_poseShelf() then return false end
    if pose ~= "out" and pose ~= "spine" and pose ~= "flat" and pose ~= "reason" then return false end
    local was = self:_curatedPose(fp)
    local tab0 = self:_poseShelf()
    local reason_out = self:_curatedReasonOut(fp, tab0)
    local want = pose
    if pose == "reason" then want = reason_out and "out" or "spine" end
    if was == want then return false end
    local changed = false
    withMods(self, function(_mods, t)
        local poses = type(t.spine_poses) == "table" and t.spine_poses or {}
        local v = faceChoice(t)
        if v then
            -- Choose for each book (6.7.0) is All books now, its turned and
            -- flat books kept as looks of their own.
            for _i, k in ipairs({ "spine", "flat" }) do
                if type(v[k]) == "table" then
                    for p2, on in pairs(v[k]) do
                        if on and poses[p2] == nil then poses[p2] = k end
                    end
                end
            end
            t.spine_face_out = "all"
        end
        local default = reason_out and "out" or "spine"
        poses[self:_poseKey(fp)] = (want ~= default) and want or nil
        t.spine_poses = next(poses) and poses or nil
        changed = true
        return true
    end)
    return changed
end

-- _curatedSize(fp) -> the book's Size on this shelf, a percentage (100 is
-- its usual size; SpineShelf.sizePct).
function BookshelfWidget:_curatedSize(fp)
    local tab = self:_poseShelf()
    return require("lib/bookshelf_book_size").pct(tab and tab.spine_sizes, self:_poseKey(fp))
end

-- _curatedSetSize(fp, pct) -> true when the book's Size changed (and was
-- saved): held to SIZE_MIN..SIZE_MAX in SIZE_STEP steps, 100 stored as
-- nothing.
function BookshelfWidget:_curatedSetSize(fp, pct)
    if not fp or not self:_poseShelf() then return false end
    if not tonumber(pct) then return false end
    pct = require("lib/bookshelf_book_size").snap(pct)
    if pct == self:_curatedSize(fp) then return false end
    local key = self:_poseKey(fp)
    local changed = false
    withMods(self, function(_mods, t)
        local sizes = type(t.spine_sizes) == "table" and t.spine_sizes or {}
        sizes[key] = (pct ~= 100) and pct or nil
        t.spine_sizes = next(sizes) and sizes or nil
        changed = true
        return true
    end, true)
    return changed
end

-- _curatedPoseItems() -> Arrange's three ways to stand a book, as a
-- segmented control's items: Spine, Face out, Lay flat (keys are
-- _curatedSetPose's).
function BookshelfWidget:_curatedPoseItems()
    return { { key = "spine", label = _("Spine") },
             { key = "out",   label = _("Face out") },
             { key = "flat",  label = _("Lay flat") } }
end

-- _curatedSetFaceOut(fp, on) -> true when the book was turned (and saved).
function BookshelfWidget:_curatedSetFaceOut(fp, on)
    return self:_curatedSetPose(fp, on and "out" or "spine")
end

-- pastStack(self, mods, at) -> `at`, or past the end of the stack of flat
-- books it falls in: a piece standing between two books of a stack would
-- split it in two (the module menu's steps pass a stack whole, SM.
-- stepPastStacks). A piece already standing in the stack has split it.
local function pastStack(self, mods, at)
    local flat = self._spineLiesFlatAt and self:_spineLiesFlatAt()
    if not flat then return at end
    local function split(a)
        for _i, m in ipairs(mods or {}) do
            if tonumber(m.after) == a then return false end
        end
        return flat(a) and flat(a + 1)
    end
    for _n = 1, 10000 do
        if not split(at) then break end
        at = at + 1
    end
    return at
end

-- _curatedStandPiece(fp, entry) -> the new module: an ornament pinned to the
-- right of this book.
function BookshelfWidget:_curatedStandPiece(fp, entry)
    if not (entry and entry.name) then return nil end
    local at = self:_curatedPlace(fp)
    if not at then return nil end
    local made
    withMods(self, function(mods, tab)
        mods = mods or {}
        tab.shelf_modules = mods
        local used = {}
        for _j, x in ipairs(mods) do used[x.id] = true end
        local k = 1
        while used["sm_" .. k] do k = k + 1 end
        made = { id = "sm_" .. k, type = "module", module = "ornament",
                 ornament = entry.name, tap = entry.tap, after = pastStack(self, mods, at), w = 1 }
        -- First of the pieces after this book: touching it.
        table.insert(mods, 1, made)
        return true
    end)
    if made then
        local _l, tab = self:_curatedList()
        reanchor(self, (shelfOrder(tab)))
    end
    return made
end

-- posIn(self, items, fp, base) -> the book's place in a list whose first
-- item stands at place `base` of the shelf (_cursor's units), the copy on
-- the page on screen first; nil when the list does not hold it.
local function posIn(self, items, fp, base)
    local cursor, shown = self._cursor or 1, self._spine_shown or 0
    local first
    local function holds(it)
        if it.filepath == fp then return true end
        for _j, b in ipairs(runOf(it) or {}) do
            if type(b) == "table" and b.filepath == fp then return true end
        end
        return false
    end
    for i, it in ipairs(items) do
        if type(it) == "table" and not it.shelf_module and holds(it) then
            local p = base + i - 1
            if p >= cursor and p < cursor + shown then return p end
            first = first or p
        end
    end
    return first
end

-- _shelfPos(fp) -> the book's place in the spine shelf's whole list, pinned
-- pieces counted (the units of _cursor), and that list; nil when it is not
-- on the shelf. A book standing in a group's run is at the run's place (a
-- piece stands after the whole run). A book on two sub-shelves of a shelf
-- of shelves stands twice: the copy on the page on screen is the one meant.
function BookshelfWidget:_shelfPos(fp)
    if not (fp and self._spineCachedFetch) then return nil end
    local items = self:_spineCachedFetch(100000) or {}
    return posIn(self, items, fp, 1), items
end

-- _shelfBookPlace(fp) -> the book's place among the things on this shelf's
-- top level that are not pinned pieces (its books and series boxes, in the
-- shelf's own order), or nil. A piece's `after` counts those, as a dealt
-- ornament pinned where it stands does.
function BookshelfWidget:_shelfBookPlace(fp)
    if not fp or (self._drilldown_path and #self._drilldown_path > 0) then return nil end
    local pos, items = self:_shelfPos(fp)
    if not pos then return nil end
    local n = 0
    for i = 1, pos do
        if type(items[i]) == "table" and not items[i].shelf_module then n = n + 1 end
    end
    return n
end

-- _shelfStandPiece(fp, entry) -> the new module: an ornament pinned to the
-- right of this book on any shelf's top level. A hand-ordered shelf's own
-- (_curatedStandPiece) also notes the book it stands by, so it follows the
-- book about; on a sorted shelf it keeps its place among the books.
function BookshelfWidget:_shelfStandPiece(fp, entry)
    if not (entry and entry.name) then return nil end
    if self:_curatedPlace(fp) then return self:_curatedStandPiece(fp, entry) end
    local at = self:_shelfBookPlace(fp)
    if not at then return nil end
    local made
    withMods(self, function(mods, tab)
        mods = mods or {}
        tab.shelf_modules = mods
        local used = {}
        for _j, x in ipairs(mods) do used[x.id] = true end
        local k = 1
        while used["sm_" .. k] do k = k + 1 end
        made = { id = "sm_" .. k, type = "module", module = "ornament",
                 ornament = entry.name, tap = entry.tap, after = pastStack(self, mods, at), w = 1 }
        -- First of the pieces after this book: touching it.
        table.insert(mods, 1, made)
        return true
    end)
    return made
end

-- _followWhere(follow, items, base) -> where what a compose follows
-- (_spineFollowPage) stands on the shelf, and which way from the page on
-- screen it lies (1 on, -1 back); nil when the list does not hold it. items
-- is the list the compose fetched, its first item at place `base`: read as
-- handed, never fetched again (a window would be fetched anew). A book
-- stands at its run's place; one in the run the page starts partway
-- through, among the books the page before showed, lies back.
function BookshelfWidget:_followWhere(follow, items, base)
    if type(follow) ~= "table" or type(items) ~= "table" then return nil end
    local cursor = self._cursor or 1
    if follow.piece ~= nil then
        for i, it in ipairs(items) do
            if type(it) == "table" and type(it.shelf_module) == "table" and it.shelf_module.id == follow.piece then
                local p = base + i - 1
                return p, (p < cursor) and -1 or 1
            end
        end
        return nil
    end
    local fp = follow.fp
    local pos = fp and posIn(self, items, fp, base)
    if not pos then return nil end
    local dir = 1
    if pos < cursor then
        dir = -1
    elseif pos == cursor then
        local skip = self._spineSkip and self:_spineSkip() or 0
        for k, b in ipairs(runOf(items[pos - base + 1]) or {}) do
            if type(b) == "table" and b.filepath == fp then
                if k <= skip then dir = -1 end
                break
            end
        end
    end
    return pos, dir
end

-- _planHolds(plan, follow) -> true when the page a plan lays out shows what
-- is followed: the book among the records it draws (_planPageBooks, what
-- _bookOnPage reads once it is drawn), the piece among its entries.
function BookshelfWidget:_planHolds(plan, follow)
    if not (plan and plan.rows and follow) then return false end
    if follow.piece ~= nil then
        local last = plan.rows[#plan.rows] and plan.rows[#plan.rows].last or 0
        for i = 1, last do
            local e = plan.entries[i]
            if e and type(e.shelf_module) == "table" and e.shelf_module.id == follow.piece then return true end
        end
        return false
    end
    for _i, b in ipairs((self:_planPageBooks(plan))) do
        if b.filepath == follow.fp then return true end
    end
    return false
end

-- _curatedShow(fp[, follow]): the shelf redrawn on the page that holds the
-- book, with the book picked out; on the page that holds follow instead
-- when one is given (a piece just stood beside the book).
function BookshelfWidget:_curatedShow(fp, follow)
    local at = self:_curatedPlace(fp)
    -- The list was fetched again just now (the edge rule below): the
    -- redraw takes it as it is.
    local fetched = false
    if at then
        local pos = at
        pcall(function()
            local SM = require("lib/bookshelf_shelf_modules")
            for _i, m in ipairs(SM.list(TabModel().getById(self.chip)) or {}) do
                if (tonumber(m.after) or 0) < at then pos = pos + 1 end
            end
        end)
        local cursor = self._cursor or 1
        if self._isSpineMode and self:_isSpineMode() then
            local shown = self._spine_shown or 0
            -- At the page's first or last place, or off it: a move there can
            -- shift where the pages break (books differ in width), so the
            -- page comes from the map of the shelf AS IT NOW STANDS, the
            -- list fetched again first (the map is kept with the list, and
            -- read from the old one it put a book stepped right off page 1
            -- second on page 2). Inside the page the start cannot move, and
            -- the map, which plans the whole shelf, is not built.
            if pos <= cursor or pos >= cursor + shown - 1 then
                local from = pos
                self._spine_keep_cursor = true
                if self._expireSpineFetch then self:_expireSpineFetch() end
                if self._spineCachedFetch then
                    fetched = pcall(self._spineCachedFetch, self, 400)
                end
                self._spine_keep_cursor = nil
                local ok, firsts = pcall(self._spinePageFirsts, self, true)
                if ok and type(firsts) == "table" then
                    for i = 1, #firsts do if firsts[i] <= pos then from = firsts[i] end end
                end
                self._cursor = math.max(1, from)
            end
        elseif not (self._activeShelfModules and self:_activeShelfModules()) then
            -- A cover shelf with pieces on it pages by SLOTS, not books:
            -- left where it is rather than turned to a wrong page.
            local view = math.max(1, self:_viewSize())
            if at < cursor or at >= cursor + view then
                self._cursor = math.floor((at - 1) / view) * view + 1
            end
        end
        if self._syncPageFromCursor then pcall(self._syncPageFromCursor, self) end
    end
    self._tap_selected_fp = fp
    -- A look changed (a book faced out, laid flat or stood up again), or a
    -- piece stood beside it, moves where pages break on any Spines shelf,
    -- sorted ones too (no place above): the one redraw turns to the page
    -- that now holds the book (or the piece), as a swipe turns
    -- (_spineFollowPage).
    self:_curatedRedraw(follow or (fp and { fp = fp }) or nil, fetched)
end

-- _curatedPieces() -> the shelf's module list, its pieces put back beside
-- their books (CuratedUI.reconcilePieces) when the collection changed since
-- they were last seen: a book added, removed or moved by something other
-- than these menus. Called as the shelf reads its modules. Nothing is
-- written here: the next save of the shelf's record carries it.
function BookshelfWidget:_curatedPieces(mods)
    local list, tab = self:_curatedList()
    mods = mods or (tab and tab.shelf_modules)
    if not (list and type(mods) == "table" and #mods > 0) then return mods end
    if not self:_curatedArrangeable() then return mods end
    local UI = CuratedUI()
    local books = shelfOrder(tab)
    UI.reconcilePieces(mods, books)
    -- A piece seen here for the first time notes the book on its left.
    for _i, m in ipairs(mods) do
        if m.anchor == nil then UI.anchorPieces({ m }, books) end
    end
    return mods
end

-- _curatedRedraw([follow, fresh]): the shelf's rows again, and only them:
-- the top panel and the menu over it are as they were, so nothing else is
-- rebuilt or flashed (a whole rebuild per step was most of a step's 300 ms
-- on a PW5). follow: what the page must show ({ fp = ... } or { piece =
-- ... }), the page turned to it in this one compose (_spineFollowPage).
-- fresh: the list was just fetched again, so it is not expired once more.
function BookshelfWidget:_curatedRedraw(follow, fresh)
    -- A spine shelf keeps its own list for 30 seconds, keyed on the shelf
    -- and its pieces: a book moved past a book changes neither.
    if not fresh and self._expireSpineFetch then self:_expireSpineFetch() end
    -- And composed pages for page turns, under a key that knows nothing of
    -- which books are turned spine out: a turn was drawn from the picture
    -- before it.
    if self._pageCacheClear then self:_pageCacheClear() end
    -- The page was chosen for the book just moved (_curatedShow). A list
    -- that comes back in another order is otherwise taken for one that
    -- reordered itself, and the cursor put back on the old page's first
    -- book (_anchorSpineCursor): one place off, after a step over a page's
    -- end.
    self._spine_keep_cursor = true
    self._spine_follow = follow
    if self._swapShelvesInPlace then
        self:_swapShelvesInPlace()
    else
        self:_rebuild()
        UIManager:setDirty(self, "ui")
    end
    self._spine_follow, self._spine_plan_handoff = nil, nil
    self._spine_keep_cursor = nil
end

-- _curatedUseShelfOrder(): sort this shelf by its collection's order.
function BookshelfWidget:_curatedUseShelfOrder()
    local TM = TabModel()
    local tabs = TM.load()
    for _i, t in ipairs(tabs) do
        if t.id == self.chip then
            local ok, Editor = pcall(require, "lib/bookshelf_chip_editor")
            t.sort_priority = (ok and Editor and Editor.sourceSortDefaults and Editor.sourceSortDefaults("collection"))
                or { { key = "collection_order", reverse = false }, { key = "last_opened", reverse = true } }
        end
    end
    TM.save(tabs)
    pcall(function() require("lib/bookshelf_book_repository").invalidateBookCache("shelf order") end)
end

-- _curatedArrangeShelf() -> the arrange menu, opened on the first book of
-- the page on screen (the shelf editor's Arrange button); nil when the page
-- shows no book of the collection.
function BookshelfWidget:_curatedArrangeShelf()
    local list = self:_curatedList()
    if not list then return nil end
    for _i, item in ipairs(self._page_items or {}) do
        if type(item) == "table" and item.filepath and Curated().has(list, item.filepath) then
            return self:_curatedMoveMenu(item)
        end
    end
    return nil
end

-- plainBook(item) -> is it a book standing on its own, which Arrange can
-- give a look? Not a pinned piece, a series box or a group's run, a folder,
-- a source's own entry (a MangaDex title, a catalogue's folder: the planner
-- stands those face out whatever is set), "+ Add shelf", nor a placeholder.
local function plainBook(item)
    return type(item) == "table" and item.filepath ~= nil and not (item.shelf_module
        or item.books or item._series_box or item.is_folder or item.is_opds_nav
        or item.source_nav or item.add_subshelf or item.skeleton or item.md_skeleton)
end

-- _canArrangeBook(book) -> would Arrange open on this book? A book of a
-- hand-ordered shelf's collection, or a plain book on any Spines shelf
-- (_poseShelf).
function BookshelfWidget:_canArrangeBook(book)
    local fp = type(book) == "table" and book.filepath
    if not fp then return false end
    local list = self:_curatedList()
    if list and Curated().has(list, fp) then return true end
    return self:_poseShelf() ~= nil and plainBook(book)
end

-- _arrangeTarget(any) -> the book the shelf editor opens Arrange on: the
-- book picked out, else the first on the page (on a hand-ordered shelf, the
-- first of its collection). Without `any`, only where looks can be set: a
-- Spines level, not inside a box set. With it (View mode's Arrange books
-- card) a collection shelf in any view as well, for its moves. nil when
-- nothing on the page on screen can be arranged. Asked before the editor
-- closes, so a tap never closes it onto nothing.
function BookshelfWidget:_arrangeTarget(any)
    local list = self:_curatedList()
    if not self:_poseShelf() and not (any and list) then return nil end
    local want = self._tap_selected_fp
    -- What the page shows (eachOnPage): the cap is for a Spines page not
    -- drawn yet only, and off Spines _spine_shown is a Spines page's, left over.
    local shown = self._isSpineMode and self:_isSpineMode() and self._spine_shown
    local first, first_hand
    local hit = eachOnPage(self, (shown and shown > 0) and shown or nil, function(b)
        if not self:_canArrangeBook(b) then return false end
        if b.filepath == want then return true end
        first = first or b
        if list and not first_hand and Curated().has(list, b.filepath) then first_hand = b end
        return false
    end)
    return hit or first_hand or first
end

-- _arrangeShelf(any) -> the Arrange menu, opened on _arrangeTarget's book,
-- or nil.
function BookshelfWidget:_arrangeShelf(any)
    local book = self:_arrangeTarget(any)
    return book and self:_curatedMoveMenu(book) or nil
end

-- _holdBook(book): a long-press on a book on the shelf. Arrange, which has
-- a way to the book menu, wherever the book can be arranged: on a
-- hand-ordered shelf that can be (or only waits for "Place by hand"), and
-- on any Spines shelf, for its looks (maintainer: a long-press is how
-- books get arranged). Anywhere else the book menu.
function BookshelfWidget:_holdBook(book)
    local fp = book and book.filepath
    local list = fp and self:_curatedList()
    if list and Curated().has(list, fp) then
        local ok, why = self:_curatedArrangeable()
        if ok or why == "unordered" then return self:_curatedMoveMenu(book) end
    end
    if fp and self:_poseShelf() and plainBook(book) then
        return self:_curatedMoveMenu(book)
    end
    return self:_showBookDetail(book, { active = "edit" })
end

-- _arrangeOpen() -> true when the shelf must be drawn again: an Arrange
-- menu (a book's, or a pinned piece's) opens, and the books stand upright
-- while one is open (_spineLean). Already open, one Arrange menu handing
-- over to the other, they stand already (_spineLean is false): nothing
-- changes, so the books do not shift under the reader between the two.
function BookshelfWidget:_arrangeOpen()
    local lean = self._spineLean and self:_spineLean() or false
    self._arranging = true
    return lean
end

-- _arrangeClose() -> true when the shelf must be drawn again: Arrange is
-- left for anything but the other Arrange menu, and the books lean again if
-- the shelf has them lean. Every way out of either menu comes through here
-- (a page dialog's on_close runs only when it closes itself), or the shelf
-- would plan its books upright for as long as the widget lives.
function BookshelfWidget:_arrangeClose()
    if not self._arranging then return false end
    self._arranging = nil
    return self._spineLean and self:_spineLean() or false
end

-- _curatedMoveMenu(book): arranging a shelf, on the shelf. Any Spines shelf
-- (_poseShelf): each book faced out, turned spine out or laid flat, and
-- ornaments stood beside it. A hand-ordered one (a collection in its own
-- order) moves its books too.
-- Modeled on a pinned piece's menu (_spineModuleMenu): it opens clear of the
-- shelf and STAYS OPEN while books move. One book is picked up (lifted on
-- the shelf, named in the title). With it up:
--   the buttons            Start / Page / Left / Right / Page / End
--   a swipe on it          one place
--   a tap on another book  it goes to that book's place
--   a hold on another book that one is picked up instead
--   a swipe on the shelf   turns the page, the menu staying
-- A tap anywhere else closes it.
function BookshelfWidget:_curatedMoveMenu(book)
    local fp = book and book.filepath
    local list = self:_curatedList()
    -- A collection's shelf: its books can be moved and taken off. Any other
    -- Spines shelf: their looks only.
    local hand = (fp and list and Curated().has(list, fp)) and true or false
    if not self:_canArrangeBook(book) then return end
    local bw = self
    local Session = require("lib/bookshelf_module_grid_session")
    local UI = CuratedUI()
    -- Right to left: the shelf's rows are mirrored, place 1 at the right.
    local mirrored = false
    pcall(function() mirrored = require("ui/bidi").mirroredUILayout() and true or false end)
    local d
    local title = book.title or _("Book")
    -- The book picked up now (a hold on another book picks that one up).
    local cur_book = book
    local function book_now() return cur_book end
    -- "Arrange: The Traveler": the menu named, then the book picked up. The
    -- title bar cuts a long one at its end.
    local function titleText() return require("ffi/util").template(_("Arrange: %1"), title) end
    local function close() if d then UIManager:close(d) end end
    -- The shelf's redraw for a run of taps (lib/bookshelf_settle): drawn on
    -- every one, quick taps on Size or Right queued behind it.
    local Settle = require("lib/bookshelf_settle")
    local owed = Settle.new(function()
        -- Closed some other way (a book opened): nothing left to draw for.
        if not (d and UIManager:isWidgetShown(d)) then return end
        bw:_curatedShow(fp)
        d:refresh()
    end)
    -- putDown(redraw, taken): Arrange left by anything but the piece's menu
    -- (_arrangeClose), the shelf drawn again once for that and for a caller
    -- with its own reason to. The books leaning again, a page holds fewer of
    -- them than it did with them standing: the book picked up, set down in a
    -- place only the standing page had, is over the page's end, and the one
    -- redraw that leans them turns to the page that holds it, as a swipe
    -- would (_spineFollowPage). Not one taken off the shelf (taken), nor one
    -- the page on screen did not show.
    local function putDown(redraw, taken)
        local shown = not taken and fp and bw:_bookOnPage(fp)
        -- One still owed is drawn here, on the page that now holds the book.
        local due = owed:take()
        local lean = bw:_arrangeClose()
        if lean or redraw or due then
            bw:_curatedRedraw(((lean or due) and shown) and { fp = fp } or nil)
        end
    end
    -- Handed over to a pinned piece's menu (onTapPiece): Arrange goes on.
    local handing = false
    local function after(moved)
        if not moved then return end
        owed:take()
        bw:_curatedShow(fp)
        if d then d:refresh() end
    end
    local function step(dir) if bw:_curatedStep(fp, dir) then owed:later(0) end end
    local function edge(dir) after(bw:_curatedToEdge(fp, dir)) end
    local function takeOff()
        close()
        local _l, tab = bw:_curatedList()
        local gone = bw:_curatedTakeOff(fp)
        bw._tap_selected_fp = nil
        putDown(gone, gone)
        if gone then
            -- It leaves at once, with no question asked: say what happened
            -- and where, so a slip is seen and can be put right.
            pcall(function()
                local T = require("ffi/util").template
                UIManager:show(require("ui/widget/notification"):new{
                    text = T(_("Removed from the %1 collection"),
                        (tab and tab.source and tab.source.id) or (tab and tab.label) or "") })
            end)
        end
    end
    -- The ways out of arranging (maintainer): the shelf's editor, named
    -- with the shelf as the bar names it (icons and pictures too), and the
    -- book's menu for the book picked up (what a long-press opened before
    -- it opened this). Both open a page: grey cards, at the menu's foot.
    local function openers()
        local T = require("ffi/util").template
        local tab = TabModel().getById(bw.chip)
        local name = tab and tab.label
        local edit = { text = _("Edit shelf") .. "\xE2\x80\xA6" }
        if name and name ~= "" then
            edit = { text = T(_("Edit %1 shelf"), name) .. "\xE2\x80\xA6",
                     template = _("Edit %1 shelf") .. "\xE2\x80\xA6", shelf = name }
        end
        return {
            -- The book menu: its details as well as its Edit tab, so not
            -- plain "Edit", which read as editing the arrangement.
            { text = _("Book details") .. "\xE2\x80\xA6", callback = function()
                close()
                putDown()
                bw:_showBookDetail(book_now(), { active = "edit" })
            end },
            { text = edit.text, template = edit.template, shelf = edit.shelf, callback = function()
                close()
                putDown()
                local t2 = TabModel().getById(bw.chip)
                if t2 then
                    require("lib/bookshelf_chip_editor"):editTab(t2.id, { bw = bw, on_change = function(info) bw:_afterChipEdit(info) end })
                end
            end },
        }
    end
    local function standPiece()
        require("lib/bookshelf_ornament_browser").show(nil, {
            title = _("Choose an ornament"),
            pick = function(entry)
                local made = bw:_shelfStandPiece(fp, entry)
                if made then
                    -- Beside a page's last book it can go over the page's
                    -- end: drawn once, on the page that holds it, as
                    -- pinning a dealt ornament is (_pinOrnament).
                    bw:_curatedShow(fp, { piece = made.id })
                    if d then d:refresh() end
                end
            end,
        })
    end
    -- size(delta) -> the Size stepper's button: one step larger or smaller.
    local function size(delta)
        return function()
            local STEP = require("lib/bookshelf_book_size").STEP
            if bw:_curatedSetSize(fp, bw:_curatedSize(fp) + delta * STEP) then
                -- The size in the menu at once, the shelf when the taps pause.
                owed:later(Settle.PAUSE)
                if d then d:refresh() end
            end
        end
    end
    local function page()
        local ok, why = bw:_curatedArrangeable()
        local blocks = {}
        if hand and ok then
            -- Left and Right are the screen's, in either reading direction.
            -- The same six a pinned ornament's menu has (_spineModuleMenu).
            local ICON = { first = UI.ICON_FIRST, page_prev = Session.PAGE_PREV, prev = Session.CHEV_LEFT,
                           next = Session.CHEV_RIGHT, page_next = Session.PAGE_NEXT, last = UI.ICON_LAST }
            local TEXT = { start = _("Start"), page_prev = _("Page"), left = _("Left"),
                           right = _("Right"), page_next = _("Page"), ["end"] = _("End") }
            -- One row the menu's whole width, as the ornament's: the shelf's
            -- start and end at its ends, a page and a place between them
            -- (fill: equal cells, icons alone where the labels do not fit).
            local chips = {}
            for _i, c in ipairs(UI.moveChips(mirrored)) do
                chips[#chips + 1] = { icon = ICON[c.icon], text = TEXT[c.key],
                    enabled = (c.step and bw:_curatedCanStep(fp, c.step))
                        or (c.edge and not bw:_curatedAtEdge(fp, c.edge))
                        or (c.page and bw:_curatedCanPage(fp, c.page)) or false,
                    callback = function()
                        if c.step then step(c.step)
                        elseif c.page then
                            owed:now()   -- the next page counts from the one on screen
                            after(bw:_curatedToPage(fp, c.page))
                        else edge(c.edge) end
                    end }
            end
            blocks[#blocks + 1] = { type = "chips", fill = true, items = chips }
            if Device:isTouchDevice() then
                -- A tap on another book picks that one up (no need to say).
                blocks[#blocks + 1] = { type = "hint",
                    text = _("Long-press another book or ornament to swap their places.") }
            end
        elseif hand then
            -- A collection's shelf that cannot be ordered by hand yet: why,
            -- and the way to put it right.
            local text
            if why == "boxes" then
                text = _("This shelf boxes each series together, so its books cannot be placed one by one. Turn series boxes off in the shelf editor to move books by hand.")
            elseif why == "unordered" then
                text = _("This collection is not in an order of your own yet: KOReader may be sorting it. Placing books by hand starts from the order on screen, and turns KOReader's own sorting of this collection off.")
            else
                text = _("This shelf is sorted another way, so its books cannot be moved by hand.")
            end
            blocks[#blocks + 1] = { type = "summary", text = text }
            local items = {}
            if why == "unordered" then
                items[#items + 1] = { text = _("Place by hand"), callback = function()
                    if bw:_curatedStartOrder() then
                        bw:_curatedShow(fp)
                        if d then d:refresh() end
                    end
                end }
            end
            if why == "sort" then
                items[#items + 1] = { text = _("Sort by collection order"), callback = function()
                    bw:_curatedUseShelfOrder()
                    bw:_curatedShow(fp)
                    if d then d:refresh() end
                end }
            end
            if #items > 0 then blocks[#blocks + 1] = { type = "chips", items = items } end
        end
        local function changed() after(true) end
        local extras = {}
        if bw:_curatedPoseOffered() then
            -- How the book stands, one of three, and its Size, on one line
            -- (maintainer): Spine is a choice of its own, so the way back to
            -- it shows, and the one picked is always lit.
            blocks[#blocks + 1] = { type = "stepper",
                seg = { items = bw:_curatedPoseItems(), active = bw:_curatedPose(fp),
                        on_pick = function(key)
                            if bw:_curatedSetPose(fp, key) then changed() end
                        end },
                value = tostring(bw:_curatedSize(fp)) .. "%",
                on_dec = size(-1), on_inc = size(1),
                -- A tap on the size puts it back to 100% (as the ornament
                -- menu's values); at 100% a plain label.
                on_reset = bw:_curatedSize(fp) ~= 100 and function()
                    if bw:_curatedSetSize(fp, 100) then changed() end
                end or nil }
        end
        if hand then
            extras[#extras + 1] = { icon = UI.ICON_REMOVE, text = _("Remove from collection"), callback = takeOff }
        end
        -- Add ornament after the book's own actions (maintainer). Only
        -- where a piece would show: a spine shelf's top level, with Modules >
        -- On the shelf on.
        local on_shelf = true
        pcall(function()
            local Store = require("lib/bookshelf_settings_store")
            if Store.microOnShelf then on_shelf = Store.microOnShelf() and true or false end
        end)
        local top = not (bw._drilldown_path and #bw._drilldown_path > 0)
        if on_shelf and top and bw._isSpineMode and bw:_isSpineMode() then
            extras[#extras + 1] = { icon = UI.ICON_ORNAMENT, text = _("Add ornament") .. "\xE2\x80\xA6",
                callback = standPiece }
        end
        for _i, o in ipairs(openers()) do extras[#extras + 1] = o end
        -- The menu's whole width, in even rows where the words do not fit
        -- one line (a collection's four: two and two). No Reset (maintainer):
        -- each control above undoes itself.
        blocks[#blocks + 1] = { type = "chips", fill = "wrap", items = extras }
        return { blocks = blocks }
    end
    bw._tap_selected_fp = fp
    -- The books stand upright while one is arranged among them; drawn again
    -- anyway, to lift the book.
    bw:_arrangeOpen()
    bw:_curatedRedraw()
    d = require("lib/bookshelf_page_dialog").show{
        title = titleText,
        page = page,
        on_close = function()
            -- Size steps were kept in memory: written once, now.
            pcall(function() TabModel().flush() end)
            -- The book put down; handed to the piece's menu, the books stay
            -- upright under it.
            local down = bw._tap_selected_fp == fp
            if down then bw._tap_selected_fp = nil end
            if not handing then putDown(down)
            else
                local due = owed:take()
                if down or due then bw:_curatedRedraw(due and { fp = fp } or nil) end
            end
        end,
        anchor = function()
            local cw = d and d.frame and d.frame:getSize().w
            if not cw then return nil end
            if bw.hasTopPanel and bw:hasTopPanel() then
                return { x = math.floor((Screen:getWidth() - cw) / 2), y = 0, w = cw, h = Screen:scaleBySize(8) }
            end
            local r = bw._shelfSlotRect and bw:_shelfSlotRect(fp)
            if r and r.y and r.h then
                local gap = Screen:scaleBySize(16)
                return { x = math.floor((Screen:getWidth() - cw) / 2), y = r.y - gap, w = cw, h = r.h + 2 * gap }
            end
        end,
    }
    local function onSwipeBook(ges)
        -- Only a book that can move: on a sorted shelf the swipe turns the
        -- page (onSwipeShelf).
        if not (hand and bw:_curatedArrangeable()) then return false end
        local r = bw._shelfSlotRect and bw:_shelfSlotRect(fp)
        if not (r and r.x and ges and ges.pos and ges.pos:intersectWith(r)) then return false end
        local by = UI.swipeStep(ges.direction, mirrored)
        if not by then return false end
        step(by)
        return true
    end
    -- pickUp(other): that book is picked up instead, so a whole shelf can be
    -- arranged without leaving the menu.
    local function pickUp(other)
        local item = bw:_bookOnPage(other)
        if item then
            title = item.title or title
            cur_book = item
        end
        if cur_book.filepath ~= other then cur_book = { filepath = other, title = title } end
        fp = other
        bw._tap_selected_fp = fp
        bw:_curatedRedraw(owed:take() and { fp = fp } or nil)
        d:refresh()
    end
    -- A tap on another book on the shelf: that one is picked up (maintainer:
    -- "tapping another book should switch to arranging the tapped book"). A
    -- tap on this book, or anywhere else off the menu, is the menu's own (it
    -- closes).
    local function onTapBook(ges)
        if not (ges and ges.pos) then return false end
        local frame = d.frame and d.frame.dimen
        if frame and ges.pos:intersectWith(frame) then return false end
        local target = bw:_curatedBookAt(ges.pos)
        if not target or target == fp then return false end
        if hand then
            if not Curated().has(list, target) then return false end
        else
            -- Any book on a sorted shelf, but a book: not a box, a folder
            -- or a source's own entry, which no look changes.
            if not plainBook((bw:_bookOnPage(target))) then return false end
        end
        pickUp(target)
        return true
    end
    -- A tap (or a hold) on a pinned piece: this menu gives way to the
    -- piece's own, which moves, adjusts and unpins it; a tap on a book from
    -- there comes back here (maintainer). The book is put down first.
    local function onTapPiece(ges)
        if not (ges and ges.pos and bw._shelfPieceAt and bw._spineModuleMenu) then return false end
        local frame = d.frame and d.frame.dimen
        if frame and ges.pos:intersectWith(frame) then return false end
        local piece = bw:_shelfPieceAt(ges.pos)
        if not piece then return false end
        handing = true
        d:_dismiss()
        -- Not opened after all (the piece gone meanwhile): Arrange is left.
        if not bw:_spineModuleMenu(piece) then putDown() end
        return true
    end
    -- A hold on a pinned piece: the book and the piece trade places
    -- (maintainer), the book staying picked up.
    local function onHoldPiece(ges)
        if not (ges and ges.pos and bw._shelfPieceAt) or not hand or not bw:_curatedArrangeable() then return false end
        local frame = d.frame and d.frame.dimen
        if frame and ges.pos:intersectWith(frame) then return false end
        local piece = bw:_shelfPieceAt(ges.pos)
        if not piece then return false end
        after(bw:_shelfSwap({ book = fp }, { piece = piece.id }))
        return true
    end
    -- A hold on another book: the two trade places (maintainer: "Long press
    -- another book to swap position").
    local function onHoldBook(ges)
        if not (ges and ges.pos) or not bw:_curatedArrangeable() then return false end
        local frame = d.frame and d.frame.dimen
        if frame and ges.pos:intersectWith(frame) then return false end
        local other = bw:_curatedBookAt(ges.pos)
        if not hand or not other or other == fp or not Curated().has(list, other) then return false end
        after(bw:_curatedSwap(fp, other))
        return true
    end
    -- A swipe on the shelf, off the picked-up book: the page turns and the
    -- menu stays, so a book can be sent to a place on another page.
    local function onSwipeShelf(ges)
        if not (ges and ges.pos) then return false end
        local frame = d.frame and d.frame.dimen
        if frame and ges.pos:intersectWith(frame) then return false end
        local by = UI.swipeStep(ges.direction, mirrored)
        if not by then return false end
        owed:now()   -- the page turned from is the one the last tap left
        if by == -1 then
            if bw._paginateNext then bw:_paginateNext() end
        elseif bw._paginatePrev then
            bw:_paginatePrev()
        end
        -- The turn keeps the book lifted while arranging (_paginateNext),
        -- so the page turned to is drawn once, with it up when it is there.
        return true
    end
    local handle = d.handleEvent
    function d:handleEvent(event)
        local ev = event.handler == "onGesture" and event.args and event.args[1]
        if ev and self.catchUp then self:catchUp() end
        if ev and ev.ges == "swipe" and (onSwipeBook(ev) or onSwipeShelf(ev)) then return true end
        if ev and ev.ges == "tap" and onTapPiece(ev) then return true end
        if ev and ev.ges == "tap" and onTapBook(ev) then return true end
        if ev and ev.ges == "hold" and onHoldPiece(ev) then return true end
        if ev and ev.ges == "hold" and onHoldBook(ev) then return true end
        return handle(self, event)
    end
    return d
end

end
