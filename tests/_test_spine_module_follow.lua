-- tests/_test_spine_module_follow.lua
-- A shelf module nudged off the page it is on takes the view with it: the
-- next page when it went past this page's end, the page that holds it when
-- it went before the start (maintainer, PW5). Every change in a piece's menu
-- asks the one compose that draws the shelf to keep the piece in view
-- ({ piece = id }), and the compose's follow (_spineFollowPage) turns there.
--
-- Usage (from plugin root): lua tests/_test_spine_module_follow.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local t  = dofile("tests/_helpers.lua").runner()
local eq = dofile("tests/_helpers.lua").eq

local src = io.open("lib/bookshelf_widget.lua"):read("*a")

-- The follow and the page walk from lib/bookshelf_widget.lua, where the
-- piece stands and whether a page holds it from
-- lib/bookshelf_widget_curated.lua.
local function method(name)
    local args, body = src:match("\nfunction BookshelfWidget:" .. name .. "%((.-)%)\n(.-)\nend\n")
    assert(body, name .. " moved")
    local code = "local self" .. (args ~= "" and (", " .. args) or "") .. " = ...\n" .. body
    if _G.setfenv then
        local f = assert(loadstring(code, name)); setfenv(f, setmetatable({}, { __index = _G })); return f
    end
    return assert(load(code, name, "t", setmetatable({}, { __index = _G })))
end
package.loaded["ui/uimanager"] = package.loaded["ui/uimanager"] or
    { setDirty = function() end, close = function() end, show = function() end }
package.loaded["device"] = package.loaded["device"] or
    { screen = { scaleBySize = function(_s, n) return n end, getWidth = function() return 600 end } }
package.loaded["lib/bookshelf_i18n"] = package.loaded["lib/bookshelf_i18n"] or
    { gettext = function(x) return x end, ngettext = function(a) return a end }
local W = {}
for _i, n in ipairs({ "_spineFollowPage", "_spineStep", "_setSpineCursor", "_spineSkip", "_spineListKey",
                      "_spineHist", "_planPageBooks" }) do
    W[n] = method(n)
end
dofile("lib/bookshelf_widget_curated.lua")(W)

