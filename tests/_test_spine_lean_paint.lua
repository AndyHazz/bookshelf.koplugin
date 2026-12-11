-- tests/_test_spine_lean_paint.lua
-- Untidy shelf > Leaning books, on screen: a spine slot the plan leans draws
-- its upright render tipped over (lib/bookshelf_lean), cached under a key of
-- its own; a lifted or opening book stands upright; the tap area stays the
-- book's own slot; the leaning book paints after the books beside it (and a
-- lifted book it rests on after it); the recess shadow follows the book as
-- it leans; and the selection repaint and the opening tilt reach as far as
-- the leaned book does.
--
-- Driven through the real SpineShelf (slots, rowWidget, the recess) over the
-- headless fixture the binding and flat-stack suites use. The rotation
-- itself is lib/bookshelf_lean's (tests/_test_lean.lua); here Lean.render is
-- a stand-in that records its calls and hands back a marked sprite.
--
-- Usage (from plugin root): lua tests/_test_spine_lean_paint.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
package.loaded["lib/bookshelf_book_facts_db"] = package.loaded["lib/bookshelf_book_facts_db"] or {
    get = function() return nil end, put = function() end, drop = function() end,
    flush = function() end, migrateFrom = function() return 0 end }
for _, n in ipairs({ "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
                     "ui/widget/overlapgroup", "ui/widget/verticalgroup",
                     "ui/widget/verticalspan" }) do
    package.loaded[n] = package.loaded[n] or F.Widget
end
local SS = require("lib/bookshelf_spine_shelf")
local Lean = require("lib/bookshelf_lean")
local Shelf = F.configure(SS)
local Screen = require("device").screen
local BBm = package.loaded["ffi/blitbuffer"]

