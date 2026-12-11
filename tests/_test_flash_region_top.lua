-- tests/_test_flash_region_top.lua
-- A flashing page turn shows its rectangle (the panel inverts the region for
-- a moment). The rows' region began 2px under the shelf bar, and a driver
-- rounds a dithered refresh out to 8px, so on a Kobo Libra Colour the flash
-- started inside the bar's border. The flash's top edge sits in the gap.
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t = H.runner()
local src = io.open("lib/bookshelf_widget.lua"):read("*a")
local fn = src:match("(function BookshelfWidget:_flashRegionTop%(ry, shelf_top%).-\nend\n)")
assert(fn, "_flashRegionTop moved or was renamed")
local grid = src:match("(function BookshelfWidget%._refreshGrid%(%).-\nend\n)")
assert(grid, "_refreshGrid moved or was renamed")
local Screen = { scaleBySize = function(_s, n) return math.floor(n * 1.75) end }
local BW = load("local Screen = ...\nlocal BookshelfWidget = {}\n" .. grid .. fn .. "\nreturn BookshelfWidget")(Screen)
local function bar(y, h) return { _chip_bar = { dimen = { y = y, h = h } } } end

t.test("the Libra Colour's numbers: clear of the bar, on an 8px line, inside the gap", function()
    local top = BW._flashRegionTop(bar(545, 51), 598, 641)
    assert(top >= 596 + 7, "the flash still touches the bar: " .. top)
    H.eq(top % 8, 0, "the driver rounds an unaligned edge up the screen, back into the bar")
    assert(top <= 641, "the flash starts below the rows' top: " .. top)
end)

t.test("a region already reaching over the bar is left alone", function()
    H.eq(BW._flashRegionTop(bar(545, 51), 500, 641), 500, "a tall piece in front of the bar would keep its old pixels")
end)

t.test("a gap too small to hold the margin never pushes the edge past the rows", function()
    local top = BW._flashRegionTop(bar(545, 51), 598, 601)
    assert(top >= 598 and top <= 601, "the first row's top would not flash: " .. top)
end)

t.test("no shelf bar: the edge is only aligned", function()
    H.eq(BW._flashRegionTop({}, 598, 641), 600)
    H.eq(BW._flashRegionTop({}, 600, 641), 600)
end)

t.test("a top panel behind the bar ends lower than the bar: the flash clears the panel", function()
    -- The Libra Colour with a themed panel: bar ends at 620, panel at 640,
    -- row 1 starts at 657. The flash began at 640, on the panel's rounded edge.
    local w = bar(569, 51); w._top_panel_bottom = 640
    local top = BW._flashRegionTop(w, 640, 657)
    assert(top >= 640 + 7 and top <= 657, "the flash clips the panel's bottom edge: " .. top)
    H.eq(top % 8, 0)
    -- The rows' region may start anywhere under the bar, inside the panel's bleed.
    H.eq(BW._flashRegionTop(w, 622, 657), top, "a region starting in the panel's bleed kept the old edge")
end)

t.test("an MTK Kobo rounds every refresh to 16 px: the edge goes on a 16 px line", function()
    Screen.alignment_constraint, Screen.dither_alignment_constraint = 16, 16
    local w = bar(569, 51); w._top_panel_bottom = 646
    local top = BW._flashRegionTop(w, 640, 700)
    Screen.alignment_constraint, Screen.dither_alignment_constraint = nil, nil
    H.eq(top % 16, 0, "rounded out, the flash went back over the panel")
    assert(top >= 646, "the flash clips the panel: " .. top)
    H.eq(BW._refreshGrid(), 8, "no constraint: a dithered refresh's 8")
end)

