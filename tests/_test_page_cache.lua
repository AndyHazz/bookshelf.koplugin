-- tests/_test_page_cache.lua
-- The recent-pages cache (lib/bookshelf_page_cache): what a page turn back
-- reuses, and that nothing kept outlives its place in the cache unfreed.
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local PC = dofile("lib/bookshelf_page_cache.lua")

local function rows(tag, freed)
    local r = {}
    for i = 1, 2 do r[i] = { free = function() freed[#freed + 1] = tag .. i end } end
    return r
end

t.test("take returns a kept page once and removes it", function()
    local pc, freed = PC.new(), {}
    PC.put(pc, { key = "p1", rows = rows("a", freed) })
    local e = PC.take(pc, "p1")
    assert(e and e.rows, "a kept page was not returned")
    eq(PC.take(pc, "p1"), nil, "a taken page was still kept")
    eq(#freed, 0, "a taken page was freed")
end)

t.test("a miss is nil and keeps the rest", function()
    local pc = PC.new()
    PC.put(pc, { key = "p1", rows = {} })
    eq(PC.take(pc, "p2"), nil)
    eq(PC.size(pc), 1)
end)

t.test("past MAX the oldest page is freed; the same key replaces and frees", function()
    local pc, freed = PC.new(), {}
    for i = 1, PC.MAX + 1 do PC.put(pc, { key = "p" .. i, rows = rows("r" .. i, freed) }) end
    eq(PC.size(pc), PC.MAX)
    eq(table.concat(freed, ","), "r11,r12", "the oldest page was not freed")
    eq(PC.take(pc, "p1"), nil)
    PC.put(pc, { key = "p2", rows = rows("d", freed) })
    eq(table.concat(freed, ","), "r11,r12,r21,r22", "a replaced page was not freed")
end)

t.test("clear frees everything kept; switched off it keeps nothing", function()
    local pc, freed = PC.new(), {}
    PC.put(pc, { key = "p1", rows = rows("a", freed) })
    PC.clear(pc)
    eq(PC.size(pc), 0); eq(#freed, 2)
    PC.enabled = false
    PC.put(pc, { key = "p2", rows = rows("b", freed) })
    eq(PC.size(pc), 0, "a switched-off cache kept a page")
    eq(#freed, 4, "a page refused by a switched-off cache was not freed")
    PC.enabled = true
end)

t.test("an evicted or cleared page frees its kept pixels too", function()
    local pc, freed = PC.new(), {}
    local function px(tag) return { bb = { free = function() freed[#freed + 1] = tag end }, y0 = 0 } end
    for i = 1, PC.MAX + 1 do PC.put(pc, { key = "p" .. i, rows = {}, px = px("x" .. i) }) end
    eq(table.concat(freed, ","), "x1", "an evicted page kept its pixels")
    PC.clear(pc)
    eq(#freed, PC.MAX + 1)
end)

-- The widget's side of it (rig-verified pixel for pixel; these pin the
-- invariants that verification rests on).
local W = io.open("lib/bookshelf_widget.lua"):read("*a")
local function body(name)
    local i = assert(W:find("function BookshelfWidget:" .. name .. "(", 1, true), name)
    return W:sub(i, (W:find("\nfunction ", i + 10, true) or #W))
end

t.test("only a page turn reads or fills the cache; anything else clears it", function()
    assert(body("_rebuildPrepare"):find("self:_pageCacheClear()", 1, true), "a rebuild keeps stale pages")
    local swap = body("_swapShelvesInPlace")
    assert(swap:find("self:_pageCompose(_wipe_dir ~= nil, false)", 1, true)
        and body("_pageCompose"):find("local pc_key = turning and self:_pageCacheKey(items, d, n_shelves) or nil", 1, true),
        "a swap that is not a page turn can use the cache")
    assert(swap:find("if not pc_key then self:_pageCacheClear() end", 1, true),
        "a swap that is not a page turn leaves kept pages")
    assert(body("onCloseWidget"):find("self:_pageCacheClear()", 1, true), "closing keeps pages")
    assert(body("_refreshCoverFrame"):find("self:_pageCacheClear()", 1, true), "a cover redrawn in place keeps old pages")
end)

t.test("kept rows are not hung twice, and their page state comes back with them", function()
    local swap = body("_pageCompose")
    assert(swap:find("if d.row_pitch and not pc_hit then self:_hangUnder(", 1, true),
        "kept rows are hung again (their pieces move twice)")
    assert(swap:find("self:_pageStateRestore(pc_hit.state)", 1, true), "a kept page's state is not restored")
    for _i, f in ipairs({ "_spine_next_item", "_spine_next_skip", "_spine_rows", "_spine_page_books",
            "_spine_badges", "_key_orns", "_shelf_minute_cells" }) do
        assert(W:find('"' .. f .. '"', 1, true), f .. " is not part of a kept page's state")
    end
end)

t.test("a screen paint over the rows drops the page's kept pixels; the key holds the totals", function()
    assert(body("paintTo"):find("self:_pagePxStaleBy(bb)", 1, true), "an in-place repaint leaves stale pixels kept")
    local key = body("_pageCacheKey")
    for _i, f in ipairs({ "self._total_items", "self._total_pages", "Repo.dataGeneration",
            "Screen.night_mode", "self:_selectedFilepath()", "self._focus_zone" }) do
        assert(key:find(f, 1, true), "the key leaves out " .. f)
    end
end)

t.test("a page with a ticking module is kept only for the minute it was drawn in", function()
    local swap = body("_pageCompose")
    assert(swap:find("pc_hit.minute ~= math.floor(os.time() / 60)", 1, true),
        "a page with a clock is reused after its minute")
    assert(body("_pageMinute"):find("math.floor(os.time() / 60)", 1, true))
end)

t.test("a shelf switch keeps pages; any other rebuild clears them", function()
    local rb = body("_rebuild")
    assert(body("_rebuildPrepare"):find("local switching = self._switching_shelf\n    if switching then\n        self._switching_shelf = nil\n        self:_pageKeepLeaving()\n    else\n        self:_pageCacheClear()\n", 1, true),
        "a rebuild no longer tells a switch from a change")
    local n = select(2, W:gsub("self._switching_shelf = true\n", ""))
    eq(n, 4, "not every way to another shelf (tap, swipe, select, a sub-shelf) keeps its pages")
    assert(rb:find("PageCache.take(self:_pageCache(), pc_key)", 1, true), "a rebuild never takes a kept page")
    assert(rb:find("if not pc_hit then self:_hangUnder(", 1, true), "kept rows are hung again by a rebuild")
    local key = body("_pageCacheKey")
    for _i, f in ipairs({ "self._hero_dims.hero_h", "self._expanded", "self._chip_bar_hidden" }) do
        assert(key:find(f, 1, true), "the key leaves out " .. f .. " (the rows' hanging gaps)")
    end
end)

t.test("the page being left is taken out of the tree the rebuild frees", function()
    local code = assert(W:match("\nfunction BookshelfWidget:_pageKeepLeaving%(%)\n(.-)\nend\n"))
    local put = {}
    local env = setmetatable({
        require = function(name)
            if name == "ui/widget/verticalspan" then return { new = function(_s, o) return { span = true } end } end
            if name == "lib/bookshelf_page_cache" then return { put = function(_pc, e) put[#put + 1] = e end } end
            return require(name)
        end,
    }, { __index = _G })
    local f
    if setfenv then f = assert(loadstring("local self = ...\n" .. code)); setfenv(f, env)
    else f = assert(load("local self = ...\n" .. code, "keep", "t", env)) end
    local pxfreed = false
    local rowsA = { "rowA1", "rowA2" }
    local self_ = {
        _shelf_dims = { shelf_top_idx = 3 },
        _inner_vgroup = { "hero", "gap", "rowA1", "gap", "rowA2" },
        _page_cur = { key = "A1", rows = rowsA, px = { bb = { free = function() pxfreed = true end } } },
        _pageCache = function() return "pc" end,
    }
    f(self_)
    eq(#put, 1, "the page left was not kept")
    eq(put[1].rows, rowsA)
    eq(self_._inner_vgroup[3].span, true, "row 1 is still in the tree being freed")
    eq(self_._inner_vgroup[5].span, true, "row 2 is still in the tree being freed")
    eq(put[1].px, nil, "its screen's pixels were kept")
    eq(pxfreed, true)
    eq(self_._page_cur, nil)
end)


-- ── An Untidy shelf switch reaches the next page ───────────────────────────
-- Neither part is in the key a page is kept under: leaning reaches the rows
-- through the plan (_spinePlanBase), Twisted stacks straight from the render
-- (_buildSpineRows asks _spineTwistStacks). Both are a shelf setting like any
-- other, so the editor's change runs the shelf's _afterChipEdit, whose
-- rebuild clears every kept page (_rebuildPrepare): the page shown next is
-- built for the new setting, never a page kept from before it. Run here
-- with the widget's own code for the edit, the rebuild's cache step, the
-- key, the cache and the shelf's readers; a page's build is reduced to the
-- one question its rows ask.

-- method(name, env) -> BookshelfWidget:<name> as written: f(self, ...).
local function method(name, env)
    local args, code = W:match("\nfunction BookshelfWidget:" .. name .. "%((.-)%)\n(.-)\nend\n")
    assert(code, name .. " moved")
    local src = "local self" .. (args ~= "" and ", " .. args or "") .. " = ...\n" .. code
    if setfenv then
        local f = assert(loadstring(src, name)); setfenv(f, env); return f
    end
    return assert(load(src, name, "t", env))
end

t.test("an Untidy shelf switch reaches the next page shown, never a page kept from before it", function()
    local tabs = {}
    local SS_ = { twistFor = H.realSpineShelfFn("twistFor"), leanFor = H.realSpineShelfFn("leanFor") }
    local env = setmetatable({
        require = function(n)
            if n == "lib/bookshelf_page_cache" then return PC end
            if n == "lib/bookshelf_tab_model" then return { getById = function(id) return tabs[id] end } end
            if n == "lib/bookshelf_spine_shelf" then return SS_ end
            error("unexpected require " .. n)
        end,
        UIManager = { setDirty = function() end },
        Repo = { dataGeneration = function() return 1 end },
        Screen = { night_mode = false, getWidth = function() return 1236 end, getHeight = function() return 1648 end },
    }, { __index = _G })
    local Wd = {}
    Wd.__index = Wd
    for _i, m in ipairs({ "_afterChipEdit", "_pageCache", "_pageCacheClear", "_pageGenBump",
            "_pageKeepLeaving", "_pageCacheKey", "_spineTwistStacks", "_spineLean" }) do
        Wd[m] = method(m, env)
    end
    -- The rebuild's first step, as written up to the theme: a switch keeps
    -- the kept pages, anything else clears them.
    local prep = assert(W:match("\nfunction BookshelfWidget:_rebuildPrepare%(%)\n(.-)\n    self:_syncShelfTheme%(%)\n"),
        "_rebuildPrepare moved")
    local prepare
    if setfenv then prepare = assert(loadstring("local self = ...\n" .. prep)); setfenv(prepare, env)
    else prepare = assert(load("local self = ...\n" .. prep, "prepare", "t", env)) end
    for _i, stub in ipairs({ "_ornScanWindow", "_heroKeptClear", "_markOpdsNav", "_syncPageFromCursor", "_dropOrnPages" }) do
        Wd[stub] = function() end
    end
    function Wd:_viewMode() return "spines" end
    function Wd:_isSpineMode() return true end
    function Wd:_spineSkip() return 0 end
    function Wd:_selectedFilepath() return nil end
    function Wd:_inBoxSet() return false end
    local d = { content_w = 1200, shelf_h = 300, book_gap = 4 }
    local pages = { { cursor = 1, items = { { filepath = "/a" }, { filepath = "/b" } } },
                    { cursor = 3, items = { { filepath = "/c" }, { filepath = "/d" } } } }
    -- show(w, turning): the page w.page composed, as _rebuild (a rebuild)
    -- or _pageCompose (a turn, which keeps the page it leaves) does it:
    -- the kept page under its key when there is one, else built, its rows
    -- asking ask. Both take: _rebuild takes a kept page too (a shelf
    -- switched back to), so only a turn puts the page it leaves.
    -- -> what its rows show, and whether it was kept.
    local function show(w, ask, turning)
        local pg = pages[w.page]
        w._cursor = pg.cursor
        local key = w:_pageCacheKey(pg.items, d, 2)
        local hit = PC.take(w:_pageCache(), key)
        local out = w._page_cur
        if turning and out then PC.put(w:_pageCache(), out) end
        local shows
        if hit then shows = hit.shows else shows = w[ask](w) end
        w._page_cur = { key = key, rows = {}, shows = shows }
        return shows, hit ~= nil
    end
    local function turn(w, ask, n)
        w:_pageGenBump()
        w.page = n
        return show(w, ask, true)
    end
    for _i, part in ipairs({ { key = "stacks", ask = "_spineTwistStacks" }, { key = "lean", ask = "_spineLean" } }) do
        local ask = part.ask
        tabs.s = { id = "s" }
        local w = setmetatable({ chip = "s", page = 1, _total_items = 4, _total_pages = 2 }, Wd)
        function w:_rebuild()
            prepare(self)
            show(self, ask, false)
        end
        w:_rebuild()
        eq(w._page_cur.shows, false, part.key .. ": on before the switch")
        -- Page 2 and back: page 2 is kept, built with the part off.
        eq({ turn(w, ask, 2) }, { false, false })
        eq({ turn(w, ask, 1) }, { false, true }, part.key .. ": a turn back was not served from the cache")
        -- The switch, as the editor saves it: the shelf's copy written, then
        -- its on_change (the rebuild of the shelf behind).
        tabs.s = { id = "s", spine_untidy = part.key }
        local gen = w._page_gen
        w:_afterChipEdit({ fetch_changed = true })
        eq(w._page_cur.shows, true, part.key .. ": the page on screen was not built anew")
        assert(w._page_gen > gen, part.key .. ": a page built ahead before the switch would be kept")
        eq({ turn(w, ask, 2) }, { true, false }, part.key .. ": the next page came back as kept before the switch")
        -- And off again.
        tabs.s = { id = "s" }
        w:_afterChipEdit({ fetch_changed = true })
        eq(w._page_cur.shows, false)
        eq({ turn(w, ask, 1) }, { false, false }, part.key .. ": switched off, the page kept with it on came back")
    end
end)


-- Memory: kept pages only use memory the system has to spare.
local MB = 1024 * 1024
local function withMem(fn, info)
    local real = PC.memInfo
    PC.memInfo = info
    local ok, err = pcall(fn)
    PC.memInfo = real
    if not ok then error(err, 0) end
end
local function pxOf(tag, freed, mb)
    -- 1 MB per "mb": 1024 x 256 at 32 bits.
    return { bb = { free = function() freed[#freed + 1] = tag end,
        getWidth = function() return 1024 end, getHeight = function() return 256 * mb end,
        getBpp = function() return 32 end }, y0 = 0 }
end

t.test("with memory to spare every page keeps its pixels", function()
    local pc, freed = PC.new(), {}
    withMem(function()
        for i = 1, 3 do PC.put(pc, { key = "p" .. i, rows = rows("r" .. i, freed), px = pxOf("x" .. i, freed, 6) }) end
    end, function() return 300 * MB, 512 * MB end)
    eq(PC.size(pc), 3); eq(#freed, 0, "a page was dropped with memory to spare")
end)

t.test("short of memory the oldest pixel copies go first, then no more than needed", function()
    local pc, freed = PC.new(), {}
    local avail = 300 * MB
    withMem(function()
        for i = 1, 3 do PC.put(pc, { key = "p" .. i, rows = rows("r" .. i, freed), px = pxOf("x" .. i, freed, 6) }) end
        -- 8 MB below the floor (64 MB on 512 MB): two 6 MB copies cover it.
        avail = 56 * MB
        PC.put(pc, { key = "p4", rows = rows("r4", freed), px = pxOf("x4", freed, 6) })
    end, function() return avail, 512 * MB end)
    eq(table.concat(freed, ","), "x1,x2", "not the two oldest pixel copies")
    eq(PC.size(pc), 4, "a page went when its pixels were enough")
    local e = PC.take(pc, "p1")
    assert(e and e.rows and e.px == nil, "the oldest page lost its rows or kept its pixels")
end)

t.test("still short with no pixels left, the oldest pages go until there is room", function()
    local pc, freed = PC.new(), {}
    local avail = 300 * MB
    withMem(function()
        for i = 1, 3 do PC.put(pc, { key = "p" .. i, rows = rows("r" .. i, freed) }) end
        avail = 40 * MB
        PC.put(pc, { key = "p4", rows = rows("r4", freed) })
    end, function()
        -- Each page freed gives back 10 MB.
        return avail + (#freed / 2) * 10 * MB, 512 * MB
    end)
    -- The floor is 64 MB, the system had 40: three pages freed reach 70.
    eq(table.concat(freed, ","), "r11,r12,r21,r22,r31,r32", "not the three oldest pages")
    eq(PC.size(pc), 1, "more pages went than were needed")
end)

t.test("the floor is a share of a large device's memory", function()
    local pc, freed = PC.new(), {}
    withMem(function()
        PC.put(pc, { key = "p1", rows = {}, px = pxOf("x1", freed, 6) })
        PC.put(pc, { key = "p2", rows = {}, px = pxOf("x2", freed, 6) })
    end, function() return 150 * MB, 2048 * MB end)   -- floor 204.8 MB
    eq(table.concat(freed, ","), "x1,x2", "a 2 GB device kept pixels below 10% free")
end)

t.test("memory unknown: nothing is dropped for it", function()
    local pc, freed = PC.new(), {}
    withMem(function()
        for i = 1, 3 do PC.put(pc, { key = "p" .. i, rows = rows("r" .. i, freed), px = pxOf("x" .. i, freed, 6) }) end
    end, function() return nil end)
    eq(#freed, 0)
end)

t.done()