-- Surfaces that record alpha blits too, each blit numbered across all of
-- them (n), so the order of blits onto different buffers can be told.
local seq = 0
local function surface(w, h)
    local bb = F.surface(w, h)
    function bb:alphablitFrom(src, x, y, sx, sy, rw, rh)
        seq = seq + 1
        self.blits[#self.blits + 1] = { src = src, x = x, y = y, sx = sx, sy = sy, w = rw, h = rh,
                                        alpha = true, n = seq }
    end
    -- The opening tilt's lighting, not looked at here.
    function bb:lightenRect() end
    function bb:darkenRect() end
    function bb:dimRect() end
    local blit = bb.blitFrom
    function bb:blitFrom(src, x, y, sx, sy, rw, rh)
        blit(self, src, x, y, sx, sy, rw, rh)
        seq = seq + 1
        local b = self.blits[#self.blits]
        b.sx, b.sy, b.n = sx, sy, seq
    end
    return bb
end
local real_new = BBm.new
BBm.new = function(w, h) return surface(w, h) end

-- Lean.render's stand-in: a sprite reaching one px left and above the
-- slot's book and a few px out past its lean side, as a real lean does.
local renders = {}
local function standIn(src, w, h, deg)
    local sp = surface(w + 7, h + 1)
    sp.sprite = deg
    renders[#renders + 1] = { src = src, w = w, h = h, deg = deg }
    local ox = (deg > 0) and -1 or -6
    return sp, ox, src:getHeight() - h - 1
end
Lean.render = standIn

local function slotFor(fp, deg, o)
    o = o or {}
    local e = { w = o.w or 30, h = o.h or 200, look = F.look, binding = "hardcover",
                w_dp = 30, ref_w_dp = 22, label = fp }
    local s = SS._SpineBookSlot:new{ entry = e, book = { filepath = fp }, width = e.w,
                                     height = o.stand or 250 }
    if deg then s.lean = { deg = deg } end
    return s
end
local function sprites(bb)
    local out = {}
    for _i, b in ipairs(bb.blits) do
        if type(b.src) == "table" and b.src.sprite then out[#out + 1] = b end
    end
    return out
end
local function seeThrough(on, fn)
    local had = SS.has_wallpaper
    SS.has_wallpaper = on
    local ok, err = pcall(fn)
    SS.has_wallpaper = had
    if not ok then error(err, 0) end
end

-- ── The render cache ───────────────────────────────────────────────────────

t.test("the leaned render is cached under a key of its own", function()
    renders = {}
    local s = slotFor("/k1", 1.5)
    local _up, ukey = s:_cachedRender(false)
    local img, key = s:_leanedRender(false, 1.5)
    assert(img and key, "no leaned render")
    assert(key ~= ukey, "the leaned and upright renders share a key")
    eq(key:sub(1, #ukey), ukey, "the leaned key starts from the upright one, so the book's changes reach it")
    eq(#renders, 1)
    local again, key2 = s:_leanedRender(false, 1.5)
    assert(again == img, "a repaint is not served from the cache")
    eq(key2, key)
    eq(#renders, 1, "the rotation runs once")
    local _o, other = s:_leanedRender(false, -1.5)
    assert(other ~= key, "another angle is another render")
    -- A refresh of the book's record drops its leaned renders with the rest.
    SS.invalidateRender("/k1")
    s:_leanedRender(false, 1.5)
    eq(#renders, 3, "invalidateRender kept a leaned render")
end)

t.test("over a plain page the leaned render carries the slot's ground", function()
    seeThrough(false, function()
        renders = {}
        -- A book shorter than its slot (the sprite starts inside it), and one
        -- as tall (its far corner pokes a px above the slot).
        for _i, case in ipairs({ { fp = "/g1", h = 200, dy = 0 }, { fp = "/g3", h = 250, dy = -1 } }) do
            local s = slotFor(case.fp, 1.5, { h = case.h })
            local img, key = s:_leanedRender(false, 1.5)
            local rec = F.upvalue(SS._SpineBookSlot._leanedRender, "_render_after")[key]
            -- The union of the slot and the sprite: it starts where the
            -- sprite does (a px left) and reaches past the slot on its lean.
            eq(rec.dx, -1); eq(rec.dy, case.dy)
            eq(img:getWidth(), 30 + 6 + 1)
            eq(img:getHeight(), 250 - case.dy)
            -- Page white over exactly the slot, as above a short spine.
            eq(#img.rects, 1)
            local r = img.rects[1]
            eq(r.x, 1); eq(r.y, -case.dy); eq(r.w, 30); eq(r.h, 250)
            -- The book over it in the slot; out of it the book's own pixels,
            -- copied (an alpha blit there would keep the see-through and lose
            -- the book).
            local inside, outside = 0, 0
            for _j, b in ipairs(img.blits) do
                local in_slot = b.x >= 1 and b.y >= -case.dy and b.x + b.w <= 31
                                and b.y + b.h <= 250 - case.dy
                if in_slot then
                    eq(b.alpha, true, "the book over the slot's ground is alpha blitted")
                    inside = inside + b.w * b.h
                else
                    eq(b.alpha, nil, "the book outside the slot is copied")
                    outside = outside + b.w * b.h
                end
            end
            eq(inside + outside, (30 + 7) * (case.h + 1), "the whole sprite, once")
            assert(outside > 0 and inside > 0)
        end
    end)
    seeThrough(true, function()
        local s = slotFor("/g2", 1.5)
        local img = s:_leanedRender(false, 1.5)
        eq(img.sprite, 1.5, "see-through: the sprite as it is")
        eq(#img.rects, 0)
    end)
end)

-- ── Painting ───────────────────────────────────────────────────────────────

t.test("a leaning book paints leaning; lifted or opening, upright", function()
    seeThrough(true, function()
        renders = {}
        local s = slotFor("/p1", 1.5)
        eq(s:_leaning(), 1.5)
        local bb = surface(800, 400)
        s:paintTo(bb, 100, 50)
        local sp = sprites(bb)
        eq(#sp, 1, "the leaned book")
        eq(sp[1].x, 99); eq(sp[1].y, 50 + 250 - 200 - 1)
        -- Lifted: upright, the upright render at the slot.
        s.is_selected = true
        eq(s:_leaning(), nil)
        bb = surface(800, 400)
        s:paintTo(bb, 100, 50)
        eq(#sprites(bb), 0, "a lifted book still leans")
        local up = s:_cachedRender(false)
        local hit = false
        for _i, b in ipairs(bb.blits) do
            if b.src == up and b.x == 100 and b.y == 50 and b.w == 30 and b.h == 250 then hit = true end
        end
        assert(hit, "the lifted book is not its upright render")
        s.is_selected = false
        -- Tipping off the shelf: upright too.
        s._tilt = true
        eq(s:_leaning(), nil, "an opening book still leans")
        s._tilt = nil
        -- No lean: upright, and nothing rotated.
        renders = {}
        local u = slotFor("/p2")
        eq(u:_leaning(), nil)
        bb = surface(800, 400)
        u:paintTo(bb, 0, 0)
        eq(#renders, 0)
        eq(#sprites(bb), 0)
    end)
end)

t.test("its tap area stays its own slot; its refresh reaches the lean", function()
    seeThrough(true, function()
        local s = slotFor("/d1", 2.0, { h = 240 })
        s:paintTo(surface(800, 400), 100, 50)
        eq(s.dimen.x, 100); eq(s.dimen.y, 50)
        eq(s.dimen.w, 30); eq(s.dimen.h, 250)
        eq(s.ges_events.Tap[1].range, s.dimen, "the tap range is the slot")
        local r = s:refreshRect()
        local reach = math.ceil(240 * math.sin(math.rad(2.0)))
        assert(r.x <= 100 and r.y <= 50, "the refresh starts inside the slot")
        assert(r.x + r.w >= 100 + 30 + reach, "the refresh stops short of the leaned top")
        assert(r.y + r.h >= 50 + 250, "the refresh stops short of the plank")
        -- Sideways it takes in the side shadow's reach either way, no more.
        local side = SS.recessSideReach()
        assert(side > 0, "no side shadow reach")
        assert(r.w <= 30 + reach + 4 + 2 * side, "the refresh reaches far past the lean")
        local l = slotFor("/d2", -2.0, { h = 240 })
        l:paintTo(surface(800, 400), 100, 50)
        r = l:refreshRect()
        assert(r.x <= 100 - reach, "a left lean's refresh stops short of its top")
        assert(r.x + r.w >= 130)
        -- Upright, the slot itself.
        local u = slotFor("/d3")
        u:paintTo(surface(800, 400), 10, 10)
        eq(u:refreshRect(), u.dimen)
    end)
end)

-- ── In the row ─────────────────────────────────────────────────────────────

local function book(name) return { filepath = "/" .. name, title = name, pages = 300 } end
local function leanPlan(wishes, lean)
    local real, real_end = Lean.pick, Lean.pickEnd
    Lean.pick = function(fp) return wishes[fp] end
    -- Only the books named lean, wherever they stand (no run end's chance).
    Lean.pickEnd = function() return nil end
    SS.dropPlanCache()
    local items = {}
    for i = 1, 6 do items[i] = book("r" .. i) end
    local ok, p = pcall(Shelf.plan, items, { content_w = 4000, row_h = 300, n_rows = 2, gap = 0,
                                             group_gap = 12, face_out = "none", lean = lean })
    Lean.pick, Lean.pickEnd = real, real_end
    if not ok then error(p, 0) end
    return p
end
local function rowFor(p, o)
    local opts = { plan = p, row = p.rows[1], width = 4000, height = 300, gap = 0, callbacks = {} }
    for k, v in pairs(o or {}) do opts[k] = v end
    return SS.rowWidget(opts)
end
local function parts(row)
    local out = { kids = {} }
    for i, w in ipairs(row) do
        out.kids[i] = w
        if w.is_lean_layer then out.layer, out.layer_at = w, i end
        if w[1] and rawget(w[1], "width") and not w.paintTo then out.group, out.group_at = w, i end
        if w.paintTo and not out.recess and i == 2 and not w.is_lean_layer then out.recess = w end
    end
    return out
end
-- paintBooks(row, bb): the row's books in order, as its group would, and
-- then the rest of the row after the group (the lean layer).
local function paintBooks(row, bb)
    local pr = parts(row)
    local x = 0
    for _i, w in ipairs(pr.group) do
        if w.paintTo then
            w:paintTo(bb, x, 0)
            x = x + w.width
        else
            x = x + (w.width or 0)
        end
    end
    for i = (pr.group_at or 0) + 1, #pr.kids do
        local w = pr.kids[i]
        if w.paintTo and not rawget(w, "spans") then w:paintTo(bb, 0, 0) end
    end
end
local function at(row, fp) return row._slots_by_fp[fp] end
local function blitOf(bb, src)
    for i, b in ipairs(bb.blits) do if b.src == src then return i end end
end

t.test("a leaning book paints after its support; a lifted support after it", function()
    seeThrough(true, function()
        local p = leanPlan({ ["/r2"] = 1.5 }, true)
        local row = rowFor(p)
        local pr = parts(row)
        assert(pr.layer, "the row has no lean layer")
        eq(pr.layer_at, pr.group_at + 1, "the lean layer paints right after the books")
        local leaner, support = at(row, "/r2"), at(row, "/r3")
        eq(leaner.lean.deg, p.entries[2].lean.deg)
        assert(leaner.lean_layer == pr.layer, "the leaning book paints with another layer")
        eq(support.leaned_on, true, "the support does not know a book rests on it")
        local bb = surface(4000, 300)
        paintBooks(row, bb)
        local sp = sprites(bb)
        eq(#sp, 1)
        local up_support = support:_cachedRender(false)
        local i_sup, i_lean = blitOf(bb, up_support), blitOf(bb, sp[1].src)
        assert(i_sup and i_lean and i_lean > i_sup, "the support painted over the leaning book")
        eq(leaner.dimen.x, sp[1].x + 1, "deferred, it still paints where its slot is")
        -- The support lifted: it stands in front of the book leaning on it.
        support.is_selected = true
        bb = surface(4000, 300)
        paintBooks(row, bb)
        local lifted = support:_cachedRender(false)
        i_sup, i_lean = blitOf(bb, lifted), blitOf(bb, sprites(bb)[1].src)
        assert(i_sup and i_lean and i_sup > i_lean, "the leaning book painted over its lifted support")
        support.is_selected = false
        -- Nothing left queued between paints.
        eq(#pr.layer.queue, 0)
        -- A paint that never reached the layer (one book painted into a page
        -- turn's scratch) leaves its entry behind: the row's next paint must
        -- not paint that book again, least of all into the scratch buffer.
        -- Painted alone like that (the build ahead warming the page's books),
        -- its leaned render is made all the same, for the row's paint to find.
        SS.invalidateRender("/r2")
        renders = {}
        local scratch = surface(4000, 300)
        leaner:paintTo(scratch, leaner.dimen.x, 0)
        eq(#pr.layer.queue, 1)
        eq(#renders, 1, "painted alone, the leaning book left its render unmade")
        bb = surface(4000, 300)
        paintBooks(row, bb)
        eq(#renders, 1, "the row's paint made the leaned render again")
        eq(#sprites(bb), 1, "the leaning book painted twice")
        eq(#sprites(scratch), 0, "a stale entry painted into a buffer gone since")
        eq(#pr.layer.queue, 0)
    end)
end)

t.test("the lean is read when the row is built", function()
    seeThrough(true, function()
        local p = leanPlan({ ["/r2"] = 1.5 }, true)
        local row = rowFor(p)
        local e = p.entries[2]
        assert(e.lean, "the plan did not lean the book")
        local deg = e.lean.deg
        assert(deg > 0, "the plan leaned it the wrong way")
        e.lean = false
        eq(at(row, "/r2"):_leaning(), deg, "the slot read the entry at paint time")
        -- Off: no lean anywhere, and no layer.
        local off = rowFor(leanPlan({ ["/r2"] = 1.5 }, false))
        eq(parts(off).layer, nil)
        for _fp, s in pairs(off._slots_by_fp) do eq(s:_leaning(), nil) end
    end)
end)

t.test("the recess shadow follows the leaned book, and stands up with it", function()
    seeThrough(true, function()
        local p = leanPlan({ ["/r2"] = 1.5 }, true)
        local row = rowFor(p)
        local recess = parts(row).recess
        assert(recess, "no recess")
        local real = SS.paintShadowAssets
        local seen
        SS.paintShadowAssets = function(_bb, _x, _y, cols) seen = cols; return true end
        local ok, err = pcall(function()
            recess:paintTo(surface(4000, 300), 0, 0)
            local col
            for _i, c in ipairs(seen) do if c.fp == "/r2" then col = c end end
            assert(col, "no column for the leaning book")
            local e = p.entries[2]
            local stand = col.slot.height
            local want = Lean.shape(col.x, e.w, math.min(e.h, stand), e.lean.deg)
            assert(col.lean, "the column stands upright")
            eq(col.lean.dir, want.dir); eq(col.lean.shear, want.shear)
            eq(col.lean.near_h, want.near_h); eq(col.lean.far_h, want.far_h)
            eq(#col.lean.halo, #want.halo)
            for k, r in ipairs(want.halo) do
                eq(col.lean.halo[k].x, r.x); eq(col.lean.halo[k].w, r.w); eq(col.lean.halo[k].h, r.h)
            end
            eq(col.x, at(row, "/r2").dimen.x or col.x, "the column is where the slot is")
            -- Lifted, the book stands upright, and so does its shadow.
            col.slot.is_selected = true
            recess:paintTo(surface(4000, 300), 0, 0)
            eq(col.lean, nil, "a lifted book's shadow still leans")
            col.slot.is_selected = false
            for _i, c in ipairs(seen) do
                if c.fp and c.fp ~= "/r2" then eq(c.lean, nil, "an upright book's column leans") end
            end
            -- Over a plain page its halo would show only past its slot (the
            -- slot's page white covers the rest, as every book's): none, the
            -- slant kept for its side wedges.
            seeThrough(false, function() recess:paintTo(surface(4000, 300), 0, 0) end)
            assert(col.lean, "over a plain page the shadow stands upright")
            eq(col.lean.dir, want.dir); eq(col.lean.shear, want.shear)
            eq(col.lean.near_h, want.near_h); eq(col.lean.far_h, want.far_h)
            eq(#col.lean.halo, 0, "over a plain page a leaning book's halo shows past its slot")
            recess:paintTo(surface(4000, 300), 0, 0)
            eq(#col.lean.halo, #want.halo, "over a wallpaper the halo stays off")
        end)
        SS.paintShadowAssets = real
        if not ok then error(err, 0) end
    end)
end)

t.test("the banded shadow shades the sliver a lean uncovers", function()
    seeThrough(true, function()
        local real_a = SS.paintShadowAssets
        local had_wp = package.loaded["lib/bookshelf_wallpaper"]
        local shades = {}
        -- Before the row is built: its recess takes the module then.
        package.loaded["lib/bookshelf_wallpaper"] = { shadeRect = function(_, x, y, w, h)
            shades[#shades + 1] = { x = x, y = y, w = w, h = h }
            return true
        end }
        SS.paintShadowAssets = function() return false end
        local ok, err = pcall(function()
            local p = leanPlan({ ["/r2"] = 2.0 }, true)
            local row = rowFor(p)
            local recess = parts(row).recess
            local leaner = at(row, "/r2")
            local x0 = 0
            for _i, w in ipairs(parts(row).group) do
                if w == leaner then break end
                x0 = x0 + (w.width or 0)
            end
            local function shaded(px, py)
                for _i, s in ipairs(shades) do
                    if px >= s.x and px < s.x + s.w and py >= s.y and py < s.y + s.h then return true end
                end
                return false
            end
            recess:paintTo(surface(4000, 300), 0, 0)
            local low = leaner.height - 4
            assert(shaded(x0, low), "the far side's sliver is left bright")
            leaner.is_selected = true
            shades = {}
            recess:paintTo(surface(4000, 300), 0, 0)
            -- Lifted, it stands in the middle of its room, its column too.
            local dx = leaner:_standDx()
            assert(dx > 0, "the lifted book did not move into its room")
            assert(not shaded(x0 + dx + 1, low), "an upright book's own column is shaded under it")
            leaner.is_selected = false
        end)
        SS.paintShadowAssets = real_a
        package.loaded["lib/bookshelf_wallpaper"] = had_wp
        if not ok then error(err, 0) end
    end)
end)

t.test("the banded shadow's wedges in a narrow gap stay in it, side by side", function()
    -- A resting lean's room is a few px: its gap's two wedges are 3 px each
    -- here, fewer than the wedge's slices. Each stays in its own half: none
    -- runs on into the other or into the support beside the gap.
    seeThrough(true, function()
        local real_a = SS.paintShadowAssets
        local had_wp = package.loaded["lib/bookshelf_wallpaper"]
        local shades = {}
        package.loaded["lib/bookshelf_wallpaper"] = { shadeRect = function(_, x, y, w, h)
            shades[#shades + 1] = { x = x, y = y, w = w, h = h }
            return true
        end }
        SS.paintShadowAssets = function() return false end
        local ok, err = pcall(function()
            local p = leanPlan({ ["/r2"] = 1.5 }, true)
            local room = p.entries[3].gap_before
            eq(math.floor(room / 2), 3, "not the 3 px wedges this test means")
            assert(SS.recessSideReach() >= 3)
            local row = rowFor(p)
            local leaner = at(row, "/r2")
            local x0 = 0
            for _i, w in ipairs(parts(row).group) do
                if w == leaner then break end
                x0 = x0 + (w.width or 0)
            end
            local gx = x0 + leaner.width
            parts(row).recess:paintTo(surface(4000, 300), 0, 0)
            local low = leaner.height - 4
            local cover = {}
            for _i, sh in ipairs(shades) do
                if low >= sh.y and low < sh.y + sh.h then
                    for px = sh.x, sh.x + sh.w - 1 do cover[px] = (cover[px] or 0) + 1 end
                end
            end
            for px = gx, gx + room - 1 do
                assert((cover[px] or 0) <= 1, "the gap's wedges overlap at " .. (px - gx) .. " px into it")
            end
            for px = gx + room, gx + room + 30 do
                eq(cover[px], nil, "a wedge runs on past its gap, " .. (px - gx - room) .. " px into the support")
            end
        end)
        SS.paintShadowAssets = real_a
        package.loaded["lib/bookshelf_wallpaper"] = had_wp
        if not ok then error(err, 0) end
    end)
end)

-- ── Reaching the panel ─────────────────────────────────────────────────────

t.test("the selection repaint and a module's lift refresh the lean's reach", function()
    -- A source check: both refresh a slot by refreshRect where it has one.
    local function body(path, from, to)
        local src = F.source(path)
        local a = assert(src:find(from, 1, true), "no " .. from .. " in " .. path)
        local b = src:find(to, a + 1, true) or #src
        return src:sub(a, b)
    end
    local sel = body("lib/bookshelf_widget.lua", "function BookshelfWidget:_repaintSpineSelection",
                     "\nend\n")
    local n = 0
    for _ in sel:gmatch("expand%(slot%.refreshRect and slot:refreshRect%(%) or slot%.dimen%)") do n = n + 1 end
    eq(n, 2, "the selection repaint refreshes a spine by its dimen alone")
    assert(not sel:find("expand(slot.dimen)", 1, true), "a spine refreshed by its dimen alone")
    local rect = body("lib/bookshelf_widget.lua", "function BookshelfWidget:_shelfSlotRect", "\nend\n")
    assert(rect:find("refreshRect", 1, true), "_shelfSlotRect ignores a leaning book's reach")
    local mod = body("lib/bookshelf_module_open.lua", "function M.relift", "\nend\n")
    assert(mod:find("f.slot.refreshRect and f.slot:refreshRect() or f.slot.dimen", 1, true),
           "a module's lift refreshes a spine by its dimen alone")
end)

t.test("tipping off the shelf, a leaning book puts back what its lean covered", function()
    seeThrough(true, function()
        local had_bb = Screen.bb
        local screen = surface(800, 400)
        Screen.bb = screen
        local ok, err = pcall(function()
            local s = slotFor("/o1", 1.5)
            s:paintTo(screen, 100, 50)
            local u = s._under_at
            assert(u and s._under, "nothing kept under the leaned book")
            -- The slot and the sprite (a px left and above, 6 px past it).
            eq(u.x, 99); eq(u.y, 50); eq(u.w, 37); eq(u.h, 250)
            local kept = s._under.blits[1]
            assert(kept.src == screen, "kept from somewhere other than the screen")
            eq(kept.x, 0); eq(kept.y, 0); eq(kept.sx, 99); eq(kept.sy, 50)
            eq(kept.w, 37); eq(kept.h, 250)
            assert(kept.n < sprites(screen)[1].n, "kept after the book painted over it")
            screen.blits = {}
            local x, y, w, h = SS.paintOpeningTilt(s)
            local first = screen.blits[1]
            assert(first.src == s._under, "the tilt does not put back what the lean covered first")
            eq(first.x, 99); eq(first.y, 50); eq(first.w, 37); eq(first.h, 250)
            assert(x <= 99 and x + w >= 136, "the tilt's refresh misses the lean")
            assert(y <= 50 and h >= 250)
            -- Painted upright (lifted), there is nothing to put back.
            s.is_selected = true
            s:paintTo(screen, 100, 50)
            eq(s._under_at, nil)
            s.is_selected = false
            -- A page painted ahead, offscreen, is shown as it is (its kept
            -- pixels): what the tilt puts back comes from that paint.
            local ahead = surface(800, 400)
            s:paintTo(ahead, 100, 50)
            assert(s._under_at, "nothing kept from a page painted ahead")
            assert(s._under.blits[#s._under.blits].src == ahead, "kept from somewhere other than that paint")
            -- The ground the tilt is laid on in the slot: what was kept there
            -- over a wallpaper or plank design; page white over a plain page,
            -- as for any book (the recess kept there was under its white).
            local function tiltGround()
                s:paintTo(screen, 100, 50)
                local made = {}
                local had_new = BBm.new
                BBm.new = function(w, h)
                    local b = surface(w, h)
                    made[#made + 1] = b
                    return b
                end
                local ok_t, err_t = pcall(SS.paintOpeningTilt, s)
                BBm.new = had_new
                s._tilt = nil
                if not ok_t then error(err_t, 0) end
                for _i, b in ipairs(made) do
                    if b.w == s.width and b.h == s.height then return b end
                end
            end
            local c = assert(tiltGround(), "no tilt canvas")
            assert(c.blits[1] and c.blits[1].src == s._under, "the tilt is not laid on what was kept")
            seeThrough(false, function()
                SS.invalidateRender("/o1")
                c = assert(tiltGround(), "no tilt canvas")
                for _i, b in ipairs(c.blits) do
                    assert(b.src ~= s._under, "over a plain page the tilt shows the recess under the slot")
                end
                local r = c.rects[1]
                assert(r and r.x == 0 and r.y == 0 and r.w == s.width and r.h == s.height,
                       "over a plain page the tilt's ground is not page white")
            end)
        end)
        Screen.bb = had_bb
        if not ok then error(err, 0) end
    end)
end)

-- inCdata(bb, fn): fn(v) with v a value that answers as bb does but is no
-- Lua table, as a real blitbuffer (an ffi cdata) is no table: rawget on it
-- throws. A coroutine's metatable is the stand-in's (shared by every
-- coroutine, so put back after).
local function inCdata(bb, fn)
    local co = coroutine.create(function() end)
    local had = debug.getmetatable(co)
    debug.setmetatable(co, { __index = function(_self, k)
        local v = bb[k]
        if type(v) == "function" then return function(_s, ...) return v(bb, ...) end end
        return v
    end })
    local ok, err = pcall(fn, co)
    debug.setmetatable(co, had)
    if not ok then error(err, 0) end
end

t.test("what the lean covers is kept from a real blitbuffer too", function()
    seeThrough(true, function()
        local had_bb = Screen.bb
        local screen = surface(800, 400)
        local ok, err = pcall(inCdata, screen, function(real)
            Screen.bb = real
            local s = slotFor("/cd1", 1.5)
            s:paintTo(real, 100, 50)
            eq(#sprites(screen), 1, "the leaned book did not paint")
            assert(s._under_at and s._under, "nothing kept painting into a real blitbuffer")
            assert(s._under.blits[1].src == real, "kept from somewhere other than the screen")
        end)
        Screen.bb = had_bb
        if not ok then error(err, 0) end
    end)
end)

t.test("a clipped repaint keeps only what it repainted under the lean", function()
    seeThrough(true, function()
        local ClipBB = require("lib/bookshelf_clip_bb")
        local had_bb = Screen.bb
        local screen = surface(800, 400)
        Screen.bb = screen
        local ok, err = pcall(function()
            -- First painted clipped (a rebuilt row under a scoped repaint):
            -- the screen outside the clip may still show a book there, so
            -- nothing is kept and the tilt puts nothing back.
            local s = slotFor("/c1", 1.5)
            s:paintTo(ClipBB.new(screen, { { x = 100, y = 50, w = 10, h = 10 } }), 100, 50)
            eq(s._under_at, nil, "kept from a clipped paint with nothing whole kept before")
            -- Painted whole, then clipped across part of it: that part is
            -- taken again, the rest kept as it was.
            s:paintTo(screen, 100, 50)
            local g = s._under
            eq(#g.blits, 1)
            s:paintTo(ClipBB.new(screen, { { x = 120, y = 0, w = 100, h = 120 } }), 100, 50)
            assert(s._under == g and s._under_at, "a clipped paint threw away what was kept")
            eq(#g.blits, 2)
            local b = g.blits[2]
            assert(b.src == screen)
            eq(b.x, 21); eq(b.y, 0); eq(b.sx, 120); eq(b.sy, 50); eq(b.w, 16); eq(b.h, 70)
        end)
        Screen.bb = had_bb
        if not ok then error(err, 0) end
    end)
end)

-- Lifted and set down, a leaning book is painted by the selection repaint,
-- clipped to its refreshRect and the pad above it, both times: lifted it
-- stands upright (nothing of a lean on screen to keep), set down it leans
-- again, wholly inside that clip. Opened from there, the tilt still has to
-- put back what the lean covers, or the leaned book's overhang stays on the
-- panel beside the tipping book.
t.test("set down after a lift, a leaning book still puts back what its lean covered", function()
    seeThrough(true, function()
        local ClipBB = require("lib/bookshelf_clip_bb")
        local had_bb = Screen.bb
        local screen = surface(800, 400)
        Screen.bb = screen
        local ok, err = pcall(function()
            local s = slotFor("/pd1", 1.5)
            s:paintTo(screen, 100, 50)
            local pad = Screen:scaleBySize(12)
            local function selectionRepaint()
                local r = s:refreshRect()
                s:paintTo(ClipBB.new(screen, { { x = r.x, y = r.y - pad, w = r.w, h = r.h + pad } }), 100, 50)
            end
            s.is_selected = true
            selectionRepaint()
            eq(s._under_at, nil, "lifted, it stands upright: nothing of a lean to put back")
            s.is_selected = false
            selectionRepaint()
            local u = s._under_at
            assert(u and s._under, "set down inside the clip, nothing kept under the leaned book")
            eq(u.x, 99); eq(u.y, 50); eq(u.w, 37); eq(u.h, 250)
            local kept = s._under.blits[#s._under.blits]
            assert(kept.src == screen, "kept from somewhere other than the screen")
            eq(kept.x, 0); eq(kept.y, 0); eq(kept.sx, 99); eq(kept.sy, 50)
            eq(kept.w, 37); eq(kept.h, 250)
            screen.blits = {}
            local x, y, w, h = SS.paintOpeningTilt(s)
            local first = screen.blits[1]
            assert(first and first.src == s._under, "the tilt does not put back what the lean covered")
            eq(first.x, 99); eq(first.y, 50); eq(first.w, 37); eq(first.h, 250)
            assert(x <= 99 and x + w >= 136, "the tilt's refresh misses the leaned book's overhang")
            assert(y <= 50 and h >= 250)
            s._tilt = nil
            -- A clip that covers only part of what the lean covers, with
            -- nothing kept whole before it, still keeps nothing.
            s:free()
            s:paintTo(ClipBB.new(screen, { { x = 100, y = 50, w = 36, h = 250 } }), 100, 50)
            eq(s._under_at, nil, "kept from a clip that missed part of what the lean covers")
        end)
        Screen.bb = had_bb
        if not ok then error(err, 0) end
    end)
end)

-- ── Fix round: refresh reach, cache order, the layer's queue, free ────────

t.test("lifting a leaning book refreshes every recess pixel the lean changes", function()
    -- The real mask painter (lib/bookshelf_shadow_assets) over stand-in
    -- masks, each pixel it lays told apart by which mask and where in it:
    -- the row's recess with the book leaning and with it lifted (upright),
    -- between two shorter books, the one it leans on and the one it leans
    -- away from.
    local had_mupdf = package.loaded["ffi/mupdf"]
    package.loaded["ffi/mupdf"] = { scaleBlitBuffer = function(_src, w, h) return surface(w, h) end }
    local ok, err = pcall(function()
        local SA = dofile("lib/bookshelf_shadow_assets.lua")
        local SW = math.max(1, Screen:scaleBySize(SA.DP.side))
        local a = { up_r = surface(SW, 300), up_l = surface(SW, 300),
                    low_r = surface(SW, 5), low_l = surface(SW, 5),
                    top = surface(48, 6), foot_l = surface(53, 4), foot_r = surface(53, 4),
                    side_w = SW, low = 5, wall = 3, below = 2, above = 2, tile = 48, cap = 5,
                    halo = 6, foot = 4, lip = 1, wedges = {}, n_wedges = 0, lows = {} }
        SA.get = function() return a end
        local ids, n_ids = {}, 0
        local function id(src)
            if not ids[src] then n_ids = n_ids + 1; ids[src] = n_ids end
            return ids[src]
        end
        local stand_h, x, w, h = 300, 130, 30, 250
        local pad = Screen:scaleBySize(12)
        for _i, deg in ipairs({ 2.0, -2.0 }) do
            local gap = math.floor(200 * math.tan(math.rad(math.abs(deg))) + 0.5)
            local lgap, rgap = (deg < 0) and gap or 0, (deg > 0) and gap or 0
            local shape = Lean.shape(x, w, h, deg)
            local function px(lean)
                local cols = { { x = x - lgap - 30, w = 30, h = 200, foot = 0 },
                               { x = x, w = w, h = h, foot = 0, lean = lean and shape or nil },
                               { x = x + w + rgap, w = 30, h = 200, foot = 0 } }
                local bb = surface(400, 320)
                SA.paintRow(bb, 0, 0, cols, { stand_h = stand_h, width = 400, below = 2, wall = 3 })
                local out = {}
                for _k, b in ipairs(bb.blits) do
                    if b.alpha then
                        local tag = id(b.src)
                        for yy = 0, b.h - 1 do
                            for xx = 0, b.w - 1 do
                                local key = (b.y + yy) * 1000 + b.x + xx
                                out[key] = (out[key] or "") .. tag .. ":" .. (b.sx + xx) .. ","
                                           .. (b.sy + yy) .. ";"
                            end
                        end
                    end
                end
                return out
            end
            local leaning, lifted = px(true), px(false)
            local s = slotFor("/rr" .. deg, deg, { h = h, stand = stand_h })
            s.dimen.x, s.dimen.y = x, 0
            local r = s:refreshRect()
            -- Where the book itself reaches (the slot and its leaned corners).
            local k = Lean.corners(w, h, deg)
            local lo, hi = x, x + w
            for _j, c in ipairs({ k.foot, k.far_top, k.near_top }) do
                lo, hi = math.min(lo, x + math.floor(c.x) - 1), math.max(hi, x + math.ceil(c.x) + 1)
            end
            local n, left, right = 0, 0, 0
            local seen = {}
            for key in pairs(leaning) do seen[key] = true end
            for key in pairs(lifted) do seen[key] = true end
            for key in pairs(seen) do
                if leaning[key] ~= lifted[key] then
                    n = n + 1
                    local xx, yy = key % 1000, math.floor(key / 1000)
                    assert(xx >= r.x and xx < r.x + r.w and yy >= r.y - pad and yy < r.y + r.h,
                           string.format("lean %g: the recess changes at %d,%d, outside the refresh %d,%d %dx%d",
                                         deg, xx, yy, r.x, r.y, r.w, r.h))
                    if xx < lo then left = left + 1 end
                    if xx >= hi then right = right + 1 end
                end
            end
            assert(n > 0, "the lean changed no recess pixel")
            -- Past the book on both sides: its side wedges over its neighbours.
            assert(left > 0 and right > 0, "the recess changes only where the book reaches")
        end
    end)
    package.loaded["ffi/mupdf"] = had_mupdf
    if not ok then error(err, 0) end
end)

t.test("a leaned render still cached paints with its upright render gone", function()
    seeThrough(true, function()
        local s = slotFor("/ev1", 1.5)
        local _img, key = s:_leanedRender(false, 1.5)
        assert(key, "no leaned render")
        -- The cache drops the oldest first, and the upright render was made
        -- before the leaned one made from it.
        local cache = F.upvalue(SS._SpineBookSlot._leanedRender, "_render_cache")
        local ukey = s:_renderKey(false)
        assert(cache[ukey] and cache[key], "the renders are not cached")
        cache[ukey] = nil
        renders = {}
        local before = SS._renders or 0
        local bb = surface(800, 400)
        s:paintTo(bb, 100, 50)
        eq(SS._renders or 0, before, "the upright render was made again")
        eq(#renders, 0, "the lean was rendered again")
        eq(#sprites(bb), 1)
    end)
end)

t.test("the lean layer paints a slot once, and survives a failed paint", function()
    seeThrough(true, function()
        local p = leanPlan({ ["/r2"] = 1.5 }, true)
        local row = rowFor(p)
        local pr = parts(row)
        local leaner = at(row, "/r2")
        -- Twice into one buffer before the layer comes round (one paint left
        -- over, then the row's own): one entry, one book.
        local bb = surface(4000, 300)
        leaner:paintTo(bb, leaner.dimen.x or 0, 0)
        paintBooks(row, bb)
        eq(#sprites(bb), 1, "a slot queued twice painted twice")
        eq(#pr.layer.queue, 0)
        -- A paint that fails: the error comes through, and the slot defers
        -- to its layer again afterwards.
        local real = leaner._paintLeaned
        leaner._paintLeaned = function() error("boom") end
        bb = surface(4000, 300)
        local ok, err = pcall(paintBooks, row, bb)
        leaner._paintLeaned = real
        assert(not ok and tostring(err):find("boom"), "the failed paint was swallowed")
        eq(leaner._from_layer, nil, "the slot was left painting as if from its layer")
        leaner:paintTo(surface(4000, 300), 0, 0)
        eq(#pr.layer.queue, 1, "the slot no longer defers to its layer")
        pr.layer.queue = {}
    end)
end)

t.test("free lets go of what a leaning book keeps under it", function()
    seeThrough(true, function()
        local had_bb = Screen.bb
        local screen = surface(800, 400)
        Screen.bb = screen
        local ok, err = pcall(function()
            local s = slotFor("/f1", 1.5)
            s:paintTo(screen, 100, 50)
            local g = s._under
            assert(g and s._under_at, "nothing kept under the leaned book")
            local freed = false
            g.free = function() freed = true end
            s:free()
            assert(freed, "free kept the buffer under the leaned book")
            eq(s._under, nil); eq(s._under_at, nil)
        end)
        Screen.bb = had_bb
        if not ok then error(err, 0) end
    end)
end)

-- ── Final review: what a clipped repaint and an in-place refresh reach ────

-- withMasks(fn): fn(SA, count) with the real mask painter
-- (lib/bookshelf_shadow_assets) over stand-in masks standing in for the
-- shelf's, count() telling how many rows it has painted since the last ask.
local function withMasks(fn)
    local had_mupdf = package.loaded["ffi/mupdf"]
    local had_sa = package.loaded["lib/bookshelf_shadow_assets"]
    package.loaded["ffi/mupdf"] = { scaleBlitBuffer = function(_src, w, h) return surface(w, h) end }
    local ok, err = pcall(function()
        local SA = dofile("lib/bookshelf_shadow_assets.lua")
        local SW = math.max(1, Screen:scaleBySize(SA.DP.side))
        local a = { up_r = surface(SW, 300), up_l = surface(SW, 300),
                    low_r = surface(SW, 5), low_l = surface(SW, 5),
                    top = surface(48, 6), foot_l = surface(53, 4), foot_r = surface(53, 4),
                    side_w = SW, low = 5, wall = 3, below = 2, above = 2, tile = 48, cap = 5,
                    halo = 6, foot = 4, lip = 1, wedges = {}, n_wedges = 0, lows = {} }
        SA.get = function() return a end
        local rows = 0
        local paintRow = SA.paintRow
        SA.paintRow = function(...) rows = rows + 1; return paintRow(...) end
        package.loaded["lib/bookshelf_shadow_assets"] = SA
        fn(SA, function() local n = rows; rows = 0; return n end)
    end)
    package.loaded["ffi/mupdf"] = had_mupdf
    package.loaded["lib/bookshelf_shadow_assets"] = had_sa
    if not ok then error(err, 0) end
end

t.test("a clipped repaint paints no recess on a row it misses, and the same on one it meets", function()
    seeThrough(true, function()
        withMasks(function(_SA, count)
            local ClipBB = require("lib/bookshelf_clip_bb")
            -- Books taller than the row's stand, so their halo reaches above
            -- the row's top (where a lift's repaint of the row above ends).
            local p = leanPlan({ ["/r2"] = 1.5 }, true)
            local Y, RH = 100, 200
            local recess = parts(rowFor(p, { height = RH })).recess
            assert(recess, "no recess")
            local whole = surface(4000, 600)
            recess:paintTo(whole, 0, Y)
            eq(count(), 1)
            local above = false
            for _i, b in ipairs(whole.blits) do if b.y < Y then above = true end end
            assert(above, "no halo above the row: the case is not met")
            -- What a clipped paint must lay: the whole paint's blits, each
            -- cut to the rect, in the same order.
            local function cutTo(r)
                local out = {}
                for _i, b in ipairs(whole.blits) do
                    local x0, y0 = math.max(b.x, r.x), math.max(b.y, r.y)
                    local x1, y1 = math.min(b.x + b.w, r.x + r.w), math.min(b.y + b.h, r.y + r.h)
                    if x1 > x0 and y1 > y0 then
                        out[#out + 1] = { src = b.src, x = x0, y = y0, sx = b.sx + x0 - b.x,
                                          sy = b.sy + y0 - b.y, w = x1 - x0, h = y1 - y0 }
                    end
                end
                return out
            end
            local function clipped(r)
                local bb = surface(4000, 600)
                recess:paintTo(ClipBB.new(bb, { r }), 0, Y)
                return bb.blits, count()
            end
            -- Rows above and below this one (a lift's repaint there): this
            -- row's recess is not painted at all.
            for _i, r in ipairs({ { x = 0, y = 0, w = 4000, h = Y - 40 },
                                  { x = 0, y = Y + RH + 40, w = 4000, h = 100 } }) do
                local blits, n = clipped(r)
                eq(n, 0, "a row the repaint misses painted its recess")
                eq(#blits, 0)
            end
            -- Rects that meet it, the strip above its top where only the halo
            -- reaches included, and a grid of small ones over and around it:
            -- the same blits as unclipped, cut to each.
            local rects = { { x = 0, y = Y - 5, w = 4000, h = 5 } }
            for gy = Y - 60, Y + RH + 40, 20 do
                for gx = 1880, 2100, 20 do rects[#rects + 1] = { x = gx, y = gy, w = 20, h = 20 } end
            end
            local met = 0
            for _i, r in ipairs(rects) do
                local blits, n = clipped(r)
                local want = cutTo(r)
                if #want > 0 then
                    met = met + 1
                    eq(n, 1, "a row the repaint meets was not painted")
                end
                local where = string.format("rect %d,%d %dx%d", r.x, r.y, r.w, r.h)
                eq(#blits, #want, where)
                for k, w in ipairs(want) do
                    local b = blits[k]
                    assert(b.src == w.src and b.x == w.x and b.y == w.y and b.sx == w.sx
                           and b.sy == w.sy and b.w == w.w and b.h == w.h,
                           where .. ": blit " .. k .. " differs from the unclipped paint")
                end
            end
            assert(met > 10, "the grid met too little of the row")
            eq(#clipped(rects[1]) > 0, true, "the halo above the row was not painted")
        end)
    end)
end)

-- A cover landing, a book closed: the slot repaints in place
-- (_refreshSpineSlotInPlace). A leaning book's pixels reach past its slot,
-- and the refresh has to reach as far, or the panel keeps the old book there.
t.test("an in-place refresh of a leaning book refreshes as far as it reaches", function()
    seeThrough(true, function()
        local body = F.source("lib/bookshelf_widget.lua"):match(
            "\nfunction BookshelfWidget:_refreshSpineSlotInPlace%(fp, cover%)\n(.-)\nend\n")
        assert(body, "_refreshSpineSlotInPlace moved")
        local region
        local refresh = F.compile("local self, fp, cover = ...\n" .. body, {
            Repo = { buildBookMeta = function() return nil end },
            UIManager = { setDirty = function(_u, _w, fn) local _m; _m, region = fn() end },
            require = function(name)
                assert(name == "lib/bookshelf_spine_shelf", name)
                return { invalidateBook = function() end, shownLook = function() return F.look end }
            end,
        })
        -- The fixture's Geom (its widget base) has no copy; KOReader's has.
        local had_copy = rawget(F.Widget, "copy")
        F.Widget.copy = function(g) return { x = g.x, y = g.y, w = g.w, h = g.h } end
        local ok, err = pcall(function()
            for _i, case in ipairs({ { fp = "/ip1", deg = 1.5 }, { fp = "/ip2", deg = -2.0 }, { fp = "/ip3" } }) do
                local s = slotFor(case.fp, case.deg)
                s:paintTo(surface(800, 400), 100, 50)
                local row = { _slots_by_fp = { [case.fp] = s } }
                local bw = { _shelf_dims = { n_shelves = 1, shelf_top_idx = 1 }, _inner_vgroup = { row },
                             _expireSpineFetch = function() end }
                region = nil
                eq(refresh(bw, case.fp, false), true)
                local want = s:refreshRect()
                assert(region, "nothing refreshed")
                eq(region.x, want.x, case.fp); eq(region.y, want.y, case.fp)
                eq(region.w, want.w, case.fp); eq(region.h, want.h, case.fp)
                if case.deg then
                    assert(region.w > s.dimen.w, case.fp .. ": the refresh is the slot alone")
                end
            end
        end)
        F.Widget.copy = had_copy
        if not ok then error(err, 0) end
    end)
end)

-- ── Lifted, a leaning book stands in the middle of its room ──────────────
-- Its room is its slot and the lean's gap beside it (maintainer, PW5: it
-- used to snap back to its slot, against the book on its left). The shift
-- reads the deg the slot is DRAWN with: a mirrored (right-to-left) row
-- draws a plan's right lean as a left one, room and all, so the "RTL" cases
-- are the drawn deg of a mirrored row.

local function liftedX(bb, s)
    local up = s:_cachedRender(false)
    for _i, b in ipairs(bb.blits) do
        if b.src == up and b.w == s.width then return b.x end
    end
end

t.test("lifted, a leaning book stands in the middle of its room, either way", function()
    seeThrough(true, function()
        local cases = {
            { "LTR right lean", 1.5, 9, 4 },
            { "LTR left lean", -1.5, 9, -4 },
            { "RTL right lean (drawn left)", -1.5, 8, -4 },
            { "RTL left lean (drawn right)", 1.5, 8, 4 },
            { "no room", 1.5, 0, 0 },
        }
        for k, c in ipairs(cases) do
            local s = slotFor("/m" .. k, c[2])
            s.lean.room = c[3]
            s.is_selected = true
            local bb = surface(800, 400)
            s:paintTo(bb, 100, 50)
            eq(liftedX(bb, s), 100 + c[4], c[1])
            eq(s.dimen.x, 100, c[1] .. ": the tap area left its slot")
            -- Its room is inside the refresh, so setting it down repaints it.
            local r = s:refreshRect()
            assert(r.x <= 100 + c[4] and r.x + r.w >= 100 + c[4] + s.width, c[1] .. ": lifted past its refresh")
            -- Set down, it leans from its slot again.
            s.is_selected = false
            bb = surface(800, 400)
            s:paintTo(bb, 100, 50)
            eq(#sprites(bb), 1, c[1] .. ": set down, it does not lean")
        end
    end)
end)

t.test("in the row, lifted, a leaner is as far from its support as from the book behind", function()
    seeThrough(true, function()
        for _i, c in ipairs({ { "/r2", 1.5, "/r1", "/r3" }, { "/r4", -1.5, "/r3", "/r5" } }) do
            local p = leanPlan({ [c[1]] = c[2] }, true)
            local row = rowFor(p)
            local s = at(row, c[1])
            local i = tonumber(c[1]:match("%d+"))
            local l = p.entries[i].lean
            assert(l, c[1] .. " does not lean")
            eq(s.lean.room, p.entries[math.max(i, l.support)].gap_before, c[1] .. ": the room handed to the slot")
            assert(s.lean.room >= 2, c[1] .. ": too little room to tell")
            s.is_selected = true
            local bb = surface(4000, 300)
            paintBooks(row, bb)
            local x = liftedX(bb, s)
            local left, right = at(row, c[3]), at(row, c[4])
            local before = x - (left.dimen.x + left.width)
            local after = right.dimen.x - (x + s.width)
            assert(math.abs(before - after) <= 1,
                string.format("%s lifted %d px from the left and %d from the right", c[1], before, after))
            s.is_selected = false
        end
    end)
end)

t.test("lifted, a leaner's shadow column goes with it; set down, back", function()
    seeThrough(true, function()
        local p = leanPlan({ ["/r2"] = 1.5 }, true)
        local row = rowFor(p)
        local recess = parts(row).recess
        local real = SS.paintShadowAssets
        local seen
        SS.paintShadowAssets = function(_bb, _x, _y, cols) seen = cols; return true end
        local ok, err = pcall(function()
            local s = at(row, "/r2")
            local function col()
                recess:paintTo(surface(4000, 300), 0, 0)
                for _i, c in ipairs(seen) do if c.fp == "/r2" then return c end end
            end
            local x0 = col().x
            s.is_selected = true
            eq(col().x, x0 + math.floor(s.lean.room / 2), "the lifted book's shadow stayed in its slot")
            s.is_selected = false
            eq(col().x, x0, "set down, its shadow did not go back to its slot")
        end)
        SS.paintShadowAssets = real
        if not ok then error(err, 0) end
    end)
end)

t.test("the opening tilt goes on from where the lifted leaner stands", function()
    seeThrough(true, function()
        local had_bb = Screen.bb
        local screen = surface(800, 400)
        Screen.bb = screen
        local ok, err = pcall(function()
            for _i, c in ipairs({ { 1.5, 4 }, { -1.5, -4 } }) do
                local s = slotFor("/t" .. c[2], c[1])
                s.lean.room = 9
                -- Leaning, then lifted, then opened.
                s:paintTo(screen, 100, 50)
                s.is_selected = true
                s:paintTo(screen, 100, 50)
                screen.blits = {}
                local x, _y, w = SS.paintOpeningTilt(s)
                local tilt
                for _k, b in ipairs(screen.blits) do
                    if type(b.src) == "table" and b.w == s.width and b.h == s.height and b.src ~= s._under then
                        tilt = tilt or b
                    end
                end
                assert(tilt, "no tilt frame")
                eq(tilt.x, 100 + c[2], "the tilt jumped back to the slot")
                assert(x <= math.min(100, 100 + c[2]) and x + w >= math.max(130, 130 + c[2]),
                       "the tilt's refresh misses the slot or where it stands")
                s.is_selected = false
                -- Straight from leaning (no lift first): the same place, on
                -- what the lean covered, put back.
                s:paintTo(screen, 100, 50)
                screen.blits = {}
                SS.paintOpeningTilt(s)
                assert(screen.blits[1].src == s._under, "the lean's cover not put back first")
                tilt = nil
                for _k, b in ipairs(screen.blits) do
                    if type(b.src) == "table" and b.w == s.width and b.h == s.height and b.src ~= s._under then
                        tilt = tilt or b
                    end
                end
                eq(tilt and tilt.x, 100 + c[2], "from leaning, the tilt is not where a lift stands")
            end
        end)
        Screen.bb = had_bb
        if not ok then error(err, 0) end
    end)
end)

t.test("a resting leaner whose leaned render fails stands in its slot, over its shadow", function()
    seeThrough(true, function()
        local s = slotFor("/fail1", 1.5)
        s.lean.room = 9
        -- Lean.render gives nothing: the book is drawn upright instead.
        Lean.render = function() return nil end
        local ok, err = pcall(function()
            local bb = surface(800, 400)
            s:paintTo(bb, 100, 50)
            eq(#sprites(bb), 0)
            eq(liftedX(bb, s), 100, "drawn upright away from its slot (its shadow column stays there)")
            -- Lifted, it still stands in the middle of its room.
            s.is_selected = true
            bb = surface(800, 400)
            s:paintTo(bb, 100, 50)
            eq(liftedX(bb, s), 104)
            s.is_selected = false
        end)
        Lean.render = standIn
        if not ok then error(err, 0) end
    end)
end)

-- ── Page-turn cost: one lookup a paint, the shape memoised ────────────────

-- ground(plain, fn): fn over a plain page (no wallpaper, no plank design)
-- or over a wallpaper.
local function ground(plain, fn)
    local had_w, had_d = SS.has_wallpaper, SS._design_override
    SS.has_wallpaper = not plain
    SS._design_override = plain and false or nil
    local ok, err = pcall(fn)
    SS.has_wallpaper, SS._design_override = had_w, had_d
    if not ok then error(err, 0) end
end
-- What a paint left on a surface, in order: every blit (its source, where
-- from and to, alpha or copy) and every fill. A source is named by its key
-- in the render cache; one made for the paint (the recess's), by its size.
local function record(bb)
    local keys = {}
    for k, v in pairs(F.upvalue(SS._SpineBookSlot._leanedRender, "_render_cache")) do keys[v] = k end
    local function label(src)
        if keys[src] then return keys[src] end
        if type(src) == "table" and src.getWidth then return ("buffer %dx%d"):format(src:getWidth(), src:getHeight()) end
        return tostring(src)
    end
    local out = {}
    for _i, b in ipairs(bb.blits) do
        out[#out + 1] = ("%s %s %s,%s %s,%s %sx%s"):format(b.alpha and "alpha" or "copy", label(b.src),
            b.x, b.y, tostring(b.sx), tostring(b.sy), b.w, b.h)
    end
    for _i, r in ipairs(bb.rects) do
        out[#out + 1] = ("rect %s,%s %sx%s"):format(r.x, r.y, r.w, r.h)
    end
    return table.concat(out, "\n")
end
-- The ops alone (alpha or copy), whatever the source: what tells the plain
-- page's paint from the wallpaper's.
local function ops(bb)
    local out = {}
    for _i, b in ipairs(bb.blits) do out[#out + 1] = b.alpha and "a" or "c" end
    return table.concat(out) .. "/" .. #bb.rects
end
-- countKeys(fn) -> how many render keys fn built.
local function countKeys(fn)
    local real = SS._SpineBookSlot._renderKey
    local n = 0
    SS._SpineBookSlot._renderKey = function(...) n = n + 1; return real(...) end
    local ok, err = pcall(fn)
    SS._SpineBookSlot._renderKey = real
    if not ok then error(err, 0) end
    return n
end
local LEANS = { ["/r2"] = 1.5, ["/r5"] = -1.2 }
-- The row's spine slots: how many lean, how many stand.
local function census(row)
    local up, lean = 0, 0
    for _i, w in ipairs(parts(row).group) do
        if w.paintTo and w._renderKey then
            if w.lean then lean = lean + 1 else up = up + 1 end
        end
    end
    return up, lean
end

t.test("a row's paint looks each leaning book's render up once", function()
    seeThrough(true, function()
        local row = rowFor(leanPlan(LEANS, true))
        local up, lean = census(row)
        assert(lean >= 1 and up >= 1, "a row with both")
        paintBooks(row, surface(4000, 300))          -- every render made
        local n = countKeys(function() paintBooks(row, surface(4000, 300)) end)
        eq(n, up + lean, "render keys built for a warm row")
    end)
end)

-- The paint as it was: the layer's paint of a leaning book making its own
-- lookup (its kept key dropped as the slot defers).
local function paintNoKeep(row, bb)
    local layer = parts(row).layer
    local defer = layer.defer
    layer.defer = function(self, slot, ...)
        slot._lean_key, slot._lean_key_bb = nil, nil
        return defer(self, slot, ...)
    end
    local ok, err = pcall(paintBooks, row, bb)
    layer.defer = nil
    if not ok then error(err, 0) end
end

t.test("one lookup paints what two did, over a wallpaper and on a plain page", function()
    local seen = {}
    for _i, plain in ipairs({ false, true }) do
        ground(plain, function()
            local row = rowFor(leanPlan(LEANS, true))
            paintBooks(row, surface(4000, 300))
            local a, b = surface(4000, 300), surface(4000, 300)
            paintBooks(row, a)
            paintNoKeep(row, b)
            eq(record(a), record(b), (plain and "plain page" or "wallpaper") .. ": the paint changed")
            seen[#seen + 1] = ops(a)
        end)
    end
    assert(seen[1] ~= seen[2], "the plain page painted as over a wallpaper: the fixture never left it")
end)

t.test("a kept key is for its own target only", function()
    seeThrough(true, function()
        local row = rowFor(leanPlan(LEANS, true))
        paintBooks(row, surface(4000, 300))
        local leaner = at(row, "/r2")
        local x = leaner.dimen.x or 0
        -- Deferred into one surface, then painted into another: the paint
        -- looks the render up itself, and paints as a paint with no key.
        local A, B, C = surface(4000, 300), surface(4000, 300), surface(4000, 300)
        leaner:paintTo(A, x, 0)
        eq(leaner._lean_key_bb, A, "the key is kept with its target")
        leaner._from_layer = true
        local n = countKeys(function() leaner:paintTo(B, x, 0) end)
        leaner._lean_key, leaner._lean_key_bb = nil, nil
        leaner:paintTo(C, x, 0)
        leaner._from_layer = nil
        eq(n, 1, "the paint into another target used the kept key")
        eq(record(B), record(C))
        parts(row).layer.queue = {}
    end)
end)

t.test("a kept key whose render went is looked up again", function()
    seeThrough(true, function()
        renders = {}
        local row = rowFor(leanPlan(LEANS, true))
        paintBooks(row, surface(4000, 300))
        local leaner = at(row, "/r2")
        local x = leaner.dimen.x or 0
        local bb = surface(4000, 300)
        leaner:paintTo(bb, x, 0)                     -- deferred: key kept
        local n0 = #renders
        SS.invalidateRender("/r2")
        parts(row).layer:paintTo(bb)
        eq(#renders, n0 + 1, "the lean was not made again")
        eq(#sprites(bb), 1, "the leaning book did not paint")
        local ref = surface(4000, 300)
        leaner._from_layer = true
        leaner:paintTo(ref, x, 0)
        leaner._from_layer = nil
        local s1, s2 = sprites(bb)[1], sprites(ref)[1]
        eq(s1.src, s2.src); eq(s1.x, s2.x); eq(s1.y, s2.y); eq(s1.w, s2.w); eq(s1.h, s2.h)
    end)
end)

t.test("night turned between two paints into one target: each its own", function()
    seeThrough(true, function()
        local row = rowFor(leanPlan(LEANS, true))
        local bb = surface(4000, 300)
        paintBooks(row, bb)
        F.night = true
        local ok, err = pcall(function()
            bb.blits, bb.rects = {}, {}
            paintBooks(row, bb)
            local fresh = surface(4000, 300)
            paintBooks(row, fresh)
            eq(record(bb), record(fresh), "the second paint used the first's key")
            local night_img = at(row, "/r2"):_leanedRender(true, at(row, "/r2").lean.deg)
            local found = false
            for _i, b in ipairs(sprites(bb)) do if b.src == night_img then found = true end end
            assert(found, "the night render did not paint")
        end)
        F.night = false
        if not ok then error(err, 0) end
    end)
end)

t.test("a key kept for day is not used for a night paint", function()
    seeThrough(true, function()
        local row = rowFor(leanPlan(LEANS, true))
        paintBooks(row, surface(4000, 300))
        local leaner = at(row, "/r2")
        local x, deg = leaner.dimen.x or 0, leaner.lean.deg
        local bb = surface(4000, 300)
        leaner:paintTo(bb, x, 0)                     -- deferred by day: key kept
        local day_img = leaner:_leanedRender(false, deg)
        F.night = true
        local ok, err = pcall(function()
            leaner._from_layer = true
            leaner:paintTo(bb, x, 0)
            leaner._from_layer = nil
            local night_img = leaner:_leanedRender(true, deg)
            assert(night_img ~= day_img, "day and night share a render")
            local sp = sprites(bb)
            eq(#sp, 1)
            assert(sp[1].src == night_img, "the night paint used the day key")
        end)
        leaner._from_layer = nil
        F.night = false
        parts(row).layer.queue = {}
        if not ok then error(err, 0) end
    end)
end)

t.test("free lets go of a kept key", function()
    seeThrough(true, function()
        local row = rowFor(leanPlan(LEANS, true))
        local leaner = at(row, "/r2")
        leaner:paintTo(surface(4000, 300), leaner.dimen.x or 0, 0)
        assert(leaner._lean_key and leaner._lean_key_bb, "no key kept")
        leaner:free()
        eq(leaner._lean_key, nil); eq(leaner._lean_key_bb, nil)
        eq(leaner._lean_key_night, nil); eq(leaner._lean_key_deg, nil)
        parts(row).layer.queue = {}
    end)
end)

-- Empties the shape memo (when there is one), so a build shapes afresh.
local function forgetShapes()
    pcall(function()
        local shape = F.upvalue(SS.rowWidget, "_leanShape")
        for i = 1, 100 do
            local name = debug.getupvalue(shape, i)
            if not name then break end
            if name == "_shape_memo" then debug.setupvalue(shape, i, {}) end
            if name == "_shape_memo_n" then debug.setupvalue(shape, i, 0) end
        end
    end)
end

t.test("a row built twice shapes each leaning book once", function()
    seeThrough(true, function()
        local real = Lean.shape
        local n = 0
        Lean.shape = function(...) n = n + 1; return real(...) end
        local ok, err = pcall(function()
            local p = leanPlan(LEANS, true)
            forgetShapes()
            local row = rowFor(p)
            local _up, lean = census(row)
            eq(n, lean, "the first build")
            rowFor(p)
            eq(n, lean, "the second build shaped again")
        end)
        Lean.shape = real
        if not ok then error(err, 0) end
    end)
end)

local function deepEq(a, b, path)
    if type(a) ~= "table" or type(b) ~= "table" then
        eq(a, b, path)
        return
    end
    for k, v in pairs(a) do deepEq(v, b[k], path .. "." .. tostring(k)) end
    for k in pairs(b) do assert(a[k] ~= nil, path .. "." .. tostring(k) .. " missing") end
end

t.test("the memoised shape is Lean.shape's", function()
    local shape = F.upvalue(SS.rowWidget, "_leanShape")
    for i = 1, 200 do
        local x, w, h = (i * 37) % 900 - 40, 8 + (i * 13) % 50, 120 + (i * 29) % 400
        local deg = ((i % 2 == 0) and 1 or -1) * (0.8 + (i % 12) * 0.1)
        local a = shape(x, w, h, deg)
        deepEq(a, Lean.shape(x, w, h, deg), ("case %d"):format(i))
        assert(shape(x, w, h, deg) == a, "a second call is not the memo's")
    end
    -- Books at one place and angle told apart by width or height alone.
    for _i, deg in ipairs({ 1.5, -1.5 }) do
        for w = 20, 40, 5 do
            for h = 200, 400, 25 do
                deepEq(shape(50, w, h, deg), Lean.shape(50, w, h, deg), ("%dx%d at %s"):format(w, h, deg))
            end
        end
    end
    eq(shape(10, 20, 300, 0), nil, "upright")
end)

t.test("the shape memo stays bounded", function()
    local shape = F.upvalue(SS.rowWidget, "_leanShape")
    for i = 1, 600 do shape(i, 30, 300, 1.25) end
    local n = F.upvalue(shape, "_shape_memo_n")
    local memo = F.upvalue(shape, "_shape_memo")
    local held = 0
    for _deg, by in pairs(memo) do for _k in pairs(by) do held = held + 1 end end
    assert(n <= 512 and held <= 512, ("the memo holds %d (%d counted)"):format(held, n))
    eq(held, n, "the count is what is held")
end)

BBm.new = real_new
t.done()
