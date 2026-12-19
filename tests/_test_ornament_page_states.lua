-- tests/_test_ornament_page_states.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
package.loaded["logger"] = { dbg = function() end, info = function() end,
                             warn = function() end, err = function() end }
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local src = io.open("lib/bookshelf_widget.lua"):read("*a")

local function method(name)
    local body = src:match("\n(function BookshelfWidget:" .. name .. "%(.-\nend)\n")
    assert(body, name .. " not found")
    local W = {}
    local env = setmetatable({ BookshelfWidget = W, require = require, logger = package.loaded["logger"] },
                             { __index = _G })
    local f
    if _G.setfenv then f = assert(loadstring(body)); setfenv(f, env)
    else f = assert(load(body, name, "t", env)) end
    f()
    return W[name]
end

local function stub(cursor, skip)
    package.loaded["lib/bookshelf_ornament_deck"] = nil
    local D = dofile("lib/bookshelf_ornament_deck.lua")
    package.loaded["lib/bookshelf_ornament_deck"] = D
    local self = { _cursor = cursor, _spine_fetch_cache = { page_orn = {} }, builds = 0 }
    self._spineSkip = function() return skip or 0 end
    self._nShelves = function() return 2 end
    self._ornSig = function() return "sig" end
    -- The state kept across a restart (_test_orn_resume): none here.
    self._ornRemember = function() end
    self._ornSaved = function() return nil end
    self._ornKey = method("_ornKey")
    self._ornFirstState = method("_ornFirstState")
    self._ornDrill = function(me) return me.drill end
    self._spinePageFirsts = function(s, build, _dims)
        if build then
            s.builds = s.builds + 1
            s._spine_fetch_cache.page_orn["5:0"] = { n = 9, shelf = 4, bnd = 2, owed = {} }
        end
    end
    return self, D
end

t.test("the chip's first page starts from nothing, with no map build", function()
    local self = stub(1, 0)
    local st = method("_ornStartState")(self)
    eq(st.n, 0); eq(self.builds, 0)
end)

t.test("a drill-in's first page starts at its own place in the deck, the same every visit", function()
    -- Spines on Auto's Level 2 showed every author the same pieces in the
    -- same places (maintainer, 2026-10-11).
    package.loaded["lib/bookshelf_ornaments"] = { hash = function(s)
        local h = 0
        for i = 1, #s do h = (h * 31 + s:byte(i)) % 2147483647 end
        return h
    end }
    local a = stub(1, 0); a.drill = "author:Aeschylus::Aeschylus:1"
    local b = stub(1, 0); b.drill = "author:Jane Austen::Jane Austen:1"
    local na, nb = method("_ornStartState")(a).n, method("_ornStartState")(b).n
    assert(na ~= 0 and nb ~= 0 and na ~= nb, "drill-ins start at the top of the deck, or at the same card")
    local again = stub(1, 0); again.drill = a.drill
    eq(method("_ornStartState")(again).n, na, "a drill-in deals differently on a second visit")
    eq(a.builds, 0)
    package.loaded["lib/bookshelf_ornaments"] = nil
end)

t.test("a known page's state is used without building the map", function()
    local self = stub(5, 0)
    self._spine_fetch_cache.page_orn["5:0"] = { n = 3, shelf = 2, bnd = 1, owed = {} }
    self._spine_fetch_cache.orn_sig = "sig"
    eq(method("_ornStartState")(self).n, 3); eq(self.builds, 0)
end)

t.test("an unknown page builds the map once and uses what it recorded", function()
    -- Exact from the first page: a reader's swaps place pieces by the deal's
    -- order, so borrowing a nearby page's state would move them.
    local self = stub(5, 0)
    self._spine_fetch_cache.orn_sig = "sig"
    eq(method("_ornStartState")(self).n, 9); eq(self.builds, 1)
end)

t.test("with the shelf's ornaments off it asks nothing: no map, no states", function()
    -- A shelf with Ornaments: Off still built the whole page map on a page
    -- turn after its list changed, to find where pieces it never shows start.
    package.loaded["lib/bookshelf_ornaments"] = { frequency = function() return 0 end }
    local self = stub(5, 0)
    self._spine_fetch_cache.orn_sig = "sig"
    local asked = 0
    self._spinePageFirsts = function() asked = asked + 1 end
    method("_ornStartState")(self)
    package.loaded["lib/bookshelf_ornaments"] = nil
    eq(asked, 0, "looked at the page map for a shelf with no ornaments")
    eq(next(self._spine_fetch_cache.page_orn), nil, "recorded a state for a shelf with no ornaments")
end)

