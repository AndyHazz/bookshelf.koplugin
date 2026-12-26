-- tests/_test_spine_follow_page.lua
-- One compose per action: what a caller asks to keep in view (a book set
-- down in Arrange, a pinned piece) is followed INSIDE the one compose that
-- draws the shelf (BookshelfWidget:_spineFollowPage), right after the page
-- is cut: the page at the cursor planned alone (_spinePagePlan), and while
-- it does not hold the book, one page on as a swipe turns. The plan of the
-- page it settles on is handed to the rows build, so that page is planned
-- once.
--
-- Here with the real SpineShelf.plan over the headless binding fixture, the
-- lean wishes forced (Lean.pick) so leaning books push books off a page, and
-- the widget's methods compiled from the source.
--
-- Usage (from plugin root): lua tests/_test_spine_follow_page.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
package.loaded["ui/uimanager"] = package.loaded["ui/uimanager"] or
    { setDirty = function() end, close = function() end, show = function() end }
local SS = require("lib/bookshelf_spine_shelf")
local Lean = require("lib/bookshelf_lean")
local Shelf = F.configure(SS)

local SRC = io.open("lib/bookshelf_widget.lua"):read("*a")
local Screen = { scaleBySize = function(_s, n) return n end }
local function method(name, env)
    local args, body = SRC:match("\nfunction BookshelfWidget:" .. name .. "%((.-)%)\n(.-)\nend\n")
    assert(body, name .. " moved")
    local code = "local self" .. (args ~= "" and (", " .. args) or "") .. " = ...\n" .. body
    local e = setmetatable(env or { Screen = Screen }, { __index = _G })
    local f
    if _G.setfenv then f = assert(loadstring(code, name)); setfenv(f, e)
    else f = assert(load(code, name, "t", e)) end
    return f
end

-- The shelf's own methods: the follow, its plan and the page walk, from
-- lib/bookshelf_widget.lua; where the book stands and whether a plan holds
-- it, from lib/bookshelf_widget_curated.lua.
local W = {}
for _i, n in ipairs({ "_spinePagePlan", "_spineFollowPage", "_spineStep", "_setSpineCursor",
                      "_spineSkip", "_spineListKey", "_spineHist", "_planPageBooks", "_buildSpineRows", "_ornKey" }) do
    W[n] = method(n)
end
dofile("lib/bookshelf_widget_curated.lua")(W)

local function book(name) return { filepath = "/" .. name, title = name, pages = 300 } end
-- Leaning wishes: every third book leans hard, so a page holds fewer books
-- leaning than standing.
local function withWishes(fn)
    local real = Lean.pick
    Lean.pick = function(fp)
        local n = tonumber(tostring(fp):match("(%d+)$"))
        if n and n % 3 == 2 then return (n % 2 == 0) and 6 or -6 end
        return nil
    end
    local ok, err = pcall(fn)
    Lean.pick = real
    if not ok then error(err, 0) end
end

