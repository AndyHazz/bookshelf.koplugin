-- Run from the plugin root with lua tests/series_box_order.lua.
package.loaded["lib/bookshelf_space"] = { px = function(n) return n end }
package.loaded["lib/bookshelf_spine_layout"] = { DEFAULT_ASPECT = 2, VIEW_SIN = 0.2 }
package.loaded["lib/bookshelf_spine_shelf"] = { FACE_GAP_DP = 2 }
local Boxes = require("lib/bookshelf_series_boxes")
local Flat = require("lib/bookshelf_flat_stack")

local books = {}
for _, n in ipairs({ 3, 1, 4, 2 }) do
    books[#books + 1] = { filepath = n .. ".epub", series = "Test", series_index = n }
end
local function check(priority, expected)
    for _, source in ipairs({ books, { { kind = "series", series_name = "Test", books = books } } }) do
        local box = Boxes.prepare(source, nil, { sort_priority = priority })[1]
        local entries = {}
        for i, book in ipairs(box.books) do
            assert(book.series_index == expected[i])
            entries[i] = { item = box, book = book, run_idx = 1, item_idx = 1,
                flat = true, w = 10, h = i % 2 == 1 and 100 or 50 }
        end
        local piles = Flat.fold(entries, 30)
        assert(#piles == 2)
        for i, pile in ipairs(piles) do
            assert(pile.h == 30)
            assert(pile.book.series_index == expected[i * 2 - 1])
            assert(pile.stack.books[1].book.series_index == expected[i * 2])
        end
        assert(#Flat.fold(entries, 29) == 3)
    end
end
check(nil, { 1, 2, 3, 4 })
check({ { key = "series_index", reverse = false } }, { 1, 2, 3, 4 })
check({ { key = "title", reverse = true } }, { 1, 2, 3, 4 })
check({ { key = "series_name" }, { key = "series_index", reverse = true } }, { 4, 3, 2, 1 })
local loose = Flat.fold({
    { book = books[1], item_idx = 1, flat = true, w = 10, h = 100 },
    { book = books[2], item_idx = 2, flat = true, w = 10, h = 50 },
}, 25)
assert(#loose == 1 and loose[1].book == books[2] and loose[1].item_idx_last == 2)