t.test("no map (a windowed source): the nearest earlier known page, never a crash", function()
    local self = stub(7, 0)
    self._spine_fetch_cache.orn_sig = "sig"
    self._spinePageFirsts = function() end
    self._spine_fetch_cache.page_orn["3:0"] = { n = 4, shelf = 2, bnd = 0, owed = {} }
    eq(method("_ornStartState")(self).n, 4)
end)

t.test("a borrowed state is kept: the page deals from it on every later render", function()
    -- PW5: page 6 dealt from one borrowed state while parked and from
    -- another half a minute after the book closed, so its pieces swapped on
    -- screen (maintainer). Once a page has borrowed, that is its state.
    local self = stub(7, 0)
    self._spine_fetch_cache.orn_sig = "sig"
    eq(method("_ornStartState")(self).n, 9, "test premise: the nearest earlier page (5:0) is borrowed")
    self._spine_fetch_cache.page_orn["6:0"] = { n = 4, shelf = 3, bnd = 1, owed = {} }
    eq(method("_ornStartState")(self).n, 9, "a later render borrowed a different state")
end)

t.test("a changed signature drops every state but the current page's, unless it was a shuffle", function()
    local self, D = stub(5, 0)
    self._spine_fetch_cache.page_orn = { ["5:0"] = { n = 3, shelf = 2, bnd = 1, owed = {} },
                                         ["9:0"] = { n = 7, shelf = 4, bnd = 1, owed = {} } }
    self._spine_fetch_cache.orn_sig, self._spine_fetch_cache.orn_epoch = "old", D.epoch()
    eq(method("_ornStartState")(self).n, 3, "a swap lost the current page's state")
    eq(self._spine_fetch_cache.page_orn["9:0"], nil, "a later page's stale state survived")
    self._spine_fetch_cache.orn_sig = "old"
    D.shuffle({ "a", "b" })
    self._spinePageFirsts = function() end
    eq(method("_ornStartState")(self).n, 0, "a shuffle kept the old layout")
end)

t.test("the render plans from the start state and records the next page's", function()
    local b = src:match("\nfunction BookshelfWidget:_spinePagePlan%(.-%)\n(.-)\nend\n")
    assert(b:find("opts.orn_state   = self:_ornStartState({ content_w = content_w, shelf_h = shelf_h })", 1, true))
    assert(b:find("c.page_orn[self:_ornKey(self._cursor + (plan.next_item - 1), plan.next_skip or 0)] = plan.orn_end", 1, true))
end)

t.test("the page map records every page's state", function()
    -- The plan is _spineFirstsOf's; the shelf's own map hands it the fetch
    -- cache to record into, a what-if list hands none.
    local b = src:match("\nfunction BookshelfWidget:_spineFirstsOf%(items, dims, c%)\n(.-)\nend\n")
    assert(b and b:find("for k, st in pairs(plan.page_orn or {}) do", 1, true))
    local own = src:match("\nfunction BookshelfWidget:_spinePageFirsts%(build, dims%)\n(.-)\nend\n")
    assert(own and own:find("self:_spineFirstsOf(items, d, c)", 1, true), "the shelf's own map records no page states")
end)

t.test("shuffle ornaments reshuffles the saved order and forgets every page", function()
    local b = src:match("\nfunction BookshelfWidget:onBookshelfShuffleOrnaments%(.-%)\n(.-)\nend\n")
    assert(b and b:find('require("lib/bookshelf_ornament_deck").shuffle(self.chip)', 1, true))
    assert(b:find("self:_dropOrnPages(false)", 1, true))
end)

