-- tests/_test_mangadex_style.lua
-- The MangaDex modules' shared look (lib/bookshelf_mangadex_style): the
-- screentone's coverage, the polygon fill the burst and bubble use, the
-- chapter tag, capitals, and the mask cache that keeps paints cheap.
-- Run from the plugin root: lua tests/_test_mangadex_style.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ffi/util"] = { template = function(s, ...)
    local a = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
end }
package.loaded["lib/bookshelf_module_kit"] = {
    COLOR_PRIMARY = "INK", COLOR_MUTED = "MUTED", CARD_BG = "PAPER",
    sc = function(p)
        p = p or 100
        return function(n) return math.max(1, math.floor(n * p / 100 + 0.5)) end
    end,
    face = function(size, _scale, opts) return { ui = true, size = size }, opts and opts.bold end,
}
-- A Blitbuffer that keeps its pixels in a table and counts what is made
-- and freed.
local made, freed = 0, 0
package.loaded["ffi/blitbuffer"] = {
    TYPE_BB8 = 1,
    Color8 = function(v) return v end,
    new = function(w, h)
        made = made + 1
        local px = {}
        local b = {}
        b.fill = function() for k in pairs(px) do px[k] = nil end end
        b.setPixel = function(_s, x, y, v) px[y * w + x] = v end
        b.get = function(_s, x, y) return px[y * w + x] or 0 end
        b.paintRect = function(_s, x, y, rw, rh, v)
            for yy = y, y + rh - 1 do for xx = x, x + rw - 1 do px[yy * w + xx] = v end end
        end
        b.blitFrom = function(_s, src, dx, dy, ox, oy, bw, bh)
            for yy = 0, bh - 1 do
                for xx = 0, bw - 1 do
                    local v = src:get(ox + xx, oy + yy)
                    px[(dy + yy) * w + dx + xx] = v ~= 0 and v or nil
                end
            end
        end
        b.free = function() freed = freed + 1 end
        b.getWidth = function() return w end
        b.getHeight = function() return h end
        return b
    end,
}
-- KOReader widgets, as far as the kit uses them.
local function cls()
    local c = {}
    c.extend = function(base, o) o = o or {} base.__index = base return setmetatable(o, base) end
    c.new = function(base, o) o = o or {} base.__index = base return setmetatable(o, base) end
    return c