-- widget(o) -> a shelf of 40 places, a module "m" standing after o.after
-- books (place after + 1), the page at o.cursor holding o.per places; the
-- page map o.firsts, counted. o.follow composes it once following m.
local function widget(o)
    local list = {}
    for i = 1, 40 do list[i] = { filepath = "/b/" .. i } end
    table.insert(list, o.after + 1, { shelf_module = { id = "m", after = o.after, w = 1 } })
    local w = setmetatable({ chip = "c", _cursor = o.cursor, _total_items = #list, _spine_hist = {},
                             _spine_hist_key = "c|0", maps = 0 }, { __index = W })
    w._isSpineMode = function() return true end
    w._askDirections = function() end
    w._viewSize = function() return #list end
    w._syncPageFromCursor = function(me) me.page = me._cursor end
    w._takeFetchedPage = function(me, all, _hint, view)
        me:_syncPageFromCursor()
        local items = {}
        for i = 0, view - 1 do items[i + 1] = all[me._cursor + i] end
        return items
    end
    w._spinePagePlan = function(_me, items)
        local entries = {}
        for i = 1, math.min(o.per, #items) do
            entries[i] = items[i].shelf_module and { shelf_module = items[i].shelf_module } or { book = items[i] }
        end
        return { entries = entries, rows = { { first = 1, last = #entries } }, shown = #entries,
                 next_item = items[o.per + 1] and (o.per + 1) or nil, next_skip = 0 }, {}
    end
    w._spinePageFirsts = function(me, build)
        assert(build, "the kept map is of the old list")
        me.maps = me.maps + 1
        return o.firsts or { 1 }
    end
    function w.follow(me)
        me._spine_follow = { piece = "m" }
        local items = me:_takeFetchedPage(list, nil, #list)
        me:_spineFollowPage(items, list, nil, #list, 300, 300, 2, false, false)
        me._spine_plan_handoff = nil
    end
    return w
end
local function top(w) local h = w._spine_hist[#w._spine_hist]; return h and h.c or nil end

t.test("past this page's end: the next page", function()
    -- This page shows 11..20 (cursor 11, ten a page): the piece at 21.
    local w = widget({ cursor = 11, per = 10, after = 20 })
    w:follow()
    eq(w._cursor, 21, "the view stayed")
    eq(w.maps, 0, "the whole shelf planned to follow a nudge")
    eq(top(w), 11, "not turned as a swipe turns")
end)

t.test("still on the page: nothing moves", function()
    local w = widget({ cursor = 11, per = 10, after = 15 })
    w:follow()
    eq(w._cursor, 11)
    eq(#w._spine_hist, 0)
end)

t.test("before this page's start: the page that holds it", function()
    local w = widget({ cursor = 11, per = 10, after = 8, firsts = { 1, 6, 11, 21 } })
    w:follow()
    eq(w._cursor, 6)
    eq(w.maps, 1)
end)

t.test("a nudge follows its module", function()
    assert(src:find("local moved = SM.stepPastStacks(l, id, dir, bw:_spineLiesFlatAt())", 1, true), "nudge moved")
    local menu = src:match("\nfunction BookshelfWidget:_spineModuleMenu%(entry[^)]*%)\n(.-)\nend\n")
    local ch = menu:match("local function change%(fn, follow%)(.-)\n    end\n")
    assert(ch and ch:find("bw:_changeShelfModule(id, fn, follow or { piece = id })", 1, true),
        "a change in the piece's menu doesn't take the view along")
    local nudge = menu:match("local function nudge%(dir%)(.-)\n    end\n")
    assert(nudge and nudge:find("changeSoon(function(l)", 1, true), "the nudge doesn't go through changeSoon")
    local owed = menu:match("local owed = (.-)\n    end%)\n")
    assert(owed and owed:find("bw:_composeFollowing({ piece = id }", 1, true), "the owed redraw doesn't follow the piece")
end)

-- ── Page breaks from the shelf as it now stands ───────────────────────────
-- The same fault as a book stepped over a page's end (maintainer: "we might
-- have always had similar oddities with pinned ornament moves"). Where the
-- page on screen ENDED before the move says nothing once the piece has left
-- it: a book flows back into its place, or does not, and the break moves.
-- The compose plans the page on the shelf as it now stands.

t.test("nudged past the page's end, but the page now has room: the view stays", function()
    -- This page showed 10..18; the piece went to 19, and the page planned
    -- again runs to 19.
    local w = widget({ cursor = 10, per = 10, after = 18 })
    w:follow()
    eq(w._cursor, 10, "turned to a page that starts mid-way through this one")
    eq(w.maps, 0)
end)

t.test("nudged past the page's end onto the next: that page's own start", function()
    -- The page planned again runs 10..18, so the next starts at 19, not
    -- where the old page ended.
    local w = widget({ cursor = 10, per = 9, after = 19 })
    w:follow()
    eq(w._cursor, 19)
end)

t.test("a nudge inside the page builds no page map", function()
    local w = widget({ cursor = 10, per = 9, after = 13 })
    w:follow()
    eq(w.maps, 0, "the whole shelf planned for a mid-page nudge")
    eq(w._cursor, 10)
end)

-- Next page: the piece goes first on the page after this one AS THE SHELF
-- WILL PAGE WITHOUT IT HERE. The old sum kept its place among the books and
-- started the view at it (rig: after=17 before and after, the view from 18,
-- the page map still breaking at 19).
local next_body = src:match("\n(function BookshelfWidget:_spineModuleNextPage%(.-\nend)\n")

local function nextPage(o)
    assert(next_body, "_spineModuleNextPage missing")
    local env = setmetatable({ BookshelfWidget = {} }, { __index = _G })
    assert(load(next_body, "next", "t", env))()
    return setmetatable(o, { __index = env.BookshelfWidget })
end
-- A list of n books with pieces standing after so many of them.
local function listOf(n, pieces)
    local out = {}
    for i = 0, n do
        for _j, p in ipairs(pieces) do
            if p.after == i then out[#out + 1] = { shelf_module = p } end
        end
        if i < n then out[#out + 1] = { filepath = "/b/" .. (i + 1) } end
    end
    return out
end

t.test("next page: first on the page after, by the page breaks without the piece here", function()
    -- 30 books, nine a page; the piece is last on page 2 (after book 17).
    -- Without it page 2 holds books 10..18, so page 3 starts at book 19.
    local m = { id = "m", after = 17, w = 1 }
    local seen
    local w = nextPage({ _cursor = 10, _spine_fetch_cache = { items = listOf(30, { m }) },
        _spineFirstsOf = function(_s, items)
            seen = #items
            return { 1, 10, 19, 28 }
        end })
    local after, from = w:_spineModuleNextPage("m")
    eq(seen, 30, "the breaks were worked out with the piece still on this page")
    eq(after, 18); eq(from, 19)
end)

t.test("next page: other pieces before the new place are counted", function()
    -- Another piece after book 3: positions run one ahead of books from there.
    local m, other = { id = "m", after = 12, w = 1 }, { id = "o", after = 3, w = 1 }
    local w = nextPage({ _cursor = 11, _spine_fetch_cache = { items = listOf(30, { m, other }) },
        _spineFirstsOf = function() return { 1, 11, 21 } end })
    local after, from = w:_spineModuleNextPage("m")
    eq(from, 21)        -- its position: where page 3 starts
    eq(after, 19)       -- 20 things before it, one of them the other piece
end)

t.test("next page: none after the last, and nothing to go on without the list", function()
    local m = { id = "m", after = 25, w = 1 }
    local w = nextPage({ _cursor = 19, _spine_fetch_cache = { items = listOf(30, { m }) },
        _spineFirstsOf = function() return { 1, 10, 19 } end })
    eq(w:_spineModuleNextPage("m"), false, "worked out, and there is none")
    eq(nextPage({ _cursor = 1 }):_spineModuleNextPage("m"), nil, "not worked out: the caller's estimate stands")
end)

t.test("the Page button asks for the real next page, the estimate only lights it", function()
    local menu = src:match("\nfunction BookshelfWidget:_spineModuleMenu%(entry[^)]*%)\n(.-)\nend\n")
    local pm = menu:match("local function pageMove%(dir%)(.-)\n    end\n")
    assert(pm and pm:find("bw:_spineModuleNextPage(id)", 1, true), "Page next still keeps the piece where it is")
    -- Planning the whole shelf to decide whether a button is grey would run
    -- on every draw of the menu.
    assert(menu:find("enabled = bw:_spineModulePageMove(id, 1) ~= nil", 1, true))
end)

t.test("a pinned piece has Start and End too, as a book has the Page buttons", function()
    local menu = src:match("\nfunction BookshelfWidget:_spineModuleMenu%(entry[^)]*%)\n(.-)\nend\n")
    local page = menu:match("local function page%(%)(.-)\n    end\n    d = require")
    -- One row, the shelf's start and end at its ends (maintainer).
    local rows = {}
    for row in page:gmatch('{ type = "chips", fill = true, items = {(.-)\n            } },') do
        local order = {}
        for label in row:gmatch('text = _%("(.-)"%)') do order[#order + 1] = label end
        rows[#rows + 1] = table.concat(order, " ")
    end
    eq(#rows, 1)
    eq(rows[1], "Start Page Left Right Page End")
    local edge = menu:match("local function toEdge%(dir%)(.-)\n    end\n")
    assert(edge, "no way to the shelf's start or end")
    assert(edge:find("m.after = 0", 1, true) and edge:find("table.insert(l, 1, m)", 1, true), "Start: before every book and piece")
    assert(edge:find("m.after = n_books", 1, true) and edge:find("l[#l + 1] = m", 1, true), "End: after every book and piece")
    assert(edge:find("end, { piece = id, jump = true })", 1, true), "the view does not go with it")
end)

t.done()