t.test("a refetch of the same list keeps the page states; a changed list drops them", function()
    -- The fetch cache lives 30s. Dropping the states with it made every page
    -- turn after half a minute's reading rebuild the whole page map.
    local fetch = method("_spineCachedFetch")
    local list = { { filepath = "/a" }, { filepath = "/b" }, { filepath = "/c" } }
    local self = { chip = "all", _drilldown_path = nil, _cursor = 2 }
    self._fetchChipItems = function() local o = {} for i, x in ipairs(list) do o[i] = x end return o end
    self._prepareSpineItems = function(_, items) return items end
    self._spineItemsSig = method("_spineItemsSig")
    self._extractionHoldsOrder = self._extractionHoldsOrder or function() return false end
    self._anchorSpineCursor = method("_anchorSpineCursor")
    self._setSpineCursor = self._setSpineCursor or function(s, c, k) s._cursor, s._skip = c, k or 0 end
    self._spineSkip = self._spineSkip or function(s) return s._skip or 0 end
    self._ornKey = self._ornKey or method("_ornKey")
    self._spineSkip = function() return 0 end
    self._ornKey = method("_ornKey")
    self._ornFirstState = method("_ornFirstState")
    self._ornDrill = function(me) return me.drill end
    fetch(self, 400)
    local c = self._spine_fetch_cache
    c.page_orn, c.orn_sig, c.orn_epoch = { ["2:0"] = { n = 5, shelf = 2, bnd = 0, owed = {} },
                                           ["9:0"] = { n = 8, shelf = 4, bnd = 1, owed = {} } }, "s", 0
    c.at = 0                                     -- expired
    fetch(self, 400)
    assert(self._spine_fetch_cache ~= c, "test premise: the cache was not refetched")
    eq(self._spine_fetch_cache.page_orn["2:0"].n, 5, "the same list lost its page states")
    eq(self._spine_fetch_cache.orn_sig, "s")
    self._spine_fetch_cache.at = 0
    table.remove(list, 2)
    fetch(self, 400)
    -- A changed list (a book closed: its status, its progress) re-learns
    -- every page but the one on screen, which keeps dealing as it did: the
    -- shelf must not reshuffle under the reader (maintainer).
    local po = self._spine_fetch_cache.page_orn
    eq(po and po["2:0"] and po["2:0"].n, 5, "a changed list reshuffled the page on screen")
    eq(po and po["9:0"], nil, "a changed list kept another page's stale state")
end)

-- ── A reordered list keeps the page's first book ───────────────────────────
-- Home sorts by last opened: opening a book moves it to the front, and every
-- book before its old place shifts along one. The cursor is a POSITION, so
-- the page's first book changed under the reader a few seconds after a book
-- closed (maintainer: "keep the first book on the shelf stable").
local function anchorRun(before, after, cursor)
    local fetch = method("_spineCachedFetch")
    local list = {}
    for i, n in ipairs(before) do list[i] = { filepath = "/" .. n } end
    local self = { chip = "all", _cursor = cursor }
    self._fetchChipItems = function() local o = {} for i, x in ipairs(list) do o[i] = x end return o end
    self._prepareSpineItems = function(_, items) return items end
    self._spineItemsSig = method("_spineItemsSig")
    self._extractionHoldsOrder = self._extractionHoldsOrder or function() return false end
    self._anchorSpineCursor = method("_anchorSpineCursor")
    self._setSpineCursor = self._setSpineCursor or function(s, c, k) s._cursor, s._skip = c, k or 0 end
    self._spineSkip = self._spineSkip or function(s) return s._skip or 0 end
    self._ornKey = self._ornKey or method("_ornKey")
    self._spineSkip = function(s) return s._skip or 0 end
    self._setSpineCursor = function(s, c, k) s._cursor, s._skip = c, k or 0 end
    self._ornKey = method("_ornKey")
    self._ornFirstState = method("_ornFirstState")
    self._ornDrill = function(me) return me.drill end
    fetch(self, 400)
    local c = self._spine_fetch_cache
    c.page_orn, c.orn_sig = { [cursor .. ":0"] = { n = 5, shelf = 2, bnd = 0, owed = {} } }, "s"
    c.at = 0
    list = {}
    for i, n in ipairs(after) do list[i] = { filepath = "/" .. n } end
    fetch(self, 400)
    return self
end

t.test("reordered: the page keeps its first book", function()
    -- g (after the page) opened: it moves to the front, d shifts from 4 to 5
    local self = anchorRun({ "a", "b", "c", "d", "e", "f", "g", "h" },
                           { "g", "a", "b", "c", "d", "e", "f", "h" }, 4)
    eq(self._cursor, 5, "the page no longer starts at d")
    local po = self._spine_fetch_cache.page_orn
    eq(po and po["5:0"] and po["5:0"].n, 5, "the page's deal state did not move with it")
end)

