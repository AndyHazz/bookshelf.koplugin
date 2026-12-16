-- tests/_test_editor_page.lua
-- The shelf editor's page blocks: how they group for paging (a page break
-- never parts a heading from what it heads, nor a half-width pair), and the
-- ButtonDialog rows they fall back to with no editor to host them.
--
-- Usage (from plugin root): lua tests/_test_editor_page.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq
local Page = dofile("lib/bookshelf_editor_page.lua")

local function shape(blocks)
    local out = {}
    for _i, u in ipairs(Page._units(blocks)) do
        local names = {}
        for _j, b in ipairs(u) do names[#names + 1] = b.name end
        out[#out + 1] = table.concat(names, "+")
    end
    return table.concat(out, " | ")
end

t.test("a heading stays with the block it heads, and a hint under it too", function()
    eq(shape({
        { type = "row", name = "theme" },
        { type = "heading", name = "h" }, { type = "hint", name = "hint" }, { type = "chips", name = "c" },
        { type = "row", name = "r" },
    }), "theme | h+hint+c | r")
end)

t.test("half blocks page by the pair, the first pair with its heading", function()
    eq(shape({
        { type = "heading", name = "h" },
        { type = "option", half = true, name = "a" }, { type = "option", half = true, name = "b" },
        { type = "option", half = true, name = "c" }, { type = "option", half = true, name = "d" },
        { type = "option", half = true, name = "e" },
        { type = "chips", name = "f" },
    }), "h+a+b | c+d | e | f")
end)

-- An Arrange menu's six moves (maintainer): one row the menu's whole width,
-- equal cells, icons alone on a small screen.
t.test("a filled row: equal cells across the width, the remainder on the last", function()
    local p = Page._fillPlan(6, 610, 10, 80)       -- (610 - 50) / 6 = 93.3
    eq(#p.widths, 6)
    eq(p.widths[1], 93); eq(p.widths[5], 93); eq(p.widths[6], 95)
    local sum = 5 * 10
    for _i, w in ipairs(p.widths) do sum = sum + w end
    eq(sum, 610, "the row stops short of the menu's edge, or runs past it")
    eq(p.icons_only, false)
end)

t.test("a filled row drops to icons where the widest label does not fit its cell", function()
    eq(Page._fillPlan(6, 400, 10, 80).icons_only, true)    -- 58 px cells
    eq(Page._fillPlan(6, 530, 10, 80).icons_only, false)   -- 80 px cells: just fits
    eq(Page._fillPlan(2, 400, 10, 80).icons_only, false)
end)

-- An Arrange menu's actions (maintainer): the menu's whole width, under
-- the Size row, and in two rows, not icons alone, where the words do not fit.
t.test("a wrapping filled block: one row while the labels fit", function()
    eq(table.concat(Page._fillRows(3, 1000, 10, 300, true), ","), "3")
    eq(table.concat(Page._fillRows(3, 1000, 10, 400, false), ","), "3", "a plain fill split its row")
end)

t.test("a wrapping filled block splits evenly where the labels do not fit", function()
    eq(table.concat(Page._fillRows(4, 1000, 10, 300, true), ","), "2,2")
    eq(table.concat(Page._fillRows(3, 1000, 10, 400, true), ","), "2,1")
    eq(table.concat(Page._fillRows(5, 1000, 10, 400, true), ","), "2,2,1")
    eq(table.concat(Page._fillRows(2, 300, 10, 400, true), ","), "1,1", "one to a row at the narrowest")
    eq(table.concat(Page._fillRows(1, 300, 10, 400, true), ","), "1")
end)

t.test("the Arrange menus' action rows wrap rather than drop their words", function()
    local W = io.open("lib/bookshelf_widget_curated.lua"):read("*a")
    assert(W:find('{ type = "chips", fill = "wrap", items = extras }', 1, true), "a book's actions not full width")
    local M = io.open("lib/bookshelf_widget.lua"):read("*a")
    assert(M:find('{ type = "chips", fill = "wrap", items = bar }', 1, true), "an ornament's actions not full width")
end)

-- "Edit [shelf] shelf" (maintainer): the shelf's name as the bar draws it,
-- icons and pictures in it, between the template's words.
t.test("a summary button named with a shelf draws the shelf's own label", function()
    local src = io.open("lib/bookshelf_editor_page.lua"):read("*a")
    local sum = src:match("\nfunction R%.summary%(ctx, b%)\n(.-)\nend\n")
    assert(sum and sum:find("label = a.shelf and shelfLabel(ctx, a)", 1, true), "no shelf label")
    local fn = src:match("\nlocal function shelfLabel%(ctx, a%)\n(.-)\nend\n")
    assert(fn and fn:find('(a.template or ""):match("^(.-)%%1(.*)$")', 1, true), "the template not split at %1")
    assert(fn:find('require("lib/bookshelf_chip_bar").buildLabel(a.shelf,', 1, true), "not drawn as the bar draws it")
    local kit = io.open("lib/bookshelf_popup_kit.lua"):read("*a")
    assert(kit:find("label      = o.label,", 1, true), "headerButton drops the label widget")
    local btn = io.open("lib/bookshelf_chip_button.lua"):read("*a")
    assert(btn:find("local label_widget = opts.label", 1, true), "the button ignores a built label")
end)

t.test("a chips block with fill takes the filled row", function()
    local src = io.open("lib/bookshelf_editor_page.lua"):read("*a")
    local chips = src:match("\nfunction R%.chips%(ctx, b%)\n(.-)\nend\n")
    assert(chips and chips:find("if b.fill then return fillChips(ctx, b) end", 1, true))
    local fill = src:match("\nlocal function fillChips%(ctx, b%)\n(.-)\nend\n")
    assert(fill and fill:find("fillRows(#items, ctx.w, ctx.gap, need, b.fill == \"wrap\")", 1, true),
        "not the page's whole width")
    assert(fill:find("fillPlan(count, ctx.w, ctx.gap, need)", 1, true), "a row's cells not shared out")
    assert(fill:find("if icon and icons_only then return icon end", 1, true), "labels cut short instead of dropped")
end)

t.test("a hint not under a heading stands alone", function()
    eq(shape({ { type = "row", name = "a" }, { type = "hint", name = "h" } }), "a | h")
end)

t.test("the fallback rows tick what is on and grey what only explains", function()
    local rows = Page.toButtons({
        strip = { { type = "summary", text = "By Title (A-Z)." } },
        blocks = {
            { type = "chips", items = { { text = "Title", on = true }, { text = "Author" } } },
            { type = "segmented", label = "Binding", active = "h",
              items = { { key = "h", label = "Hardback" }, { key = "p", label = "Paperback" } },
              on_pick = function() end },
        },
    })
    eq(rows[1][1].text, "By Title (A-Z)."); eq(rows[1][1].enabled, false)
    eq(rows[2][1].text, "\xE2\x9C\x93 Title"); eq(rows[2][2].text, "  Author")
    eq(rows[3][1].text, "Binding")
    eq(rows[4][1].text, "\xE2\x9C\x93 Hardback")
end)

-- A folder's path shortened in the middle, so where it starts and the
-- folder's own name both stay in sight, wherever on the device it is
-- (maintainer: folders outside the home folder can be picked too).
t.test("a summary's actions fall back to a row of buttons under it", function()
    local hit
    local rows = Page.toButtons({ strip = { { type = "summary", text = "12 books",
        actions = { { icon = "x", label = "Move folder", callback = function() hit = "move" end },
                    { icon = "y", label = "Delete folder", callback = function() hit = "delete" end } } } } })
    eq(rows[1][1].text, "12 books")
    eq(rows[2][1].text, "Move folder"); eq(rows[2][2].text, "Delete folder")
    rows[2][2].callback(); eq(hit, "delete")
end)

t.test("a long path drops the folders nearest its name first", function()
    local function fitsIn(n) return function(s) return #s <= n end end
    local p = "/mnt/us/ebooks/Fiction/Standard Ebooks"
    eq(Page._shortenPath(p, fitsIn(100)), p)
    eq(Page._shortenPath(p, fitsIn(35)), "/mnt/us/ebooks/\xE2\x80\xA6/Standard Ebooks")
    eq(Page._shortenPath(p, fitsIn(28)), "/mnt/us/\xE2\x80\xA6/Standard Ebooks")
    eq(Page._shortenPath(p, fitsIn(20)), "/\xE2\x80\xA6/Standard Ebooks")
    -- Too narrow even for that: the shortest, and the text itself cuts it.
    eq(Page._shortenPath(p, fitsIn(5)), "/\xE2\x80\xA6/Standard Ebooks")
end)

t.test("a short or one-folder path is left alone", function()
    local function never() return false end
    eq(Page._shortenPath("/books", never), "/books")
    eq(Page._shortenPath("/", never), "/")
end)

t.test("a stepper with a segmented control flattens to its choices, then - value +", function()
    local picked
    local rows = Page.toButtons({ blocks = { { type = "stepper", value = "100%",
        on_dec = function() end, on_inc = function() end,
        seg = { items = { { key = "spine", label = "Spine" }, { key = "out", label = "Face out" } },
                active = "spine", on_pick = function(k) picked = k end } } } })
    eq(#rows, 2)
    eq(#rows[1], 2)
    assert(rows[1][1].text:find("Spine", 1, true))
    rows[1][2].callback()
    eq(picked, "out")
    rows[1][1].callback()
    eq(picked, "out", "the active one picked again")
    eq(rows[2][2].text, "100%")
    eq(rows[2][2].enabled, false, "no on_reset: the value is not a button")
    local reset = 0
    rows = Page.toButtons({ blocks = { { type = "stepper", value = "110%",
        on_dec = function() end, on_inc = function() end, on_reset = function() reset = reset + 1 end } } })
    rows[1][2].callback()
    eq(reset, 1)
end)

t.test("a stepper's segmented control sits beside it when it fits, else over it", function()
    local src = io.open("lib/bookshelf_editor_page.lua"):read("*a")
    local body = src:match("\n(function R%.stepper%(.-\nend)\n")
    assert(body:find("local side = probe:getSize().w <= room", 1, true))
    assert(body:find("return leftRight(seg, ctl, ctx.w)", 1, true))
end)

-- Buttons (STYLE.md): a grey card opens something; a tap that acts in place
-- is a plain outline (maintainer 2026-12-16: the grey cards had spread too
-- far, and an outline shows its press quicker). A stepper's - and + nudge,
-- so they are outlined nudges, their minus and plus drawn (one stroke).
t.test("a stepper's - and + are outlined nudges", function()
    local src = io.open("lib/bookshelf_editor_page.lua"):read("*a")
    local body = src:match("\n(function R%.stepper%(.-\nend)\n")
    assert(body, "R.stepper moved")
    assert(body:find("centre = true, nudge = true", 1, true), "the stepper's buttons are not nudges")
    assert(not body:find("card = true", 1, true), "the stepper's buttons are still grey cards")
    assert(body:find("Kit.button{ sign = sign", 1, true), "the minus and plus are not drawn")
    assert(body:find("Kit.nudgeWidth(", 1, true), "the stepper's buttons are not one width")
    local style = io.open("STYLE.md"):read("*a")
    assert(style:find("A grey card opens something", 1, true), "STYLE.md does not give the rule")
end)

t.test("chips that act in place are plain, chips that open something are cards", function()
    local src = io.open("lib/bookshelf_editor_page.lua"):read("*a")
    assert(src:find("plain = it.on ~= nil or not opensSomething(it), enabled = it.enabled,", 1, true), "fill chips")
    assert(src:find("it.on ~= nil or not opensSomething(it))", 1, true), "wrapped chips")
    local o = Page._opensSomething
    eq(o({ text = "Add ornament\xE2\x80\xA6" }), true)
    eq(o({ text = "Edit collection order \xE2\x80\xBA" }), true)
    eq(o({ text = "Edit collection order \xE2\x80\xBA " }), true)
    eq(o({ text = "Left" }), false)
    eq(o({ text = "Start", opens = true }), true)
    eq(o({ text = "Pick\xE2\x80\xA6", opens = false }), false)
    eq(o({ icon = "x" }), false)
end)

t.test("a row with stack reads label over value, and its pair with it", function()
    local src = io.open("lib/bookshelf_editor_page.lua"):read("*a")
    local row = src:match("\n(function Ctx:row%(b, w, stacked%).-\nend)\n")
    assert(row, "Ctx:row moved")
    assert(row:find("if stacked == nil then stacked = (b.stack and true) or not fits end", 1, true),
        "a lone stack row lays out side by side when it fits")
    local pairing = src:match("\nlocal function stack%(ctx, blocks, spacing%)(.-)\nend\n")
    assert(pairing and pairing:find('x.type == "row" and (x.stack or not select(4, ctx:rowParts(x, half_w)))', 1, true),
        "a stack row's partner lays out side by side, the pair two heights")
    assert(src:find("stack: always the label over the value", 1, true), "the block list does not say what stack does")
    -- The heading fits the card too, beside a cross or in a long translation.
    assert(row:find("Kit.iconHeading(b.icon, b.label, self.fs, ink, inner)", 1, true), "the heading runs past the card")
    local kit = io.open("lib/bookshelf_popup_kit.lua"):read("*a")
    local ih = kit:match("\nfunction Kit%.iconHeading%(glyph, text, font_size, ink, max_width%)(.-)\nend\n")
    assert(ih and ih:find("max_width - icon:getSize().w - gap", 1, true), "the icon's room is not taken off the heading")
    assert(kit:find("max_width = max_width }", 1, true), "Kit.heading drops its max width")
end)

t.done()