t.test("the gap a flash leaves out is refreshed quietly, on a later tick", function()
    local later = src:match("(function BookshelfWidget:_flashGapLater%(ry, fy%).-\nend\n)")
    assert(later, "no _flashGapLater: a heart that left the gap stays on the panel")
    local Geom = { new = function(_s, o) return o end }
    local queued, ticks = {}, {}
    local UIManager = {
        -- Not nextTick: that runs before the repaint that sends the flash,
        -- and the strip was merged into it all the same (Libra Colour log).
        tickAfterNext = function(_s, f) ticks[#ticks + 1] = f end,
        setDirty = function() error("through UIManager a partial counts towards its periodic flash") end,
    }
    local Screen = {
        refreshPartial = function(_s, x, y, rw, rh, dither)
            queued[#queued + 1] = { x = x, y = y, w = rw, h = rh, dither = dither }
        end,
    }
    local G = load("local Geom, UIManager, Screen = ...\nlocal BookshelfWidget = {}\n" .. later .. "\nreturn BookshelfWidget")(Geom, UIManager, Screen)
    local w = { width = 1264, dithered = true }
    G.live = w
    local r = G._flashGapLater(w, 637, 648)
    H.eq(r.y, 637); H.eq(r.h, 11); H.eq(r.w, 1264)
    -- UIManager merges refreshes that share an edge and keeps the stronger
    -- mode: queued beside the flash, the strip became part of it.
    H.eq(#queued, 0, "queued in the same repaint, the strip is merged into the flash")
    ticks[1]()
    -- Partial, not "ui": a colour Kobo's driver flashed it as "ui".
    H.eq(queued[1].y, 637); H.eq(queued[1].h, 11); H.eq(queued[1].w, 1264)
    H.eq(queued[1].dither, true, "a dithered shelf's strip is refreshed in colour")
    H.eq(G._flashGapLater(w, 648, 648), nil, "an empty strip is no refresh")
    H.eq(#ticks, 1)
    -- A shelf that closed before the tick asks for nothing.
    G._flashGapLater(w, 637, 648); G.live = {}; ticks[2]()
    H.eq(#queued, 1)
end)

t.test("only a flashing turn uses it: both scoped refreshes and the offscreen route", function()
    local n = 0
    for _ in src:gmatch("local fy = self:_flashRegionTop%(ry, shelf_top%)\n%s+self:_flashGapLater%(ry, fy%)") do n = n + 1 end
    H.eq(n, 2, "a scoped flashing page turn does not clean its edge and refresh the gap")
    assert(src:find('local fy = mode == "full" and self:_flashRegionTop(ry, shelf_top) or nil', 1, true),
        "the offscreen route flashes the old rectangle")
end)

t.test("the animated flash refreshes the gap only when the turn changed a pixel in it", function()
    local cmp = src:find("local gap_changed = BookshelfWidget._stripDiffers(Screen.bb, new_bb,", 1, true)
    local blit = src:find("Screen.bb:blitFrom(new_bb, 0, ry, 0, ry, self.width, fy - ry)", 1, true)
    assert(cmp and blit and cmp < blit, "compared after the blit, the old page's pixels are already gone")
    assert(src:find("if gap_changed then self:_flashGapLater(ry, fy) end\n                    ry = fy", 1, true),
        "every animated flash gets a second refresh of the gap")
end)

t.test("the offscreen route refreshes the gap only when the turn changed a pixel in it", function()
    local body = src:match("function BookshelfWidget:_pageShowOffscreen%(.-\nend\n")
    local cmp = body:find("_stripDiffers(Screen.bb, src,", 1, true)
    local blit = body:find("Screen.bb:blitFrom(src, 0, ry,", 1, true)
    assert(cmp and blit and cmp < blit, "compared after the blit, the old page's pixels are already gone")
    assert(body:find("if gap_changed then self:_flashGapLater(ry, fy) end", 1, true),
        "every flashing turn gets a second, visible refresh of a bare gap")
end)

t.test("a strip that cannot be compared counts as changed", function()
    local fn2 = src:match("(function BookshelfWidget%._stripDiffers%(a, b, ay, by, w, h%).-\nend\n)")
    assert(fn2, "no _stripDiffers")
    local BW2 = load("local BookshelfWidget = {}\n" .. fn2 .. "\nreturn BookshelfWidget")()
    -- No _screenLike here: the copy throws, and a heart left on the panel is
    -- worse than a refresh too many.
    H.eq(BW2._stripDiffers({}, {}, 0, 0, 10, 2), true)
end)

t.done()