t.test("reordered: the page's own first book opened, the page starts at the next one", function()
    local self = anchorRun({ "a", "b", "c", "d", "e", "f", "g", "h" },
                           { "d", "a", "b", "c", "e", "f", "g", "h" }, 4)
    eq(self._cursor, 5, "the page jumped with the book that moved to the front")
end)

t.test("reordered: a book opened from before the page leaves it where it was", function()
    local self = anchorRun({ "a", "b", "c", "d", "e", "f", "g", "h" },
                           { "b", "a", "c", "d", "e", "f", "g", "h" }, 4)
    eq(self._cursor, 4)
end)

t.test("a per-book change expires the fetch, and the same list keeps its page states", function()
    -- Review: closing a book (Repo.invalidateProgressCache) cleared the whole
    -- fetch cache, so every return to the shelf at page > 1 rebuilt the map.
    local fetch, expire = method("_spineCachedFetch"), method("_expireSpineFetch")
    local list = { { filepath = "/a" }, { filepath = "/b" } }
    local self = { chip = "all" }
    self._fetchChipItems = function() return { list[1], list[2] } end
    self._prepareSpineItems = function(_, items) return items end
    self._spineItemsSig = method("_spineItemsSig")
    self._extractionHoldsOrder = self._extractionHoldsOrder or function() return false end
    self._anchorSpineCursor = method("_anchorSpineCursor")
    self._setSpineCursor = self._setSpineCursor or function(s, c, k) s._cursor, s._skip = c, k or 0 end
    self._spineSkip = self._spineSkip or function(s) return s._skip or 0 end
    self._ornKey = self._ornKey or method("_ornKey")
    fetch(self, 400)
    self._spine_fetch_cache.page_orn = { ["2:0"] = { n = 3, shelf = 2, bnd = 0, owed = {} } }
    expire(self)
    local before = self._spine_fetch_cache
    fetch(self, 400)
    assert(self._spine_fetch_cache ~= before, "an expired fetch was served")
    eq(self._spine_fetch_cache.page_orn["2:0"].n, 3, "the page states went with the expired fetch")
    local w = io.open("lib/bookshelf_widget.lua"):read("*a")
    local hook = w:match("self%._on_book_invalidated = function%(fp%)(.-)\n    end\n")
    assert(hook and hook:find("bw:_expireSpineFetch()", 1, true), "a book's invalidation still drops the page states")
end)

t.test("a shelf editor change keeps the page on screen's deal: no whole-shelf layout", function()
    -- Issue 658: every preview while the editor was open dropped the whole
    -- fetch cache, and the page on screen, with no deal state left, laid out
    -- the whole shelf before it to find one: minutes on 15,000 books.
    local after = method("_afterChipEdit")
    local function shelf()
        local self = { _cursor = 9, _drilldown_path = {}, rebuilt = 0 }
        self._spineSkip = function() return 0 end
        self._ornKey = method("_ornKey")
        self._dropOrnPages = method("_dropOrnPages")
        self._markOpdsNav = function() end
        self._rebuild = function(s) s.rebuilt = s.rebuilt + 1 end
        self._spine_fetch_cache = { at = os.time(), page_firsts = { 1, 5, 9 },
            page_orn = { ["9:0"] = { n = 8, shelf = 4, bnd = 1, owed = {} },
                         ["5:0"] = { n = 4, shelf = 2, bnd = 0, owed = {} } } }
        return self
    end
    local saved_ui = rawget(_G, "UIManager")
    UIManager = { setDirty = function() end }
    local self = shelf()
    local c = self._spine_fetch_cache
    after(self, { fetch_changed = true })
    eq(self._spine_fetch_cache, c, "the fetch cache was dropped")
    assert(c.at == -math.huge, "the list is not fetched again")
    eq(c.page_firsts, nil, "a stale page map was kept")
    eq(c.page_orn["9:0"].n, 8, "the page on screen lost its deal")
    eq(c.page_orn["5:0"], nil, "another page's stale deal was kept")
    eq(self.rebuilt, 1)
    -- Another source: nothing of the old list is kept.
    self = shelf()
    after(self, { source_changed = true, fetch_changed = true })
    eq(self._spine_fetch_cache, nil, "another source's list kept the old one's")
    UIManager = saved_ui
end)