-- shelfOf(list) -> a shelf on cursor 1 that composes as the widget does:
-- the page cut, the follow, the rows built (SpineShelf.rowWidget stood in).
local function shelfOf(list)
    local s = setmetatable({ chip = "c", _cursor = 1, _total_items = #list, lean = true,
                             _spine_hist = {}, _spine_hist_key = "c|0", plans = 0, maps = 0 },
                           { __index = W })
    s._isSpineMode = function() return true end
    s._spineLean = function(me) return me.lean and not me._arranging end
    s._spinePlanBase = function(me)
        return { content_w = 300, row_h = 300, gap = 0, group_gap = 12, face_out = "none", lean = me:_spineLean() }
    end
    s._seriesBoxPlain = function() return false end
    s._ornStartState = function() return nil end
    s._viewSize = function() return #list end
    s._syncPageFromCursor = function(me) me.page = me._cursor end
    s._askDirections = function() end
    s._takeFetchedPage = function(me, all, hint, view)
        me:_syncPageFromCursor()
        local items = {}
        for i = 0, view - 1 do items[i + 1] = all[me._cursor + i] end
        return items
    end
    s._spinePageFirsts = function(me) me.maps = me.maps + 1; return { 1 } end
    s._spineCachedFetch = function() error("the follow fetched the list again") end
    -- The rows build's helpers: nothing of them is under test here.
    s._shelfCallbacks = function() return {} end
    s._noteSpineRows = function() end
    s._layoutPrimitives = function() return 16 end
    s._rowGap = function() return 30 end
    s._spineTwistStacks = function() return false end
    s._spineColors = function() return nil end
    s._spineShowAuthor = function() return false end
    s._inBoxSet = function() return false end
    function s.compose(me)
        local items = me:_takeFetchedPage(list, nil, #list)
        items = me:_spineFollowPage(items, list, nil, #list, 300, 300, 2, false, false)
        me:_buildSpineRows(items, 300, 300, 0, 2)
    end
    return s
end
-- counting(fn) -> fn run with SpineShelf.plan counted (and each plan given a
-- deal end, so the next page's start is recorded), and the count.
local function counting(fn)
    local real, rw = Shelf.plan, SS.rowWidget
    local n = 0
    Shelf.plan = function(items, opts)
        n = n + 1
        local p = real(items, opts)
        p.orn_end = p.orn_end or { n = n }
        return p
    end
    SS.rowWidget = function() return {} end
    local ok, err = pcall(fn)
    Shelf.plan, SS.rowWidget = real, rw
    if not ok then error(err, 0) end
    return n
end
local function plain(lean, items)
    SS.dropPlanCache()
    return Shelf.plan(items, { content_w = 300, row_h = 300, n_rows = 2, gap = 0, group_gap = 12,
                               face_out = "none", lean = lean })
end

local LIST = {}
for i = 1, 30 do LIST[i] = book("b" .. i) end

-- 17
t.test("the follow lands where a swipe from the leaning page turns", function()
    withWishes(function()
        local up, down = plain(false, LIST), plain(true, LIST)
        -- A book the standing page holds and the leaning one does not.
        assert(down.shown < up.shown, "leaning pushes no book off the page here")
        local target = LIST[down.shown + 1].filepath
        local s = shelfOf(LIST)
        s._spine_follow = { fp = target }
        counting(function() s:compose() end)
        eq(s._cursor, 1 + down.next_item - 1)
        eq(s:_spineSkip(), down.next_skip or 0)
        eq(#s._spine_hist, 1, "a back swipe does not return to the page left")
        eq(s._spine_hist[1].c, 1)
        assert(s:_bookOnPage(target), "the book is not on the page drawn")
        eq(s.maps, 0)
    end)
end)

-- 18
t.test("inside a group's run the follow keeps the skip", function()
    withWishes(function()
        local g = { label = "G", books = {} }
        for i = 1, 40 do g.books[i] = book("g" .. i) end
        local list = { book("a1"), g, book("z1") }
        local p1 = plain(true, list)
        eq(p1.next_item, 2, "the group does not run past page 1")
        assert((p1.next_skip or 0) > 0, "page 1 holds none of the group")
        -- The run's first book past page 1's end.
        local target = g.books[p1.next_skip + 1].filepath
        local s = shelfOf(list)
        s._spine_follow = { fp = target }
        counting(function() s:compose() end)
        eq(s._cursor, 2)
        eq(s:_spineSkip(), p1.next_skip, "the page starts at the group's start, not where page 1 ended")
        assert(s:_bookOnPage(target), "the book is not on the page drawn")
    end)
end)

-- 19
t.test("the page drawn is planned once", function()
    withWishes(function()
        local down = plain(true, LIST)
        local s = shelfOf(LIST)
        s._spine_fetch_cache, s._spine_fetch_live = {}, true
        s._spine_follow = { fp = LIST[down.shown + 1].filepath }
        eq(counting(function() s:compose() end), 2, "a fall: the page at the cursor and the page drawn")
        assert(s._spine_fetch_cache.page_orn and next(s._spine_fetch_cache.page_orn),
            "the next page's deal start was not recorded")
        local key2 = s:_ornKey(s._cursor + s._spine_next_item - 1, s._spine_next_skip)
        assert(s._spine_fetch_cache.page_orn[key2], "the drawn page's end was not recorded")
        eq(s.maps, 0)
        s = shelfOf(LIST)
        s._spine_follow = { fp = LIST[1].filepath }
        eq(counting(function() s:compose() end), 1, "held: planned again for the rows")
        eq(s._spine_plan_handoff, nil, "the handoff outlived the compose")
        eq(s._cursor, 1)
    end)
end)

-- 20: the deal states as the shelf really finds them, a page past page 1,
-- ornaments dealt. The planner is stood in (the fixture has no ornaments):
-- six books a page standing, four leaning, each plan ending its deal.
t.test("Arrange closing on an unchanged list, the book falling: no page map built", function()
    package.loaded["logger"] = package.loaded["logger"] or { dbg = function() end, warn = function() end }
    -- Ornaments on: a deal to find a start in.
    package.loaded["lib/bookshelf_ornaments"] = { frequency = function() return 2 end,
        allowRecent = function() end, list = function() return {} end, listFor = function() return {} end }
    package.loaded["lib/bookshelf_theme_pack"] = { shelfKey = function() return "" end,
                                                    ornamentsFor = function() return nil end }
    package.loaded["lib/bookshelf_ornament_deck"] = dofile("lib/bookshelf_ornament_deck.lua")
    local saved
    local digest = function(a, b) local x = type(a) == "string" and a or b; local h = 5381; for i = 1, #x do h = (h * 33 + x:byte(i)) % 4294967296 end; return string.format("%08x", h) end
    local env = { Screen = Screen, SPINE_ALL_LIMIT = 1000000, logger = package.loaded["logger"],
        BookshelfWidget = { _digest = digest },
        BookshelfSettings = { saveDeferred = function(_k, v) saved = v end, read = function() return saved end } }
    local R = {}
    for _i, n in ipairs({ "_spineCachedFetch", "_ornStartState", "_ornSaved", "_ornSavedSig",
                          "_ornRemember", "_ornSig", "_ornFirstState", "_spineItemsSig" }) do
        R[n] = method(n, env)
    end
    withWishes(function()
        local s = shelfOf(LIST)
        for k, f in pairs(R) do s[k] = f end
        s._digest = digest
        s._drilldown_path = {}
        s._activeShelfModules = function() return nil end
        s._fetchChipItems = function() local o = {}; for i, b in ipairs(LIST) do o[i] = b end; return o, nil end
        s._prepareSpineItems = function(_me, items) return items end
        s._extractionHoldsOrder = function() return false end
        s._anchorSpineCursor = function() end
        s._spineListFromPagedSource = function() return nil end
        s._nShelves = function() return 2 end
        s._shelf_dims = { content_w = 300, shelf_h = 300 }
        s._ornDrill = function() return nil end
        local built = 0
        -- The whole-shelf map: counted, and it records the page's state.
        s._spinePageFirsts = function(me, build)
            if build then
                built = built + 1
                me._spine_fetch_cache.page_orn[me:_ornKey(me._cursor, me:_spineSkip())] =
                    { n = 5, shelf = 2, bnd = 0, owed = {} }
            end
            return { 1 }
        end
        local function compose()
            local real, rw = Shelf.plan, SS.rowWidget
            Shelf.plan = function(items, opts)
                assert(opts.orn_state, "planned with no deal start")
                local n = opts.lean and 4 or 6
                local entries = {}
                for i = 1, math.min(n, #items) do entries[i] = { book = items[i] } end
                return { entries = entries, rows = { { first = 1, last = #entries } }, shown = #entries,
                         next_item = items[n + 1] and (n + 1) or nil, next_skip = 0,
                         orn_end = { n = 5, shelf = 2, bnd = 0, owed = {} } }
            end
            SS.rowWidget = function() return {} end
            local ok, err = pcall(function()
            local all = s:_spineCachedFetch(400)
            local items = s:_takeFetchedPage(all, nil, #all)
            items = s:_spineFollowPage(items, all, nil, #all, 300, 300, 2, false, false)
            s:_buildSpineRows(items, 300, 300, 0, 2)
            end)
            Shelf.plan, SS.rowWidget = real, rw
            if not ok then error(err, 0) end
        end
        -- Arrange open past page 1: the standing page, its state found once.
        s._cursor, s._arranging = 7, true
        compose()
        eq(built, 1, "the first page past page 1 did not find its deal start through the map")
        local shown = s._spine_shown
        -- Arrange closes: the list expired and fetched again (unchanged),
        -- the books lean, the book at the standing page's end falls.
        s._arranging = nil
        s._spine_fetch_cache.at = -math.huge
        s._spine_follow = { fp = LIST[7 + shown - 1].filepath }
        compose()
        assert(s._cursor > 7, "the book did not fall off the leaning page")
        eq(built, 1, "the close built the page map")
    end)
end)

-- 20, modules: a piece moved changes the list (its key), so the page past
-- page 1 finds its deal start again through the map: once, in the compose's
-- own deal lookup. The follow adds no map of its own: a piece pushed over
-- the page's end is walked to (the next page's start recorded), and a jump
-- (End) takes the map that lookup just built. The real map cache
-- (_spinePageFirsts) over a counted build (_spineFirstsOf).
t.test("a piece moved over the page's end, or to the end: the compose's own map only", function()
    package.loaded["logger"] = package.loaded["logger"] or { dbg = function() end, warn = function() end }
    package.loaded["lib/bookshelf_ornaments"] = { frequency = function() return 2 end,
        allowRecent = function() end, list = function() return {} end, listFor = function() return {} end }
    package.loaded["lib/bookshelf_theme_pack"] = { shelfKey = function() return "" end,
                                                    ornamentsFor = function() return nil end }
    package.loaded["lib/bookshelf_ornament_deck"] = dofile("lib/bookshelf_ornament_deck.lua")
    local digest = function(a, b) local x = type(a) == "string" and a or b; local h = 5381; for i = 1, #x do h = (h * 33 + x:byte(i)) % 4294967296 end; return string.format("%08x", h) end
    local function run(follow_of)
        local saved
        local env = { Screen = Screen, SPINE_ALL_LIMIT = 1000000, logger = package.loaded["logger"],
            BookshelfWidget = { _digest = digest },
            BookshelfSettings = { saveDeferred = function(_k, v) saved = v end, read = function() return saved end } }
        local s = shelfOf(LIST)
        for _i, n in ipairs({ "_spineCachedFetch", "_ornStartState", "_ornSaved", "_ornSavedSig",
                              "_ornRemember", "_ornSig", "_ornFirstState", "_spineItemsSig",
                              "_spinePageFirsts" }) do
            s[n] = method(n, env)
        end
        local mods = { { id = "p", module = "ornament", ornament = "x/Cup.png", after = 11 } }
        s._digest = digest
        s._drilldown_path = {}
        s._activeShelfModules = function() return mods end
        s._fetchChipItems = function() local o = {}; for i, b in ipairs(LIST) do o[i] = b end; return o, nil end
        s._prepareSpineItems = function(_me, items) return items end
        s._extractionHoldsOrder = function() return false end
        s._anchorSpineCursor = function() end
        s._spineListFromPagedSource = function() return nil end
        s._nShelves = function() return 2 end
        s._shelf_dims = { content_w = 300, shelf_h = 300 }
        s._ornDrill = function() return nil end
        s.lean = false
        -- Six a page: the map's starts, each page's deal start recorded.
        local built = 0
        s._spineFirstsOf = function(me, items, _d, c)
            built = built + 1
            local out = {}
            for f = 1, #items, 6 do
                out[#out + 1] = f
                if c then
                    c.page_orn = c.page_orn or {}
                    c.page_orn[me:_ornKey(f, 0)] = { n = 5, shelf = 2, bnd = 0, owed = {} }
                end
            end
            return out
        end
        local function compose()
            local real, rw = Shelf.plan, SS.rowWidget
            Shelf.plan = function(items, opts)
                assert(opts.orn_state, "planned with no deal start")
                local entries = {}
                for i = 1, math.min(6, #items) do
                    local it = items[i]
                    entries[i] = it.shelf_module and { shelf_module = it.shelf_module } or { book = it }
                end
                return { entries = entries, rows = { { first = 1, last = #entries } }, shown = #entries,
                         next_item = items[7] and 7 or nil, next_skip = 0,
                         orn_end = { n = 5, shelf = 2, bnd = 0, owed = {} } }
            end
            SS.rowWidget = function() return {} end
            local ok, err = pcall(function()
                local all = s:_spineCachedFetch(400)
                local items = s:_takeFetchedPage(all, nil, #all)
                items = s:_spineFollowPage(items, all, nil, #all, 300, 300, 2, false, false)
                s:_buildSpineRows(items, 300, 300, 0, 2)
            end)
            Shelf.plan, SS.rowWidget = real, rw
            if not ok then error(err, 0) end
        end
        withWishes(function()
            -- Page 2 (7-12) on screen, the piece its last place.
            s._cursor = 7
            compose()
            built = 0
            follow_of(s, mods)
            compose()
        end)
        return built, s
    end
    -- Nudged one on: over the page's end.
    local function nudge(s, mods) mods[1].after = 12; s._spine_follow = { piece = "p" } end
    local function nudgeOnly(_s, mods) mods[1].after = 12 end
    local base = run(nudgeOnly)
    eq(base, 1, "the module's move did not have the page find its deal start again")
    local n, s = run(nudge)
    eq(n, base, "the follow built a map of its own")
    eq(s._cursor, 13, "the piece was not followed")
    -- End: the jump takes the map the compose's lookup built.
    local function toEnd(me, mods) mods[1].after = 30; me._spine_follow = { piece = "p", jump = true } end
    n, s = run(toEnd)
    eq(n, 1, "the jump to the end built the map again")
    eq(s._cursor, 31, "End did not turn to the piece's page")
end)

t.done()
