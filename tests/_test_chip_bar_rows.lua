-- tests/_test_chip_bar_rows.lua
-- Headless tests for the shelf menu wrapped onto several rows (issue 514).
-- real ChipBar with stubbed KOReader UI modules: narrow width + long labels
-- force overflow, and we assert the pagination wiring (chevrons appear, off-page
-- chips are not rendered, paging moves the window). Run: lua tests/_test_chip_bar_pages.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

-- Minimal class with new()->init() and extend(), for the widget base classes.
local function klass()
    local c = {}; c.__index = c
    function c:extend(t) t = t or {}; setmetatable(t, self); t.__index = t; return t end
    function c:new(o) o = o or {}; setmetatable(o, self); if o.init then o:init() end; return o end
    return c
end

package.loaded["ui/widget/container/inputcontainer"] = klass()
package.loaded["ui/widget/container/framecontainer"]  = klass()
package.loaded["ui/widget/container/centercontainer"] = klass()
package.loaded["ui/widget/overlapgroup"]              = klass()
package.loaded["ui/widget/horizontalgroup"]           = klass()
package.loaded["ui/widget/horizontalspan"]            = klass()
package.loaded["ui/widget/widget"]                    = klass()
package.loaded["ui/widget/linewidget"]                = klass()
package.loaded["ui/widget/verticalgroup"]              = klass()
package.loaded["ui/widget/iconwidget"]                = klass()
-- TextWidget: width proportional to text length so longer labels measure wider.
local TW = klass()
function TW:getSize() return { w = #(self.text or "") * 9, h = 16 } end
function TW:free() end
package.loaded["ui/widget/textwidget"]    = TW
package.loaded["ui/widget/textboxwidget"] = klass()
package.loaded["ui/geometry"]   = { new = function(_, t) return t or {} end }
package.loaded["ui/gesturerange"] = { new = function(_, t) return t or {} end }
package.loaded["ui/size"] = {
    padding = { default = 4, large = 8, small = 3, fullscreen = 16 },
    border  = { thin = 1, thick = 3 }, line = { medium = 1 },
}
package.loaded["ui/font"] = { getFace = function() return {} end }
package.loaded["ui/uimanager"] = { setDirty = function() end }
package.loaded["ffi/blitbuffer"] = { COLOR_BLACK = 0, COLOR_WHITE = 0xFF, gray = function(v) return v end }
package.loaded["device"] = { screen = { scaleBySize = function(_, n) return n end } }
package.loaded["lib/bookshelf_fonts"] = { getFace = function() return {}, false end }
package.loaded["lib/bookshelf_text_segments"] = {
    upper = function(s) return s end,
    labelSegments = function(s) return { { text = s or "", class = "text" } } end,
}
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(_, default) return default end,   -- chip_font_scale -> nil -> 100
    isTrue = function() return false end,             -- chip_flex_widths off (equal-share)
    -- chip_uppercase_labels defaults ON, so the widths measured here are the
    -- uppercase ones - the same shape the plugin ships with.
    nilOrTrue = function() return true end,
    generation = function() return 0 end,
}

local ChipBar = dofile("lib/bookshelf_chip_bar.lua")

local pass, fail = 0, 0
local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end