t.test("an open-ended feed neither reads nor writes another chip's page states", function()
    -- Review: an OPDS window returns before replacing the fetch cache, so the
    -- deal states read and recorded were the previous chip's.
    local fetch = method("_spineCachedFetch")
    local self = { chip = "opds", _spine_fetch_cache = { key = "all|", items = {}, at = os.time(), page_orn = {} } }
    self._fetchChipItems = function() return { opds_open_ended = true } end
    self._prepareSpineItems = function(_, items) return items end
    self._spineItemsSig = method("_spineItemsSig")
    self._extractionHoldsOrder = self._extractionHoldsOrder or function() return false end
    self._anchorSpineCursor = method("_anchorSpineCursor")
    self._setSpineCursor = self._setSpineCursor or function(s, c, k) s._cursor, s._skip = c, k or 0 end
    self._spineSkip = self._spineSkip or function(s) return s._skip or 0 end
    self._ornKey = self._ornKey or method("_ornKey")
    fetch(self, 400)
    eq(self._spine_fetch_live, false, "the open-ended fetch left the cache marked live")
    local st_self = stub(9, 0)
    st_self._spine_fetch_live = false
    st_self._spine_fetch_cache.page_orn["9:0"] = { n = 7, shelf = 1, bnd = 0, owed = {} }
    eq(method("_ornStartState")(st_self).n, 0, "a feed page read another chip's state")
    eq(st_self.builds, 0, "a feed page built another chip's page map")
    local b = src:match("\nfunction BookshelfWidget:_spinePagePlan%(.-%)\n(.-)\nend\n")
    assert(b:find("if c and self._spine_fetch_live ~= false and plan.orn_end and plan.next_item then", 1, true),
        "a feed page records its end state into another chip's cache")
end)

t.test("the deal-state signature changes when the enabled pieces change, not only their count", function()
    -- Review: one piece off and another on kept the count, so every recorded
    -- state survived a pool whose widths and page starts had changed.
    local sigf = method("_ornSig")
    local pool = { { name = "a" }, { name = "b" } }
    local saved = package.loaded["lib/bookshelf_ornaments"]
    package.loaded["lib/bookshelf_ornaments"] = { list = function() return pool end, frequency = function() return 1 end }
    local self = stub(1, 0)
    self._nShelves = function() return 2 end
    local s1 = sigf(self)
    pool = { { name = "a" }, { name = "c" } }        -- same count, a new list
    local s2 = sigf(self)
    package.loaded["lib/bookshelf_ornaments"] = saved
    assert(s1 ~= s2, "swapping which pieces are on kept the signature")
end)

-- ── Held order while books are extracted ───────────────────────────────────
-- A book KOReader has not read yet is titled by its file name ("Anthony
-- Trollope - The Eustace Diamonds" under A), and moves when it is read (to
-- E). A big extraction reordered a title-sorted shelf on every refetch, so
-- the books moved under the reader and each turn rebuilt the page map. While
-- BIM extracts, a refetch that brings back the same books in a new order
-- keeps the order on screen, with the new records; a new book is taken.
local function holdRun(before, after, holds)
    local fetch = method("_spineCachedFetch")
    local recs = {}
    local function rec(n) recs[n] = recs[n] or { filepath = "/" .. n, v = 1 }; return recs[n] end
    local list = {}
    for i, n in ipairs(before) do list[i] = rec(n) end
    local self = { chip = "all", _cursor = 1 }
    self._fetchChipItems = function() local o = {} for i, x in ipairs(list) do o[i] = x end return o end
    self._prepareSpineItems = function(_, items) return items end
    self._spineItemsSig = method("_spineItemsSig")
    self._extractionHoldsOrder = self._extractionHoldsOrder or function() return false end
    self._anchorSpineCursor = method("_anchorSpineCursor")
    self._heldExtractionOrder = method("_heldExtractionOrder")
    self._extractionHoldsOrder = function() return holds end
    self._spineSkip = function(s) return s._skip or 0 end
    self._setSpineCursor = function(s, c, k) s._cursor, s._skip = c, k or 0 end
    self._ornKey = method("_ornKey")
    self._ornFirstState = method("_ornFirstState")
    self._ornDrill = function(me) return me.drill end
    fetch(self, 400)
    local c = self._spine_fetch_cache
    c.page_orn, c.orn_sig = { ["1:0"] = { n = 5, shelf = 2, bnd = 0, owed = {} },
                              ["4:0"] = { n = 7, shelf = 3, bnd = 0, owed = {} } }, "s"
    c.at = 0
    list = {}
    for i, n in ipairs(after) do
        list[i] = { filepath = "/" .. n, v = 2 }   -- a fresh record each refetch
    end
    fetch(self, 400)
    return self
