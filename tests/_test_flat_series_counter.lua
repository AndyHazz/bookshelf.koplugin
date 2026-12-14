-- The footer's range on a shelf whose series lie flat (Series boxes > Lay
-- flat). A laid-flat series shows every book, so it counts as its books in
-- the total and in what stands before the page, as it does on the page; a
-- box that stands as a box counts once in all three. A page that starts part
-- of the way into a series starts some STACKS in, each of several books.
-- Usage (from plugin root): lua tests/_test_flat_series_counter.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local f = assert(io.open("lib/bookshelf_widget.lua")); local src = f:read("*a"); f:close()
local function method(name, env)
    local args, body = src:match("function BookshelfWidget:" .. name .. "%((.-)%)\n(.-)\nend")
    assert(body, name .. " not found")
    local code = "return function(self" .. (args ~= "" and "," .. args or "") .. ")\n" .. body .. "\nend"
    setmetatable(env, { __index = _G })
    if setfenv then local fn = assert(loadstring(code)); setfenv(fn, env); return fn() end
    return assert(load(code, name, "t", env))()
end

-- Which boxes lie flat is SeriesBoxes' answer; here: the shelf's style,
-- unless the box carries a look of its own.
package.loaded["lib/bookshelf_series_boxes"] = {
    styleFor = function(box, opts) return box.look or (opts and opts.series_box_style) or "cover" end,
}

local function box(n, look)
    local books = {}
    for i = 1, n do books[i] = { filepath = "/b" .. i } end
    return { _series_box = true, books = books, look = look }
end

local function widget(style, cursor, skip)
    local w = {
        _cursor = cursor or 1,
        _isSpineMode = function() return true end,
        _spineSkip = function() return skip or 0 end,
        _seriesBoxStyle = function() return style end,
    }
    w._spineUpdateBookCounts = method("_spineUpdateBookCounts", {})
    return w
end

t.test("laid flat, a series counts as its books", function()
    local w = widget("flat", 3)
    w:_spineUpdateBookCounts({ box(3), box(5), box(43), { filepath = "/lone" } })
    eq(w._spine_books_total, 52)
    eq(w._spine_books_before, 8)
end)

t.test("a box with a look of its own still counts once among them", function()
    local w = widget("flat", 3)
    w:_spineUpdateBookCounts({ box(3), box(4, "spines"), box(5) })
    eq(w._spine_books_total, 9)
    eq(w._spine_books_before, 4)
end)

t.test("series boxes that stand as boxes count once each, as before", function()
    local w = widget(nil, 3)
    w:_spineUpdateBookCounts({ box(3), box(5), box(43) })
    eq(w._spine_books_total, 3)
    eq(w._spine_books_before, 2)
end)

t.test("booksIn counts a stack as its books and anything else as one", function()
    package.loaded["lib/bookshelf_spine_layout"] = package.loaded["lib/bookshelf_spine_layout"] or {}
    package.loaded["lib/bookshelf_space"] = package.loaded["lib/bookshelf_space"] or {}
    local FlatStack = dofile("lib/bookshelf_flat_stack.lua")
    local entries = { { stack = { books = { 1, 2, 3 } } }, { book = {} }, { stack = { books = { 1, 2 } } } }
    eq(FlatStack.booksIn(entries, 0), 0)
    eq(FlatStack.booksIn(entries, 1), 3)
    eq(FlatStack.booksIn(entries, 3), 6)
    eq(FlatStack.booksIn(entries, 9), 6, "past the end")
end)

t.test("the footer adds the books of the stacks behind, and a kept page keeps them", function()
    local ss = assert(io.open("lib/bookshelf_spine_shelf.lua")):read("*a")
    assert(ss:find("skip_books = skip_books", 1, true), "plan() reports skip_books")
    assert(src:find("self._spine_skip_extra = (plan.skip_books or 0) - self:_spineSkip()", 1, true),
        "the page notes how many more books than spines it starts in")
    assert(src:find("(self._spine_books_before or 0) + (self._spine_skip_extra or 0) + 1", 1, true),
        "the range starts after them")
    local fields = src:match("local PAGE_STATE_FIELDS = (%b{})")
    assert(fields:find('"_spine_skip_extra"', 1, true), "a page from the cache puts it back")
end)

t.done()