local function makeChips(labels)
    local chips = { { key = "current", nerd_glyph = "C", action = true } }
    for _i, l in ipairs(labels) do chips[#chips + 1] = { key = l, label = l } end
    chips[#chips + 1] = { key = "search", nerd_glyph = "S", action = true }
    return chips
end
local SIX = { "HOME", "RECENT", "SERIES", "AUTHORS", "FAVOURITES", "MANGA" }
local function bar(labels, width, rows, extra)
    local o = { chips = makeChips(labels), active = labels[1], selected_key = labels[1],
                width = width, height = 40, rows = rows }
    for k, v in pairs(extra or {}) do o[k] = v end
    return ChipBar:new(o)
end

test("bandHeight: rows of the row height and a line between each", function()
    assert(ChipBar.bandHeight(40, 1) == 40)
    assert(ChipBar.bandHeight(40, 2) == 81)
    assert(ChipBar.bandHeight(40, 3) == 122)
end)

test("two rows: shelves on both, the buttons on the first", function()
    local b = bar(SIX, 900, 2)
    assert(b.dimen.h == 81, "dimen.h=" .. tostring(b.dimen.h))
    local ys = {}
    for _i, l in ipairs(SIX) do
        local d = b._chip_dimens[l]
        assert(d, l .. " rendered")
        ys[d.y] = true
    end
    assert(ys[0] and ys[41], "chips on y 0 and 41")
    assert(b._chip_dimens.current.y == 0 and b._chip_dimens.search.y == 0, "buttons on row 1")
    assert(b._pages.multi == false, "no paging")
end)

test("two rows: a tap on the second row picks that row's chip", function()
    local got
    local b = bar(SIX, 900, 2, { on_change = function(k) got = k end })
    b.dimen.x, b.dimen.y = 0, 100
    local target
    for _i, l in ipairs(SIX) do
        if b._chip_dimens[l].y > 0 then target = l break end
    end
    local d = b._chip_dimens[target]
    b.flashPending = function() end
    b:onTapStrip(nil, { pos = { x = d.x + 2, y = 100 + d.y + 5 } })
    assert(got == target, "tapped " .. tostring(got) .. " wanted " .. target)
    -- The same x on the first row is a different chip (or none).
    got = nil
    b:onTapStrip(nil, { pos = { x = d.x + 2, y = 105 } })
    assert(got ~= target, "row 1 at that x is not the row-2 chip")
end)

test("two rows, too many shelves: pages, chevrons on the second row", function()
    local many = {}
    for i = 1, 20 do many[i] = "SHELF NUMBER " .. i end
    local b = bar(many, 600, 2)
    assert(b._pages.multi, "pages")
    local nx = b._chip_dimens.__chip_nextpage
    assert(nx and nx.y == 41, "next chevron on the second row")
    assert(b:onSwipeStrip(nil, { direction = "west" }) == true and b._page == 2)
    assert(b._chip_dimens.__chip_prevpage.y == 41, "prev chevron on the second row")
end)

test("two rows, equal widths: a long label is not cut where the row can hold it", function()
    local labels = { "A", "B", "C", "ADVENTURES AND MORE", "D", "E", "F", "G", "H", "I", "J", "K",
                     "L", "M", "N", "O", "P", "Q", "R", "S" }
    local b = bar(labels, 700, 2)
    for _i, l in ipairs(labels) do
        local d = b._chip_dimens[l]
        if d then
            local natural = #l * 9 + 16
            assert(d.w >= natural, l .. " is " .. d.w .. " wide, needs " .. natural)
        end
    end
end)

test("one row: as it always was", function()
    local b = bar(SIX, 900, 1)
    assert(b.dimen.h == 40)
    assert(b._chip_dimens.HOME.y == nil or b._chip_dimens.HOME.y == 0)
end)

-- ── rounded bottom corners ─────────────────────────────────────────────
-- A fake buffer: pixels in a table, "bg" until painted.
local function fakeBB()
    local px = {}
    local bb = {}
    function bb:getPixel(x, y) return px[x .. "," .. y] or "bg" end
    function bb:setPixel(x, y, c) px[x .. "," .. y] = c end
    function bb:fill(x, y, w, h, c)
        for i = x, x + w - 1 do for j = y, y + h - 1 do px[i .. "," .. j] = c end end
    end
    return bb, px
end

local ALL = { tl = true, tr = true, bl = true, br = true }

test("corners: outside the arc gets back what was there, the arc is inked", function()
    local bb = fakeBB()
    local W, H, r, bw = 100, 40, 8, 1
    local snap = ChipBar._snapCorners(bb, 0, 0, W, H, r, ALL)
    bb:fill(0, 0, W, H, "bar")                       -- the strip, square
    ChipBar._cutCorners(bb, 0, 0, W, H, r, bw, "ink", snap, ALL)
    for _i, p in ipairs({ { 0, 0 }, { W - 1, 0 }, { 0, H - 1 }, { W - 1, H - 1 } }) do
        assert(bb:getPixel(p[1], p[2]) == "bg", "corner tip restored at " .. p[1] .. "," .. p[2])
    end
    assert(bb:getPixel(r, H - r - 1) == "bar", "inside the arc untouched")
    local inked = 0
    for i = 0, r do for j = 0, r do if bb:getPixel(i, j) == "ink" then inked = inked + 1 end end end
    assert(inked >= r, "top-left arc drawn: " .. inked)
end)

test("corners: only the corners asked for", function()
    local bb = fakeBB()
    local W, H, r = 100, 40, 8
    local which = { tr = true, bl = true }
    local snap = ChipBar._snapCorners(bb, 0, 0, W, H, r, which)
    bb:fill(0, 0, W, H, "bar")
    ChipBar._cutCorners(bb, 0, 0, W, H, r, 1, "ink", snap, which)
    assert(bb:getPixel(0, 0) == "bar", "top-left square")
    assert(bb:getPixel(W - 1, 0) == "bg", "top-right round")
    assert(bb:getPixel(0, H - 1) == "bg", "bottom-left round")
    assert(bb:getPixel(W - 1, H - 1) == "bar", "bottom-right square")
end)

test("corners: a bar painted twice keeps its corners (snapshot of its own last paint)", function()
    local bb = fakeBB()
    local W, H, r = 100, 40, 8
    for _pass = 1, 2 do
        local snap = ChipBar._snapCorners(bb, 0, 0, W, H, r, ALL)
        bb:fill(0, 0, W, H, "bar")
        ChipBar._cutCorners(bb, 0, 0, W, H, r, 1, "ink", snap, ALL)
    end
    assert(bb:getPixel(0, H - 1) == "bg", "still the background")
end)

test("corners: an arc can be as thick as the edge it rounds (per corner)", function()
    local bb = fakeBB()
    local W, H, r = 100, 40, 8
    local snap = ChipBar._snapCorners(bb, 0, 0, W, H, r, ALL)
    bb:fill(0, 0, W, H, "bar")
    ChipBar._cutCorners(bb, 0, 0, W, H, r, { tl = 1, tr = 1, bl = 3, br = 1 }, "ink", snap, ALL)
    local function inked(x0, y0)
        local n = 0
        for i = x0, x0 + r - 1 do for j = y0, y0 + r - 1 do if bb:getPixel(i, j) == "ink" then n = n + 1 end end end
        return n
    end
    assert(inked(0, H - r) > inked(W - r, H - r) * 2,
        "the thick corner's arc is not thicker: " .. inked(0, H - r) .. " vs " .. inked(W - r, H - r))
end)

test("corners: the tap's ring makes its corner's arc thick", function()
    local b = bar(SIX, 900, 2)
    b.round_corners = true
    local bl = b._corner_chips.bl
    assert(b:_cornerWidths().bl == 1, "thin at rest")
    b._pending_key = bl.key
    assert(b:_cornerWidths().bl == 3, "the ring's thickness while it is up")
    assert(b:_cornerWidths().tr == 1, "the other corners stay thin")
end)

test("corners: a selected shelf's arc is in its own outline colour", function()
    -- A custom selected colour draws a BLACK outline; the strip's ink on a
    -- dark bar is white. Inked in the strip's, the arc ran white past the
    -- button's black outline: a blob (PW5, bottom-right).
    local b = bar(SIX, 900, 2)
    b.round_corners = true
    local real = ChipBar._activeColors
    ChipBar._activeColors = function() return "WHITE_FILL", "INK" end
    b.active = b._corner_chips.br.key
    local inks = b:_cornerInks()
    ChipBar._activeColors = real
    assert(inks.br == 0, "the selected corner's arc: " .. tostring(inks.br))   -- COLOR_BLACK
    assert(inks.tr ~= 0 or inks.tr == ChipBar._stripInkForTests(), "others keep the strip's ink")
end)

test("corners: the tap flash on a rounded corner is not the two-tone refresh", function()
    -- What lies outside the arc is the page (a wallpaper), and A2 turned it
    -- white for the length of the flash: a sharp white corner (PW5).
    local dirty
    package.loaded["ui/uimanager"].setDirty = function(_s, _w, mode) dirty = mode end
    package.loaded["ui/uimanager"].widgetRepaint = function() end
    package.loaded["ui/uimanager"].forceRePaint = function() end
    local b = bar(SIX, 900, 2, { show_parent = {}, solid_ground = true })
    b.round_corners = true
    b.dimen.x, b.dimen.y = 0, 0
    b:flashPending(b._corner_chips.bl.key)
    assert(dirty == "ui", "corner flash mode " .. tostring(dirty))
    b = bar(SIX, 900, 2, { show_parent = {}, solid_ground = true })
    b.round_corners = true
    b.dimen.x, b.dimen.y = 0, 0
    local mid
    for _i, l in ipairs(SIX) do
        local c = b._corner_chips
        if b._chip_dimens[l] and l ~= c.bl.key and l ~= c.br.key and l ~= c.tl.key and l ~= c.tr.key then mid = l break end
    end
    b:flashPending(mid)
    assert(dirty == "fast", "a shelf away from the corners keeps the quick flash: " .. tostring(dirty))
end)

test("corners: what is put back can come from another buffer (the page wipe)", function()
    -- The page wipe paints the strip into a buffer of its own laid over the
    -- bare wallpaper, without the panel's tint. What lies outside the arc on
    -- SCREEN is the right background; taken from the wipe's buffer, the
    -- corners came back as squares of untinted wallpaper (PW5, page 2).
    local screen, wipe = fakeBB(), fakeBB()
    local W, H, r = 100, 40, 8
    screen:fill(0, 0, W + 20, H + 20, "panel")
    wipe:fill(0, 0, W + 20, H + 20, "wallpaper")
    local b = bar(SIX, 900, 2)
    b.round_corners = true
    b[1].getSize = function() return { w = W, h = H } end
    b.width, b.dimen.h = W, H
    b:_paintRounded(wipe, 0, 0, function() wipe:fill(0, 0, W, H, "bar") end, screen)
    assert(wipe:getPixel(0, H - 1) == "panel", "corner put back from: " .. tostring(wipe:getPixel(0, H - 1)))
end)

test("corners: Android night mode inks the arc once, not twice", function()
    -- setPixel applies the buffer's invert flag itself, and Android inverts
    -- the whole frame again at the blit: the arc came out the opposite of
    -- the strip's outline (black arcs on a white-edged dark strip). The flag
    -- is off while the corners are read and written, as Color.rawInvertBegin
    -- does for KOReader's rounded RGB32 paints.
    local dev = package.loaded["device"]
    local was = dev.isAndroid
    dev.isAndroid = function() return true end
    local ok, err = pcall(function()
        local bb = fakeBB()
        local inv = 1
        function bb:getInverse() return inv end
        function bb:setInverse(v) inv = v end
        local get, set = bb.getPixel, bb.setPixel
        local flags = {}
        function bb:getPixel(x, y) flags[#flags + 1] = inv; return get(self, x, y) end
        function bb:setPixel(x, y, c) flags[#flags + 1] = inv; return set(self, x, y, c) end
        local W, H, r = 100, 40, 8
        local paint_inv
        local b = bar(SIX, 900, 2)
        b.round_corners = true
        b[1].getSize = function() return { w = W, h = H } end
        b.width, b.dimen.h = W, H
        b:_paintRounded(bb, 0, 0, function() paint_inv = inv; bb:fill(0, 0, W, H, "bar") end)
        assert(#flags > 0, "corners read and written")
        for _i, f in ipairs(flags) do assert(f == 0, "a corner pixel went through the invert flag") end
        assert(paint_inv == 1, "the strip itself paints as before")
        assert(inv == 1, "the flag is back on afterwards")
        assert(bb:getPixel(0, H - 1) == "bg", "corner tip put back")
    end)
    dev.isAndroid = was
    if not ok then error(err, 0) end
end)

-- Which corners a bar rounds: all four, except a TOP corner where a SELECTED
-- currently reading or micro modules button stands (its roof needs it
-- square); its bottom corner rounds.
local function cornersOf(b)
    b.round_corners = true
    local fake = { getSize = function() return { w = b.width, h = b.dimen.h } end }
    b[1] = b[1] or fake
    local set = b:_cornerSet()
    local out = {}
    for _i, k in ipairs({ "tl", "tr", "bl", "br" }) do if set and set[k] then out[#out + 1] = k end end
    return table.concat(out, " ")
end

test("corners: all four when no button is selected", function()
    assert(cornersOf(bar(SIX, 900, 2)) == "tl tr bl br")
    assert(cornersOf(bar(SIX, 900, 1)) == "tl tr bl br")
end)

test("corners: a selected currently-reading button keeps its corner square", function()
    local chips = makeChips(SIX); chips[1].selected = true
    local b = ChipBar:new{ chips = chips, active = "HOME", width = 900, height = 40, rows = 2 }
    assert(cornersOf(b) == "tr bl br", cornersOf(b))
    local b1 = ChipBar:new{ chips = makeChips(SIX), active = "HOME", width = 900, height = 40, rows = 1 }
    b1.chips[1].selected = true; b1:_buildChipRow()
    assert(cornersOf(b1) == "tr bl br", "one row: its top square, its bottom round: " .. cornersOf(b1))
end)

test("corners: a selected modules button on the right keeps its corner square", function()
    local chips = makeChips(SIX)
    chips[#chips + 1] = { key = "modules", nerd_glyph = "M", action = true, selected = true }
    local b = ChipBar:new{ chips = chips, active = "HOME", width = 900, height = 40, rows = 2 }
    assert(cornersOf(b) == "tl bl br", cornersOf(b))
end)

test("corners: off unless asked for", function()
    local b = bar(SIX, 900, 2)
    assert(b:_cornerSet() == nil)
end)

-- ── drilled in: the trail above, where you are below ────────────────────
local function crumbBar(rows, extra)
    local o = { chips = makeChips(SIX), active = "HOME", width = 900, height = 40, rows = rows,
                breadcrumb_path = { { label = "Some series" }, { label = "Volume one" } },
                chip_pill_label = "HOME" }
    for k, v in pairs(extra or {}) do o[k] = v end
    return ChipBar:new(o)
end

test("drilled, two rows: the deepest crumb is on the second row", function()
    local b = crumbBar(2)
    assert(b.dimen.h == 81, "keeps the two rows' height")
    local deepest, others = nil, 0
    for _i, z in ipairs(b._breadcrumb_zones) do
        if z.depth == 2 then deepest = z else others = others + 1; assert((z.y or 0) == 0, "trail on row 1") end
    end
    assert(deepest and deepest.y and deepest.y > 40, "deepest on row 2: y=" .. tostring(deepest and deepest.y))
end)

test("drilled, two rows: taps find the row", function()
    local got
    local b = crumbBar(2, { on_breadcrumb = function(d) got = d end })
    b.dimen.x, b.dimen.y = 0, 100
    local deepest, pill
    for _i, z in ipairs(b._breadcrumb_zones) do
        if z.depth == 2 then deepest = z elseif z.depth == 0 then pill = z end
    end
    b:onTapStrip(nil, { pos = { x = deepest.x + 1, y = 100 + deepest.y + 2 } })
    assert(got == 2, "the name taps as the deepest crumb, got " .. tostring(got))
    got = nil
    b:onTapStrip(nil, { pos = { x = deepest.x + deepest.w + 20, y = 100 + deepest.y + 2 } })
    assert(got == nil, "row 2 past the name is nothing, not a crumb above it")
    b:onTapStrip(nil, { pos = { x = pill.x + 2, y = 102 } })
    assert(got == 0, "the pill on row 1 still taps")
end)

test("drilled, one row: the deepest crumb stays at the end of the trail", function()
    local b = crumbBar(1)
    for _i, z in ipairs(b._breadcrumb_zones) do assert((z.y or 0) == 0) end
end)

test("corners, drilled in: the left end of the trail rounds", function()
    local b = crumbBar(2)
    assert(cornersOf(b) == "tl bl", cornersOf(b))
    local chips = makeChips(SIX); chips[1].selected = true
    local b2 = crumbBar(2, { chips = chips })
    assert(cornersOf(b2) == "bl", "a selected currently-reading button there: top square, bottom round: " .. cornersOf(b2))
end)

test("drilled, several rows: the ground stays on the trail's row", function()
    -- The name on the row below sits on the panel, in the panel's ink. A
    -- ground reaching down to it was a white slab with the name, white on a
    -- dark panel, invisible on it (PW5, three rows, a genre list).
    local IC = package.loaded["ui/widget/container/inputcontainer"]
    IC.paintTo = IC.paintTo or function() end
    local b = crumbBar(3)
    b[1].getSize = function() return { w = 900, h = 122 } end
    local got
    b._paintGround = function(_self, _bb, _x, _y, w, h) got = { w = w, h = h } end
    b:paintTo({}, 0, 0)
    assert(got and got.h == b._crumb_band_h, "ground h=" .. tostring(got and got.h)
        .. ", the trail's row is " .. tostring(b._crumb_band_h))
end)

-- The corners as they were first written, per pixel on every paint: the
-- reference the precomputed masks must match pixel for pixel.
local function refCorners(bb, x, y, w, h, r, bw_all, ink_all, which, paint)
    local CORNERS = { "tl", "tr", "bl", "br" }
    local function sq(k)
        local left, top = (k == "tl" or k == "bl"), (k == "tl" or k == "tr")
        return left and x or (x + w - r), top and y or (y + h - r),
               left and (x + r) or (x + w - r), top and (y + r) or (y + h - r)
    end
    local snap = {}
    for _i, k in ipairs(CORNERS) do
        if which[k] then
            local x0, y0 = sq(k)
            for j = y0, y0 + r - 1 do for i = x0, x0 + r - 1 do snap[i .. "," .. j] = bb:getPixel(i, j) end end
        end
    end
    paint()
    for _i, k in ipairs(CORNERS) do
        local bw = type(bw_all) == "table" and (bw_all[k] or 1) or bw_all
        local ink = type(ink_all) == "table" and ink_all[k] or ink_all
        if which[k] then
            local x0, y0, cx, cy = sq(k)
            for j = y0, y0 + r - 1 do
                for i = x0, x0 + r - 1 do
                    local dx, dy = (i + 0.5) - cx, (j + 0.5) - cy
                    local outward = ((k == "tl" or k == "bl") and dx < 0 or (k == "tr" or k == "br") and dx > 0)
                        and ((k == "tl" or k == "tr") and dy < 0 or (k == "bl" or k == "br") and dy > 0)
                    if outward then
                        local d = math.sqrt(dx * dx + dy * dy)
                        if d > r then
                            local c = snap[i .. "," .. j]
                            if c ~= nil then bb:setPixel(i, j, c) end
                        elseif d > r - bw then
                            bb:setPixel(i, j, ink)
                        end
                    end
                end
            end
        end
    end
end

test("corners: the same pixels as the per-pixel original, from far fewer reads", function()
    -- A different ground under every pixel, so a pixel put back from the
    -- wrong place shows.
    local function groundBB()
        local bb, px = fakeBB()
        local reads = 0
        local get = bb.getPixel
        function bb:getPixel(i, j) reads = reads + 1; return get(self, i, j) end
        for i = -2, 130 do for j = -2, 60 do px[i .. "," .. j] = "g" .. i .. "/" .. j end end
        return bb, px, function() return reads end
    end
    local whichs = { ALL, { tr = true, bl = true }, { tl = true }, {} }
    local bws = { 1, 2, 3, { tl = 1, tr = 2, bl = 3, br = 1 } }
    local inks = { "ink", { tl = "a", tr = "b", bl = "c", br = "d" } }
    local checked = 0
    for r = 2, 15 do
        for _wi, which in ipairs(whichs) do
            for _bi, bw in ipairs(bws) do
                for _ii, ink in ipairs(inks) do
                    local W, H, X, Y = 100, 40, 3, 5
                    local a, apx = groundBB()
                    refCorners(a, X, Y, W, H, r, bw, ink, which, function() a:fill(X, Y, W, H, "bar") end)
                    local b, bpx, reads = groundBB()
                    local snap = ChipBar._snapCorners(b, X, Y, W, H, r, which)
                    local n_reads = reads()
                    b:fill(X, Y, W, H, "bar")
                    ChipBar._cutCorners(b, X, Y, W, H, r, bw, ink, snap, which)
                    for key, v in pairs(apx) do
                        assert(bpx[key] == v, string.format("r=%d pixel %s: %s, was %s", r, key, tostring(bpx[key]), tostring(v)))
                    end
                    for key, v in pairs(bpx) do assert(apx[key] == v, "extra pixel " .. key) end
                    local corners = 0
                    for _k, on in pairs(which) do if on then corners = corners + 1 end end
                    -- only what lies outside the arc is read: about a fifth
                    -- of each square, where every pixel of it was
                    assert(n_reads <= math.ceil(corners * r * r * 0.4),
                        string.format("r=%d: %d pixels read for %d corners", r, n_reads, corners))
                    checked = checked + 1
                end
            end
        end
    end
    assert(checked == 14 * 4 * 4 * 2)
end)

print(string.format("%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