end
local function names(items)
    local o = {}
    for i, it in ipairs(items) do o[i] = it.filepath:sub(2) end
    return table.concat(o, ",")
end

t.test("while extracting, a reorder of the same books keeps the order and the page states", function()
    local self = holdRun({ "a", "b", "c", "d", "e" }, { "b", "c", "a", "d", "e" }, true)
    local c = self._spine_fetch_cache
    eq(names(c.items), "a,b,c,d,e", "the books moved under the reader")
    eq(c.items[1].v, 2, "kept the old records instead of the fresh ones")
    eq(c.page_orn and c.page_orn["4:0"] and c.page_orn["4:0"].n, 7, "a held list lost its later pages' states")
end)

t.test("while extracting, a new book is taken at once, in its sorted place", function()
    local self = holdRun({ "a", "b", "c" }, { "new", "a", "b", "c" }, true)
    eq(names(self._spine_fetch_cache.items), "new,a,b,c")
end)

t.test("with nothing to hold for, a reorder is taken as before", function()
    local self = holdRun({ "a", "b", "c", "d" }, { "d", "a", "b", "c" }, false)
    eq(names(self._spine_fetch_cache.items), "d,a,b,c")
end)

t.test("only shelves sorted wholly by what extraction changes hold, and only while BIM extracts", function()
    local holds = method("_extractionHoldsOrder")
    local tab, busy = nil, true
    package.loaded["lib/bookshelf_tab_model"] = { getById = function() return tab end }
    package.loaded["bookinfomanager"] = { isExtractingInBackground = function() return busy end }
    local self = { chip = "x" }
    tab = { sort_priority = { { key = "title" } } }
    eq(holds(self), true, "a title shelf did not hold")
    tab = { sort_priority = { { key = "series_name" }, { key = "series_index" }, { key = "title" } } }
    eq(holds(self), true)
    tab = { sort_priority = { { key = "last_opened" } } }
    eq(holds(self), false, "Recently read held a book that should move to the front")
    tab = { sort_priority = { { key = "read_status" }, { key = "title" } } }
    eq(holds(self), false, "a finished book's move was held")
    tab = { sort_priority = { { key = "date_added" } } }
    eq(holds(self), false)
    tab = {}
    eq(holds(self), false, "the default sort was held")
    tab, busy = { sort_priority = { { key = "title" } } }, false
    eq(holds(self), false, "held with nothing extracting")
    package.loaded["lib/bookshelf_tab_model"] = nil
    package.loaded["bookinfomanager"] = nil
end)

t.test("stacks and anything without a path are never held", function()
    local held = method("_heldExtractionOrder")
    local self = {}
    eq(held(self, { { filepath = "/a" }, { filepath = "/b" } },
                  { { filepath = "/b" }, { filepath = "/a" } }) ~= nil, true, "test premise")
    eq(held(self, { { filepath = "/a", books = {} }, { filepath = "/b" } },
                  { { filepath = "/b" }, { filepath = "/a", books = {} } }), nil, "held a stack")
    eq(held(self, { { filepath = "/a" }, { module = "m" } },
                  { { module = "m" }, { filepath = "/a" } }), nil, "held a module")
    eq(held(self, { { filepath = "/a" }, { filepath = "/b" } },
                  { { filepath = "/a" }, { filepath = "/b" } }), nil, "an unchanged order counts as held")
end)