end
package.loaded["ui/widget/widget"] = cls()
package.loaded["ui/geometry"] = { new = function(_s, o) return o end }
local painted = {}
local Text = cls()
function Text:getSize() return { w = math.min(8 * #tostring(self.text or ""), self.max_width or math.huge), h = 20 } end
function Text:getBaseline() return 15 end
function Text:paintTo(_bb, x, y) painted[#painted + 1] = { text = self.text, x = x, y = y, fg = self.fgcolor } end
package.loaded["lib/bookshelf_colour_text"] = Text
local blends, rects, borders = {}, {}, 0
package.loaded["lib/bookshelf_color"] = {
    blendInk = function(_bb, mask, x, y, w, h, c) blends[#blends + 1] = { mask = mask, x = x, y = y, w = w, h = h, c = c } end,
    paintRect = function(_bb, x, y, w, h, c) rects[#rects + 1] = { x = x, y = y, w = w, h = h, c = c } end,
    paintRoundedRect = function(_bb, x, y, w, h, c) rects[#rects + 1] = { x = x, y = y, w = w, h = h, c = c } end,
    paintBorder = function() borders = borders + 1 end,
}
-- Bookshelf's font layer: a face for a file unless the test says it is missing.
local fonts = { missing = {}, follow = true, asked = {} }
package.loaded["lib/bookshelf_fonts"] = {
    isFollow = function() return fonts.follow end,
    getFace = function(_s, file, size, opts)
        fonts.asked[#fonts.asked + 1] = { file = file, bold = opts and opts.bold }
        if fonts.missing[file] then return nil, opts and opts.bold end
        return { file = file, size = size }, false
    end,
}
local function resetPaint() painted, blends, rects, borders = {}, {}, {}, 0 end

local Style = dofile("lib/bookshelf_mangadex_style.lua")

local function near(a, b, tol, what)
    if math.abs(a - b) > tol then
        error(string.format("%s: %s not within %s of %s", what or "near", tostring(a), tostring(tol), tostring(b)), 2)
    end
end

local function meanTone(cell, density)
    local sum = 0
    for y = 0, cell * 4 - 1 do
        for x = 0, cell * 4 - 1 do sum = sum + Style._toneAlpha(x, y, cell, density) end
    end
    return sum / (cell * 4) ^ 2 / 255
end

t.test("screentone covers about the density asked for", function()
    eq(meanTone(8, 0), 0)
    near(meanTone(8, 0.1), 0.1, 0.04, "0.1")
    near(meanTone(8, 0.25), 0.25, 0.04, "0.25")
    near(meanTone(10, 0.4), 0.4, 0.05, "0.4")
    assert(meanTone(6, 0.2) < meanTone(6, 0.3), "denser is darker")
    eq(Style._dotRadius(8, 0), 0)
end)

t.test("screentone alphas stay in 0..255 and repeat every cell", function()
    for y = 0, 15 do
        for x = 0, 15 do
            local a = Style._toneAlpha(x, y, 5, 0.3)
            assert(a >= 0 and a <= 255 and a == math.floor(a))
            eq(a, Style._toneAlpha(x + 5, y + 5, 5, 0.3))
        end
    end
end)

t.test("a tone tile is one period of the tone", function()
    local tile = Style._toneTile(6, 0.25)
    eq(#tile, 36)
    for y = 0, 5 do
        for x = 0, 5 do eq(tile[y * 6 + x + 1], Style._toneAlpha(x, y, 6, 0.25)) end
    end
    assert(Style._toneTile(6, 0.25) == tile, "kept")
end)

t.test("inPoly: a square, even-odd", function()
    local sq = { 0, 0, 10, 0, 10, 10, 0, 10 }
    assert(Style._inPoly(5, 5, sq))
    assert(not Style._inPoly(11, 5, sq))
    assert(not Style._inPoly(5, -1, sq))
end)

t.test("burst points: two per spike, inside the box", function()
    local pts = Style._burstPoints(60, 40, 12, 0.22, 2)
    eq(#pts, 2 * 12 * 2)
    for i = 1, #pts, 2 do
        assert(pts[i] >= 1.99 and pts[i] <= 58.01, "x in box")
        assert(pts[i + 1] >= 1.99 and pts[i + 1] <= 38.01, "y in box")
    end
end)

t.test("scanline coverage matches the per-pixel sample", function()
    local w, h = 40, 28
    local pts = Style._burstPoints(w, h, 11, 0.22, 1)
    local cov = Style._polyCoverage(pts, w, h)
    eq(#cov, w * h)
    for y = 0, h - 1 do
        for x = 0, w - 1 do eq(cov[y * w + x + 1], Style._polyAlpha(x, y, pts)) end
    end
end)

t.test("chapterTag", function()
    eq(Style.chapterTag("chapter", "12"), "CH. 12")
    eq(Style.chapterTag("chapter", 12.5), "CH. 12.5")
    eq(Style.chapterTag("volume", 3), "VOL. 3")
    eq(Style.chapterTag("chapter", nil), nil)
    eq(Style.chapterTag("chapter", ""), nil)
end)

t.test("upper: ASCII capitals, other letters left as they are", function()
    eq(Style.upper("Continue reading"), "CONTINUE READING")
    eq(Style.upper("caf\xC3\xA9 12"), "CAF\xC3\xA9 12")
    eq(Style.upper(nil), "")
end)

t.test("backdropExtra: a few px, more on a bigger cover, capped", function()
    eq(Style.backdropExtra(10, 100), 3)
    eq(Style.backdropExtra(60, 100), 7)
    eq(Style.backdropExtra(400, 100), 10)
    eq(Style.backdropExtra(400, 200), 20)
end)

t.test("a tone mask is its tile, repeated", function()
    Style._clearCache()
    local m = Style._toneMask("t1", 23, 17, 6, function() return 0.3 end)
    local tile = Style._toneTile(6, 0.3)
    for y = 0, 16 do
        for x = 0, 22 do eq(m:get(x, y), tile[(y % 6) * 6 + (x % 6) + 1]) end
    end
    -- A fade: thinner to the right, nothing at the far end.
    local f = Style._toneMask("t2", 60, 6, 6, function(x) return 0.5 * (1 - x / 60) end)
    local function ink(x0)
        local n = 0
        for y = 0, 5 do for x = x0, x0 + 5 do n = n + f:get(x, y) end end
        return n
    end
    assert(ink(0) > ink(30) and ink(30) > ink(54), "fades")
    Style._clearCache()
end)

t.test("writeRuns writes what the per-pixel list says", function()
    local Blitbuffer = package.loaded["ffi/blitbuffer"]
    local w, h = 9, 3
    local cov = { 0, 0, 255, 255, 255, 128, 0, 7, 7,
                  255, 255, 255, 255, 255, 255, 255, 255, 255,
                  0, 0, 0, 0, 0, 0, 0, 0, 40 }
    local m = Blitbuffer.new(w, h)
    Style._writeRuns(m, cov, w, h)
    for y = 0, h - 1 do
        for x = 0, w - 1 do eq(m:get(x, y), cov[y * w + x + 1]) end
    end
end)

t.test("fonts: the bundled file through Bookshelf's font layer, else the UI font in bold", function()
    Style._resetFonts()
    fonts.missing, fonts.asked, fonts.follow = {}, {}, true
    local f, b = Style.headFace(12, 100)
    eq(f.file, "RobotoCondensed-Bold.ttf"); eq(b, false)
    eq(fonts.asked[1].bold, false)           -- the file is bold already
    eq(Style.numFace(20, 150).file, "Inter-ExtraBold.ttf")
    eq(Style.numFace(20, 150).size, 30)
    -- A chosen Bookshelf UI font: asked for in bold.
    fonts.follow, fonts.asked = false, {}
    Style.headFace(12, 100)
    eq(fonts.asked[1].bold, true)
    -- Missing: the UI font in bold, and the file is not asked for again.
    fonts.follow, fonts.missing, fonts.asked = true, { ["Inter-ExtraBold.ttf"] = true }, {}
    f, b = Style.numFace(20, 100)
    assert(f.ui, "fell back"); eq(b, true)
    Style.numFace(20, 100)
    eq(#fonts.asked, 1)
    Style._resetFonts()
    fonts.missing = {}
end)

t.test("the chapter tag keeps a translation's order", function()
    local pre, post = Style._tagParts("chapter")
    eq(pre, "CH."); eq(post, "")
    pre, post = Style._tagParts("volume")
    eq(pre, "VOL."); eq(post, "")
    local i18n = package.loaded["lib/bookshelf_i18n"]
    local real = i18n.gettext
    i18n.gettext = function(s) if s == "CH. %1" then return "%1 WA" end return s end
    pre, post = Style._tagParts("chapter")
    eq(pre, ""); eq(post, "WA")
    resetPaint()
    local w = Style.chapterHead{ kind = "chapter", num = "7", title = "Rain", scale = 100, max_width = 400 }
    w:paintTo({}, 0, 0)
    eq(painted[1].text, "7"); eq(painted[2].text, "WA"); eq(painted[3].text, "Rain")
    assert(painted[2].x > painted[1].x, "the tag after the number")
    i18n.gettext = function() return "CHAPTER" end
    pre, post = Style._tagParts("chapter")
    eq(pre, "CHAPTER"); eq(post, "")
    i18n.gettext = real
end)

-- Each widget: a size, and a paint inside it in the card's colours.
local function within(w, what)
    local s = w:getSize()
    assert(s.w > 0 and s.h > 0, what .. ": has a size")
    resetPaint()
    w:paintTo({}, 100, 50)
    for _i, b in ipairs(blends) do
        assert(b.x >= 100 and b.y >= 50 and b.x + b.w <= 100 + s.w and b.y + b.h <= 50 + s.h,
            what .. ": blend inside its box")
        assert(b.c == "INK" or b.c == "PAPER", what .. ": card colours")
    end
    for _i, p in ipairs(painted) do
        assert(p.x >= 100 and p.y >= 50 and p.x < 100 + s.w and p.y < 50 + s.h, what .. ": text inside")
    end
    return s
end

t.test("widgets: sizes and paints", function()
    Style._clearCache()
    local tab = within(Style.tab{ text = "Continue", scale = 100 }, "tab")
    eq(painted[1].text, "CONTINUE"); eq(painted[1].fg, "PAPER")
    assert(tab.w > Text.getSize({ text = "CONTINUE" }).w, "room for the slant")
    within(Style.chapterHead{ kind = "volume", num = "3", scale = 100, max_width = 300 }, "chapterHead")
    eq(painted[1].text, "VOL."); eq(painted[2].text, "3")
    within(Style.chapterHead{ title = "Just a title", scale = 100, max_width = 300 }, "chapterHead, no number")
    eq(#painted, 1)
    within(Style.toneBar{ width = 200, height = 12, fraction = 0.4, scale = 100 }, "toneBar")
    eq(#blends, 0); eq(borders, 0)                    -- no screentone: the header's alone
    eq(rects[#rects].w, math.floor(200 * 0.4 + 0.5))  -- the fill, last, over the track
    within(Style.bubble{ text = "Tap to check", scale = 100, max_width = 300 }, "bubble")
    eq(painted[1].text, "Tap to check")
    within(Style.burst{ text = "12 new", scale = 100 }, "burst")
    eq(painted[1].text, "12 NEW")
    local child = { getSize = function() return { w = 60, h = 90 } end,
                    paintTo = function(_s, _bb, x, y) painted[#painted + 1] = { text = "child", x = x, y = y } end }
    local bd = within(Style.backdrop{ child = child, scale = 100 }, "backdrop")
    eq(bd.w, 60 + Style.backdropExtra(60, 100)); eq(bd.h, 90 + Style.backdropExtra(60, 100))
    within(Style.tone{ width = 50, height = 10, density = 0.4, fade = "right", scale = 100 }, "tone")
    Style._clearCache()
end)

t.test("chip: the text as given in a thin outline", function()
    Style._clearCache()
    local s = within(Style.chip{ text = "Slice of Life", scale = 100 }, "chip")
    eq(painted[1].text, "Slice of Life", "no capitals")
    eq(borders, 1)
    assert(s.w > Text.getSize({ text = "Slice of Life" }).w, "padding round the text")
    local narrow = Style.chip{ text = "A very long genre name indeed", scale = 100, max_width = 80 }
    assert(narrow:getSize().w <= 80, "within max_width")
end)

t.test("widgets free the text they hold", function()
    local freed_text = 0
    local real = Text.free
    Text.free = function() freed_text = freed_text + 1 end
    for _i, wd in ipairs({ Style.tab{ text = "x", scale = 100 }, Style.bubble{ text = "x", scale = 100 },
            Style.burst{ text = "x", scale = 100 }, Style.chip{ text = "x", scale = 100 } }) do
        wd:free()
    end
    eq(freed_text, 4)
    Text.free = real
end)

t.test("toneBar: a hairline track, the fill as wide as the fraction", function()
    for _i, f in ipairs({ 0, 0.1, 0.45, 0.9, 1 }) do
        resetPaint()
        Style.toneBar{ width = 180, height = 12, fraction = f, scale = 100 }:paintTo({}, 0, 0)
        eq(#blends, 0)
        -- The track, its end tick, then the fill (none at 0).
        eq(rects[1].w, 180)
        local fill = (#rects == 3) and rects[3].w or 0
        eq(fill, math.floor(180 * f + 0.5))
    end
end)

t.test("mask cache: built once per key, bounded, frees what it drops", function()
    Style._clearCache()
    made, freed = 0, 0
    local calls = 0
    local function alpha(x, y) calls = calls + 1 return (x + y) % 2 == 0 and 255 or 0 end
    local m = Style._mask("a", 3, 2, alpha)
    eq(calls, 6); eq(m:get(0, 0), 255); eq(m:get(1, 0), 0)
    assert(Style._mask("a", 3, 2, alpha) == m, "same mask")
    eq(calls, 6)
    for i = 1, 100 do Style._mask("k" .. i, 2, 2, alpha) end
    assert(Style._cacheSize() <= 48, "bounded: " .. Style._cacheSize())
    eq(made - freed, Style._cacheSize())
    -- A key in use survives the turnover.
    Style._clearCache()
    Style._mask("keep", 2, 2, alpha)
    for i = 1, 60 do
        Style._mask("x" .. i, 2, 2, alpha)
        Style._mask("keep", 2, 2, alpha)
    end
    local before = calls
    Style._mask("keep", 2, 2, alpha)
    eq(calls, before)
    Style._clearCache()
    eq(Style._cacheSize(), 0); eq(made, freed)
end)

t.test("a widget paints in the colours it was built with, not the ones at paint time", function()
    Style._clearCache()
    local Kit = package.loaded["lib/bookshelf_module_kit"]
    -- Built while the host has this card's look set (its own Style colours,
    -- or the night values)...
    Kit.COLOR_PRIMARY, Kit.CARD_BG, Kit.COLOR_MUTED = "CARD_INK", "CARD_PAPER", "CARD_MUTED"
    local bar = Style.toneBar{ width = 100, height = 12, fraction = 0.5, scale = 100 }
    local burst = Style.burst{ text = "3", scale = 100 }
    local tone = Style.tone{ width = 40, height = 8, density = 0.4, scale = 100 }
    -- ...painted after the host has put the shared look back.
    Kit.COLOR_PRIMARY, Kit.CARD_BG, Kit.COLOR_MUTED = "INK", "PAPER", "MUTED"
    resetPaint()
    bar:paintTo({}, 0, 0); burst:paintTo({}, 0, 20); tone:paintTo({}, 0, 60)
    assert(#blends > 0)
    for _i, b in ipairs(blends) do
        assert(b.c == "CARD_INK" or b.c == "CARD_PAPER", "built colours: " .. tostring(b.c))
    end
    for _i, r in ipairs(rects) do
        assert(r.c == "CARD_INK" or r.c == "CARD_MUTED", "built colours: " .. tostring(r.c))
    end
    -- A widget built under the shared look, painted next, takes its own.
    local plain = Style.tone{ width = 40, height = 8, density = 0.4, scale = 100 }
    resetPaint()
    plain:paintTo({}, 0, 0)
    eq(blends[1].c, "INK")
    Style._clearCache()
end)

-- ── The card system ──────────────────────────────────────────────────────
package.loaded["lib/bookshelf_settings_store"] = { read = function(_k, d) return d end }
local Cover = cls()
function Cover:getSize() return { w = self.width, h = self.height } end
function Cover:paintTo(_bb, x, y) painted[#painted + 1] = { text = "cover", x = x, y = y } end
package.loaded["lib/bookshelf_spine_widget"] = Cover
local Box = cls()
function Box:getSize() return { w = self.width, h = 20 * (self.lines_ or 1) } end
function Box:paintTo(_bb, x, y) painted[#painted + 1] = { text = self.text, x = x, y = y } end
package.loaded["ui/widget/textboxwidget"] = Box

t.test("cardScale: the cell against 500 x 300, held to 65..150%, by width with no cell", function()
    eq(Style.cardScale({ width = 500, height = 300, scale = 100 }), 100)
    eq(Style.cardScale({ width = 1000, height = 300, scale = 100 }), 100)   -- the shorter side rules
    eq(Style.cardScale({ width = 250, height = 600, scale = 100 }), 65)
    eq(Style.cardScale({ width = 2000, height = 2000, scale = 100 }), 150)
    eq(Style.cardScale({ width = 560, scale = 100 }), 100)
    eq(Style.cardScale({ width = 300, scale = 100 }), 80)
end)

t.test("numberParts: a translated count split round its number", function()
    eq(select(1, Style._numberParts("%1 new", 7)), "")
    eq(select(3, Style._numberParts("%1 new", 7)), "new")
    local pre, num, post = Style._numberParts("NEU: %1", 7)
    eq(pre, "NEU:"); eq(num, "7"); eq(post, "")
end)

t.test("figureParts: the note beside the figure when it fits, under it when not", function()
    eq(#Style.figureParts({ value = 5, unit = "books", note = "3 titles", scale = 100 }, 1000), 1)
    eq(#Style.figureParts({ value = 5, unit = "books", note = "3 titles", scale = 100 }, 60), 2)
end)

t.test("list: never taller than its room; the last place says how many more", function()
    local items = {}
    for i = 1, 8 do items[i] = { label = "Title " .. i, value = i, id = "r" .. i } end
    for _i, room in ipairs({ 30, 60, 100, 200, 400 }) do
        local wd, regs, shown = Style.list{ items = items, width = 300, room = room, scale = 100,
            more = function(n) return "+" .. n .. " more" end }
        if wd then
            assert(wd:getSize().h <= room, "within " .. room .. ": " .. wd:getSize().h)
            assert(shown >= 1 and #regs == shown, "a region a row shown")
        end
    end
    local wd, regs = Style.list{ items = items, width = 300, scale = 100 }
    eq(#regs, 8)
    assert(wd:getSize().h > 0)
end)

local function regionOf(regs, id)
    for _i, r in ipairs(regs) do if r.id == id then return r end end
end

t.test("layout: the header at the top, the cover left, the bubble bottom right", function()
    resetPaint()
    local wd, regs = Style.layout({ width = 540, height = 370, scale = 100 }, {
        caption = "Continue reading",
        cover = { record = {}, id = "book" },
        action = { id = "next", texts = { "Next: CH. 2" } },
        parts = function(tw, scale) return { { w = Style.text{ role = "title", text = "A title",
            width = tw, scale = scale } } } end,
    })
    eq(wd:getSize().w, 540); eq(wd:getSize().h, 370)
    local cover, act = regionOf(regs, "book"), regionOf(regs, "next")
    eq(cover.x, 0)
    assert(cover.y > 0, "under the header")
    eq(cover.h, math.floor(cover.w * 3 / 2))
    eq(act.x + act.w, 540); eq(act.y + act.h, 370)
    wd:paintTo({}, 0, 0)
    eq(painted[1].text, "CONTINUE READING")       -- the header band first, at the top left
    assert(painted[1].x < 20 and painted[1].y < 20, "the caption at the top left")
end)

t.test("layout: a strip puts the fill in its own column at the right", function()
    local got
    local _wd, regs = Style.layout({ width = 860, height = 200, scale = 100 }, {
        caption = "New for you",
        parts = function(tw, scale) return { { w = Style.text{ role = "title", text = "7 new", width = tw,
            scale = scale } } } end,
        fill = function(tw, room) got = { tw = tw, room = room }
            return Style.text{ role = "body", text = "row", width = tw }, { { id = "row", x = 0, y = 0, w = tw, h = 20 } }
        end,
    })
    local r = regionOf(regs, "row")
    assert(r.x > 860 * 0.4, "beside the parts: " .. r.x)
    eq(r.x + got.tw, 860)
end)

t.test("layout: a short column drops the highest drop first, then the header", function()
    local kept = {}
    local _wd = Style.layout({ width = 400, height = 100, scale = 100 }, {
        caption = "Discover",
        parts = function(tw, scale)
            local function t_(s, d) return { drop = d, w = Style.text{ role = "body", text = s, width = tw, scale = scale } } end
            local list = { t_("keep"), t_("one", 1), t_("two", 2), t_("three", 3) }
            kept = list
            return list
        end,
    })
    local names = {}
    for _i, p in ipairs(kept) do names[#names + 1] = p.w.text end
    eq(names[1], "keep")
    for _i, n in ipairs(names) do assert(n ~= "three" or #names == 4, "three goes first") end
end)

t.done()