-- Issue 588: a fetch-mode source's level is its own list, not KOReader's
-- book data, so a cover being extracted or the 30 s age does not make the
-- shelf ask for the whole level again (OrbitShelf saw 17 fetches in a
-- minute of paging). sourceChanged (at = 0) and an explicit expiry still do.
t.test("a fetch-mode source's level is kept until it is expired, whatever its age", function()
    local fetch, expire = method("_spineCachedFetch"), method("_expireSpineFetch")
    local calls = 0
    local self = { chip = "orbit", _cursor = 1 }
    self._fetchChipItems = function() calls = calls + 1; return { { filepath = "/a" }, { filepath = "/b" } } end
    self._prepareSpineItems = function(_, items) return items end
    self._spineItemsSig = method("_spineItemsSig")
    self._anchorSpineCursor = method("_anchorSpineCursor")
    self._extractionHoldsOrder = function() return false end
    self._heldExtractionOrder = method("_heldExtractionOrder")
    self._spineSkip = function(s) return s._skip or 0 end
    self._setSpineCursor = function(s, c, k) s._cursor, s._skip = c, k or 0 end
    self._ornKey = method("_ornKey")
    self._ornFirstState = method("_ornFirstState")
    self._ornDrill = function() return nil end
    local paged = true
    self._spineListFromPagedSource = function() return paged end
    fetch(self, 400); eq(calls, 1)
    self._spine_fetch_cache.at = os.time() - 120          -- two minutes old
    fetch(self, 400); eq(calls, 1, "a source's level was fetched again for its age")
    self._spine_fetch_cache.at = 0                         -- sourceChanged
    fetch(self, 400); eq(calls, 2, "sourceChanged did not fetch the level again")
    expire(self)
    fetch(self, 400); eq(calls, 3, "an expiry did not fetch the level again")
    -- An ordinary shelf, its list fetched while not from a source.
    paged = false
    self._spine_fetch_cache = nil
    fetch(self, 400); eq(calls, 4)
    self._spine_fetch_cache.at = os.time() - 120
    fetch(self, 400); eq(calls, 5, "an ordinary shelf kept a stale list")
end)

t.test("extraction expires the spine list only for a list KOReader's data fills", function()
    local src = io.open("lib/bookshelf_widget.lua"):read("*a")
    assert(src:find("if not self:_spineListFromPagedSource() then self:_expireSpineFetch() end", 1, true),
        "a cover extracted still makes a fetch-mode source's shelf fetch its whole level")
end)

-- Maintainer, rig: Swap ornament changed the pinned piece but the shelf
-- kept drawing the old one: the page was reused, its signature naming the
-- piece by its id alone, which a swap keeps.
t.test("a pinned piece swapped for another ornament changes the page's signature", function()
    local sig = method("_spineItemsSig")
    local a = sig(nil, { { filepath = "/a.epub" }, { shelf_module = { id = "sm_1", ornament = "cactus.svg" } } })
    local b = sig(nil, { { filepath = "/a.epub" }, { shelf_module = { id = "sm_1", ornament = "teapot.svg" } } })
    assert(a ~= b, "the same signature for a different ornament")
    local c = sig(nil, { { filepath = "/a.epub" }, { shelf_module = { id = "sm_1", ornament = "cactus.svg" } } })
    assert(a == c, "the same page read as a different one")
end)

t.test("the spine shelf's kept list knows which ornament a pinned piece is", function()
    local body = src:match("\nfunction BookshelfWidget:_spineCachedFetch%(n%)\n(.-)\nend\n")
    assert(body and body:find('tostring(m.w) .. ":" .. tostring(m.ornament or "")', 1, true),
        "a swapped piece kept the old list for 30 s")
end)

t.test("a pinned piece's item in the shelf's list names its ornament", function()
    -- That id keys the spine plan's cache and the kept pages: a swap keeps
    -- the piece's id and width, so the old picture was drawn again (rig).
    local SM = dofile("lib/bookshelf_shelf_modules.lua")
    local a = SM.insertItems({ { filepath = "/a" } }, { { id = "sm_1", after = 1, w = 1, ornament = "cactus.svg" } })
    local b = SM.insertItems({ { filepath = "/a" } }, { { id = "sm_1", after = 1, w = 1, ornament = "teapot.svg" } })
    assert(a[2].id ~= b[2].id, "the same item for another ornament: " .. tostring(a[2].id))
end)

t.done()
