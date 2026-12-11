-- tests/_test_page_wipe.lua
-- lib/bookshelf_page_wipe: the strip-by-strip reveal used for shelf page
-- turns and the start-menu open/close, and the panel driver's own sweep, which
-- the same speeds play instead where the device announces a sweep that drives
-- only the pixels that change, and which carries Anti-ghosting's strong pass
-- wherever it can be played.
--
-- These assert the VISIBLE RESULT, not the call sequence: a pixel-accurate
-- fake BlitBuffer records what actually lands in screen.bb, so the composite
-- after every frame is checked against what the reveal is supposed to show.
-- That makes the suite safe to optimise against -- an implementation that
-- blits less but paints the same thing still passes, and one that paints the
-- wrong thing fails even if it issues identical refreshes.
package.path = "./?.lua;./?/init.lua;" .. package.path

-- ── stubs ───────────────────────────────────────────────────────────────────
local yields = 0
package.loaded["ui/uimanager"] = {
    yieldToEPDC = function() yields = yields + 1 end,
}
-- One table each, changed in place by the tests further down: the module
-- holds on to what it required.
local Device = { hasEinkScreen = function() return true end }
package.loaded["device"] = Device
local stored = {}
package.loaded["lib/bookshelf_settings_store"] = { read = function(k) return stored[k] end }

local make_bb
local PageWipe = require("lib/bookshelf_page_wipe")
local t = dofile("tests/_helpers.lua").runner()

-- Pixel-accurate fake: a grid of single-character "colours".
make_bb = function(w, h, fill)
    local px = {}
    for y = 0, h - 1 do
        px[y] = {}
        for x = 0, w - 1 do px[y][x] = fill end
    end
    local bb = { w = w, h = h, px = px }
    function bb:getType() return 1 end
    function bb:blitFrom(src, dx, dy, sx, sy, bw, bh)
        for j = 0, bh - 1 do
            for i = 0, bw - 1 do
                local s = src.px[sy + j] and src.px[sy + j][sx + i]
                if s ~= nil and self.px[dy + j] then self.px[dy + j][dx + i] = s end
            end
        end
    end
    return bb
end

-- Read one row of the region back as a string, e.g. "OOOONNNN".
local function row(bb, y, x0, w)
    local out = {}
    for x = x0, x0 + w - 1 do out[#out + 1] = bb.px[y][x] end
    return table.concat(out)
end

local W, H = 40, 10
local REGION = { x = 4, y = 2, w = 32, h = 6 }

-- Drive a wipe, capturing the region's composite after every refresh.
local function run_wipe(forward, steps)
    -- The screen still holds the OUTGOING page: that is the whole point, the
    -- caller paints the incoming one offscreen instead of over the top. Only
    -- the incoming page is passed in, in the screen's coordinate space.
    --
    -- new_bb is "N" ONLY inside the region and "X" everywhere else, which is
    -- what makes a source-coordinate bug visible. A uniformly-"N" buffer reads
    -- "N" wherever you sample it, so reading from the wrong place looks
    -- perfect -- an earlier version of this test passed against exactly that
    -- mutation.
    local new_bb = make_bb(W, H, "X")
    for y = REGION.y, REGION.y + REGION.h - 1 do
        for x = REGION.x, REGION.x + REGION.w - 1 do new_bb.px[y][x] = "N" end
    end
    local screen = { bb = make_bb(W, H, "O") }
    local frames, refreshes = {}, {}
    function screen:refreshUI(x, y, w, h)
        refreshes[#refreshes + 1] = { x = x, y = y, w = w, h = h }
        frames[#frames + 1] = row(self.bb, REGION.y, REGION.x, REGION.w)
    end
    PageWipe.run(screen, new_bb, REGION, forward, steps)
    return screen, frames, refreshes
end

-- Expected composite for the forward reveal: old on the left, new growing in
-- from the right, boundary at rw - dx.
local function expect_forward(dx)
    return string.rep("O", REGION.w - dx) .. string.rep("N", dx)
end
local function expect_backward(dx)
    return string.rep("N", dx) .. string.rep("O", REGION.w - dx)
end

for _, steps in ipairs({ 5, 8, 12 }) do
    t.test(("forward reveal composites correctly at every frame (steps=%d)"):format(steps), function()
        local _, frames = run_wipe(true, steps)
        assert(#frames == steps, ("expected %d frames, got %d"):format(steps, #frames))
        for i = 1, steps do
            local dx = math.floor(REGION.w * i / steps)
            local want = expect_forward(dx)
            assert(frames[i] == want,
                ("frame %d/%d\n  want %s\n  got  %s"):format(i, steps, want, frames[i]))
        end
    end)

    t.test(("backward reveal composites correctly at every frame (steps=%d)"):format(steps), function()
        local _, frames = run_wipe(false, steps)
        for i = 1, steps do
            local dx = math.floor(REGION.w * i / steps)
            local want = expect_backward(dx)
            assert(frames[i] == want,
                ("frame %d/%d\n  want %s\n  got  %s"):format(i, steps, want, frames[i]))
        end
    end)
end

t.test("wipe lands on the new page in full", function()
    for _, forward in ipairs({ true, false }) do
        local screen = run_wipe(forward, 8)
        for y = REGION.y, REGION.y + REGION.h - 1 do
            assert(row(screen.bb, y, REGION.x, REGION.w) == string.rep("N", REGION.w),
                "final composite is not the new page, forward=" .. tostring(forward))
        end
    end
end)

t.test("nothing outside the region is touched", function()
    local screen = run_wipe(true, 8)
    -- Everything outside the region keeps the OUTGOING page. This matters more
    -- than it used to: the caller no longer paints the new page over the whole
    -- screen first, so anything the wipe strays onto would be left showing a
    -- half-revealed frame with no refresh coming to correct it.
    assert(row(screen.bb, 0, 0, W) == string.rep("O", W), "row above region changed")
    assert(row(screen.bb, H - 1, 0, W) == string.rep("O", W), "row below region changed")
    assert(row(screen.bb, REGION.y, 0, REGION.x) == string.rep("O", REGION.x),
        "left margin changed")
    assert(row(screen.bb, REGION.y, REGION.x + REGION.w, W - REGION.x - REGION.w)
        == string.rep("O", W - REGION.x - REGION.w), "right margin changed")
end)

t.test("the refreshed rect is exactly the strip that changed", function()
    for _, forward in ipairs({ true, false }) do
        local _, frames, refreshes = run_wipe(forward, 8)
        local prev = forward and expect_forward(0) or expect_backward(0)
        for i = 1, #frames - 1 do   -- last frame refreshes the whole region
            local r = refreshes[i]
            for x = 0, REGION.w - 1 do
                local changed = prev:sub(x + 1, x + 1) ~= frames[i]:sub(x + 1, x + 1)
                local inside = (REGION.x + x) >= r.x and (REGION.x + x) < (r.x + r.w)
                assert(not changed or inside, ("frame %d: column %d changed but sits "
                    .. "outside the refreshed rect (forward=%s)"):format(i, x, tostring(forward)))
            end
            prev = frames[i]
        end
        local last = refreshes[#refreshes]
        assert(last.x == REGION.x and last.w == REGION.w,
            "final frame should refresh the whole region")
    end
end)

t.test("paces the panel once per intermediate strip", function()
    yields = 0
    run_wipe(true, 8)
    assert(yields == 7, "expected 7 yields for 8 steps, got " .. yields)
end)

-- ── blit volume ─────────────────────────────────────────────────────────────
-- The reveal only ever changes one strip per frame, so the composite is built
-- incrementally rather than re-blitting the whole region from both buffers
-- every frame. Pinned because the wasteful version is the natural way to write
-- this and produces identical pixels -- only the cost differs.
t.test("blits only the strip that changes, not the whole region per frame", function()
    local W2, H2 = 40, 10
    local REG = { x = 4, y = 2, w = 32, h = 6 }
    for _, forward in ipairs({ true, false }) do
        local pixels = 0
        local new_bb = make_bb(W2, H2, "X")
        for y = REG.y, REG.y + REG.h - 1 do
            for x = REG.x, REG.x + REG.w - 1 do new_bb.px[y][x] = "N" end
        end
        local screen = { bb = make_bb(W2, H2, "O") }
        local inner = screen.bb.blitFrom
        screen.bb.blitFrom = function(self, src, dx, dy, sx, sy, bw, bh)
            pixels = pixels + bw * bh
            return inner(self, src, dx, dy, sx, sy, bw, bh)
        end
        function screen:refreshUI() end
        PageWipe.run(screen, new_bb, REG, forward, 8)
        -- Naive per-frame full-region compositing costs steps * w * h.
        local naive = 8 * REG.w * REG.h
        assert(pixels <= naive / 3, ("forward=%s: blitted %d px, wanted <= %d (naive %d)")
            :format(tostring(forward), pixels, naive / 3, naive))
    end
end)

-- ── the panel's own sweep ─────────────────────────────────────────────────
-- One update for the whole region, flagged for the driver to sweep. KOReader
-- arms the flag for the NEXT refresh the framebuffer sends and no further, so
-- what matters is what is on screen at that one refresh, that it is the first
-- refresh after arming, and that nothing is left armed behind a failure.

-- A screen with the swipe calls, recording what it is asked in order.
local function swipe_screen(fill)
    local screen = { bb = make_bb(W, H, fill or "O"), log = {} }
    function screen:setSwipeAnimations(on)
        self.log[#self.log + 1] = { op = "arm", on = on }
    end
    function screen:setSwipeDirection(left)
        self.log[#self.log + 1] = { op = "dir", left = left }
    end
    function screen:refreshUI(x, y, w, h)
        self.log[#self.log + 1] = { op = "refresh", x = x, y = y, w = w, h = h,
            frame = row(self.bb, REGION.y, REGION.x, REGION.w) }
    end
    return screen
end
-- The same, on a screen with a call of its own for aiming up and down.
local function vertical_screen(fill)
    local screen = swipe_screen(fill)
    function screen:setSwipeDirectionVertical(down)
        self.log[#self.log + 1] = { op = "vdir", down = down }
    end
    return screen
end
-- The same again, built the way KOReader's Kindle framebuffer is: no call for
-- up and down, the aim a field of the one update it reuses for every refresh.
-- Each refresh records where that field pointed when it was sent.
local MTK = { MTK_SWIPE_DOWN = 0, MTK_SWIPE_UP = 1, MTK_SWIPE_LEFT = 2, MTK_SWIPE_RIGHT = 3 }
local function kindle_screen(rotation)
    local screen = swipe_screen()
    screen.update_data = { swipe_data = { direction = MTK.MTK_SWIPE_LEFT, steps = 12 } }
    screen.cur_rotation_mode = rotation
    local inner = screen.refreshUI
    function screen:refreshUI(...)
        inner(self, ...)
        self.log[#self.log].direction = self.update_data.swipe_data.direction
    end
    return screen
end
-- Run fn with ffi.C standing for the Kindle driver's four values. Without it
-- they are not there to be had: a plain lua has no ffi at all, and luajit's
-- own has never heard of them.
local function with_ffi(fn)
    local real = package.loaded["ffi"]
    package.loaded["ffi"] = { C = MTK }
    local ok, err = pcall(fn)
    package.loaded["ffi"] = real
    if not ok then error(err, 0) end
end
local function ops_of(screen)
    local ops = {}
    for _i, e in ipairs(screen.log) do ops[#ops + 1] = e.op end
    return table.concat(ops, " ")
end

local function new_page()
    local new_bb = make_bb(W, H, "X")
    for y = REGION.y, REGION.y + REGION.h - 1 do
        for x = REGION.x, REGION.x + REGION.w - 1 do new_bb.px[y][x] = "N" end
    end
    return new_bb
end

-- ── the wipe's strips on an MTK Kindle (REAGL, partial) ───────────────────
-- An MTK Kindle screen as KOReader sets it up: REAGL (GLR16, 4 here) is both
-- its REAGL and its partial waveform. Each refresh notes which way it went and
-- what waveform_reagl read while it was being sent.
local function kindle_mtk(fn, flags)
    flags = flags or {}
    -- Put back by key, nil ones too: pairs() over saved would skip a field the
    -- suite's Device never had and leave the stub behind.
    local keys = { "isKindle", "isMTK", "hasKaleidoWfm", "hasColorScreen" }
    local saved = {}
    for _i, k in ipairs(keys) do saved[k] = Device[k] end
    Device.isKindle = function() return flags.kindle ~= false end
    Device.isMTK = function() return flags.mtk ~= false end
    Device.hasKaleidoWfm = function() return flags.kaleido == true end
    Device.hasColorScreen = function() return flags.colour == true end
    local ok, err = pcall(fn)
    for _i, k in ipairs(keys) do Device[k] = saved[k] end
    if not ok then error(err, 0) end
end
local function mtk_screen(extra)
    local screen = { bb = make_bb(W, H, "O"), sent = {}, waveform_reagl = 4, waveform_partial = 4,
                     night_mode = false }
    function screen:getHWNightmode() return false end
    function screen:refreshUI(x, y, w, h)
        self.sent[#self.sent + 1] = { how = "ui", x = x, y = y, w = w, h = h }
    end
    function screen:refreshPartial(x, y, w, h)
        self.sent[#self.sent + 1] = { how = "partial", reagl = self.waveform_reagl, x = x, y = y, w = w, h = h,
            frame = row(self.bb, REGION.y, REGION.x, REGION.w) }
    end
    for k, v in pairs(extra or {}) do screen[k] = v end
    return screen
end
local function hows(screen)
    local out = {}
    for _i, e in ipairs(screen.sent) do out[#out + 1] = e.how end
    return table.concat(out, " ")
end

t.test("MTK Kindle: every strip of the wipe goes out as a partial REAGL update, nothing as ui", function()
    kindle_mtk(function()
        local screen = mtk_screen()
        PageWipe.run(screen, new_page(), REGION, true, 5)
        assert(hows(screen) == "partial partial partial partial partial", "got: " .. hows(screen))
        for i, e in ipairs(screen.sent) do
            assert(e.reagl == nil, ("strip %d went out with REAGL still set: KOReader makes it FULL and waits"):format(i))
            assert(e.frame == expect_forward(math.floor(REGION.w * i / 5)), ("strip %d: wrong picture on screen"):format(i))
        end
        -- The strips tile the region and nothing lands over them: a whole
        -- region sent over strips still running had the driver redo the band
        -- in plain GL16 (a flash in the covers' white, PW5).
        local covered = 0
        for i, e in ipairs(screen.sent) do
            assert(e.y == REGION.y and e.h == REGION.h, ("strip %d: not the band's height"):format(i))
            assert(e.w < REGION.w, ("refresh %d covers the whole region"):format(i))
            covered = covered + e.w
        end
        assert(covered == REGION.w, "the strips do not tile the region: " .. covered)
        local last = screen.sent[#screen.sent]
        assert(last.x == REGION.x, "going forward, the last strip is the left edge")
        assert(screen.waveform_reagl == 4, "REAGL was not put back after the wipe")
    end)
end)

t.test("MTK Kindle: a failed strip still puts REAGL back, and the failure gets out", function()
    kindle_mtk(function()
        local screen = mtk_screen()
        function screen:refreshPartial() error("panel busy") end
        local ok = pcall(PageWipe.run, screen, new_page(), REGION, true, 5)
        assert(not ok, "the failure was swallowed")
        assert(screen.waveform_reagl == 4, "a failed strip left REAGL unset for everyone after it")
    end)
end)

t.test("elsewhere the wipe keeps its ui strips", function()
    local cases = {
        { "not a Kindle", { kindle = false }, nil },
        { "an i.MX Kindle", { mtk = false }, nil },
        -- A Kindle Colorsoft or Scribe Colorsoft as KOReader v2026.07 sets
        -- it up (colour, Kaleido waveforms not marked), and as nightlies from
        -- October 2026 do (marked).
        { "a colour Kindle", { colour = true }, nil },
        { "a colour Kindle marked Kaleido", { colour = true, kaleido = true }, nil },
        { "night mode", {}, { night_mode = true } },
        { "the panel's own night mode", {}, { getHWNightmode = function() return true end } },
        { "REAGL is not the partial waveform", {}, { waveform_partial = 3 } },
        { "no REAGL at all", {}, { waveform_reagl = false } },
    }
    for _i, c in ipairs(cases) do
        kindle_mtk(function()
            local extra = c[3]
            local screen = mtk_screen(extra)
            if extra and extra.waveform_reagl == false then screen.waveform_reagl = nil end
            PageWipe.run(screen, new_page(), REGION, false, 3)
            assert(hows(screen) == "ui ui ui", c[1] .. ": got " .. hows(screen))
        end, c[2])
    end
end)

t.test("sweep: the whole incoming page is on screen at the one refresh", function()
    for _, forward in ipairs({ true, false }) do
        local screen = swipe_screen()
        yields = 0
        PageWipe.run(screen, new_page(), REGION, forward, PageWipe.SWEEPS.fast)
        local refreshes = {}
        for _i, e in ipairs(screen.log) do
            if e.op == "refresh" then refreshes[#refreshes + 1] = e end
        end
        assert(#refreshes == 1, "expected one refresh, got " .. #refreshes)
        local r = refreshes[1]
        assert(r.x == REGION.x and r.y == REGION.y and r.w == REGION.w and r.h == REGION.h,
            "the refresh is not the region")
        assert(r.frame == string.rep("N", REGION.w),
            "the driver was asked to sweep a page that is not all there: " .. r.frame)
        assert(yields == 0, "the driver paces its own sweep; nothing to yield for")
        for y = REGION.y, REGION.y + REGION.h - 1 do
            assert(row(screen.bb, y, REGION.x, REGION.w) == string.rep("N", REGION.w),
                "row " .. y .. " of the region is not the new page")
        end
    end
end)

t.test("sweep: nothing outside the region is touched", function()
    local screen = swipe_screen()
    PageWipe.run(screen, new_page(), REGION, true, PageWipe.SWEEPS.fast)
    assert(row(screen.bb, 0, 0, W) == string.rep("O", W), "row above region changed")
    assert(row(screen.bb, H - 1, 0, W) == string.rep("O", W), "row below region changed")
    assert(row(screen.bb, REGION.y, 0, REGION.x) == string.rep("O", REGION.x),
        "left margin changed")
    assert(row(screen.bb, REGION.y, REGION.x + REGION.w, W - REGION.x - REGION.w)
        == string.rep("O", W - REGION.x - REGION.w), "right margin changed")
end)

t.test("sweep: armed, then aimed, then refreshed, in KOReader's own order, then disarmed", function()
    for _, forward in ipairs({ true, false }) do
        local screen = swipe_screen()
        PageWipe.run(screen, new_page(), REGION, forward, PageWipe.SWEEPS.fast)
        assert(ops_of(screen) == "arm dir refresh arm", "got: " .. ops_of(screen))
        assert(screen.log[1].on == true, "the sweep was not armed")
        -- The same sense as the software reveal: forward comes in from the
        -- right, which is the driver's leftward sweep (true).
        assert(screen.log[2].left == forward,
            "the sweep runs the other way from the software wipe, forward=" .. tostring(forward))
        -- A screen may choose not to sweep a refresh (too small for it) and
        -- keep the request for a later one. Ours is spent either way.
        assert(screen.log[4].on == false,
            "the request outlived its refresh: a later one of anything could be swept")
    end
end)

t.test("sweep: a failed refresh leaves nothing armed for someone else's", function()
    local screen = swipe_screen()
    local inner = screen.refreshUI
    function screen:refreshUI(...)
        inner(self, ...)
        error("refresh failed")
    end
    local ok = pcall(PageWipe.run, screen, new_page(), REGION, true, PageWipe.SWEEPS.fast)
    assert(not ok, "the failure must reach the caller, which falls back to a plain refresh")
    local last = screen.log[#screen.log]
    assert(last.op == "arm" and last.on == false,
        "the sweep stayed armed: the next refresh of anything would be swept")
end)

t.test("sweep: a failed aim leaves nothing armed either, and nothing is refreshed", function()
    local screen = vertical_screen()
    function screen:setSwipeDirectionVertical() error("cannot aim") end
    local ok = pcall(PageWipe.sweep, screen, new_page(), REGION, "up")
    assert(not ok, "the failure must reach the caller")
    assert(ops_of(screen) == "arm arm", "got: " .. ops_of(screen))
    assert(screen.log[2].on == false, "the sweep stayed armed")
end)

-- sweep() is what both surfaces end in: run() for a page turn, sideways, and
-- the start menu directly, up or down.
-- The strip count sits in the same request on a Kindle-built screen. The
-- shelf and the start menu ask for their own, and the reader's comes back.
local function counting_screen()
    local screen = kindle_screen(0)
    local inner = screen.refreshUI
    function screen:refreshUI(...)
        inner(self, ...)
        self.log[#self.log].steps = self.update_data.swipe_data.steps
    end
    return screen
end

local function asked_strips(screen)
    local asked
    for _j, e in ipairs(screen.log) do if e.op == "refresh" then asked = e.steps end end
    return asked
end

t.test("sweep: each speed has its strip count, Slow the 24 the shelf was judged by", function()
    assert(PageWipe.SWEEP_STRIPS.fast == 6 and PageWipe.SWEEP_STRIPS.medium == 12
        and PageWipe.SWEEP_STRIPS.slow == 24, "a speed's strip count changed")
    for mode, strips in pairs(PageWipe.SWEEP_STRIPS) do
        local v = PageWipe.SWEEPS[mode]
        assert(PageWipe.isSweep(v) and v.strips == strips, mode .. ": not its sweep")
    end
    -- Counted out, not ipairs: a nil in the list would end the loop there.
    local not_sweeps = { n = 7, 5, 12, nil, false, "slow", {}, { strips = 24 } }
    local checked = 0
    for i = 1, not_sweeps.n do
        local v = not_sweeps[i]
        assert(not PageWipe.isSweep(v), "a non-sweep counted as one: " .. tostring(v))
        checked = checked + 1
    end
    assert(checked == 7, "only " .. checked .. " of the non-sweeps were checked")
end)

t.test("sweep: a Kindle-built screen is cut into the strips asked for, for this sweep only", function()
    for _i, way in ipairs({ "left", "right", "up", "down" }) do
        for _j, strips in ipairs({ 6, 24 }) do
            with_ffi(function()
                local screen = counting_screen()
                PageWipe.sweep(screen, new_page(), REGION, way, nil, strips)
                assert(asked_strips(screen) == strips,
                    ("%s: the refresh went out asking for %s strips, not %d"):format(way, tostring(asked_strips(screen)), strips))
                assert(screen.update_data.swipe_data.steps == 12,
                    ("%s: the reader's 12 did not come back (%s)"):format(way, tostring(screen.update_data.swipe_data.steps)))
            end)
        end
    end
    -- A sweep asking for no count leaves the reader's.
    with_ffi(function()
        local screen = counting_screen()
        PageWipe.sweep(screen, new_page(), REGION, "left")
        assert(asked_strips(screen) == 12, "a sweep with no count of its own changed the reader's")
    end)
    -- run() hands a page turn's sweep its speed's count.
    local screen = counting_screen()
    PageWipe.run(screen, new_page(), REGION, true, PageWipe.SWEEPS.slow)
    assert(asked_strips(screen) == 24, "a Slow turn went out asking for " .. tostring(asked_strips(screen)))
end)

t.test("sweep: the reader's strip count comes back after a failed refresh too", function()
    with_ffi(function()
        local screen = counting_screen()
        function screen:refreshUI() error("panel busy") end
        local ok = pcall(PageWipe.sweep, screen, new_page(), REGION, "left", nil, 24)
        assert(not ok, "the failure was swallowed")
        assert(screen.update_data.swipe_data.steps == 12, "a failed sweep left the count at "
            .. tostring(screen.update_data.swipe_data.steps))
    end)
end)

-- A screen that keeps no request of its own, with the device's call for the
-- count instead (Screen:setSwipeSteps, as the Kobo Libra Colour's patch has).
local function steps_screen()
    local screen = swipe_screen()
    function screen:setSwipeSteps(n) self.log[#self.log + 1] = { op = "steps", n = n } end
    return screen
end

t.test("sweep: a screen with a call for the count is told it, and told its own again after", function()
    local screen = steps_screen()
    PageWipe.sweep(screen, new_page(), REGION, "left", nil, 24)
    assert(ops_of(screen) == "arm dir steps refresh steps arm", "got: " .. ops_of(screen))
    assert(screen.log[3].n == 24 and screen.log[5].n == nil, "the count went wrong")
    -- After a failed refresh too.
    screen = steps_screen()
    local inner = screen.refreshUI
    function screen:refreshUI(...) inner(self, ...); error("panel busy") end
    assert(not pcall(PageWipe.sweep, screen, new_page(), REGION, "left", nil, 6))
    assert(ops_of(screen) == "arm dir steps refresh steps arm", "got: " .. ops_of(screen))
    assert(screen.log[5].n == nil, "a failed sweep left the device's count changed")
    -- Asked for no count, it is not called at all.
    screen = steps_screen()
    PageWipe.sweep(screen, new_page(), REGION, "left")
    assert(ops_of(screen) == "arm dir refresh arm", "got: " .. ops_of(screen))
    -- A Kindle-built screen with one too is written, not called.
    with_ffi(function()
        local k = counting_screen()
        function k:setSwipeSteps(n) self.log[#self.log + 1] = { op = "steps", n = n } end
        PageWipe.sweep(k, new_page(), REGION, "left", nil, 24)
        assert(ops_of(k) == "arm dir refresh arm" and asked_strips(k) == 24, "got: " .. ops_of(k))
    end)
end)

t.test("sweep: a screen with no request of that shape is never written to", function()
    -- A Kobo's update structure has no swipe_data (indexing a C struct for a
    -- missing field throws), an Android screen has no update_data at all.
    local throwing = setmetatable({}, { __index = function(_, k) error("no member named " .. k) end })
    for _i, update_data in ipairs({ false, throwing, { swipe_data = {} } }) do
        local screen = swipe_screen()
        if update_data then screen.update_data = update_data end
        PageWipe.sweep(screen, new_page(), REGION, "left", nil, 24)
        local is_ops = ops_of(screen)
        assert(is_ops == "arm dir refresh arm", "the sweep went differently: " .. is_ops)
        if type(update_data) == "table" and rawget(update_data, "swipe_data") then
            assert(next(update_data.swipe_data) == nil, "a count was written where there was none")
        end
    end
end)

-- ── the strong sweep (Anti-ghosting) ──────────────────────────────────────
-- A screen that can be told to drive every pixel for one sweep
-- (Screen:setSwipeStrong), noting each time it is told and what the next
-- refresh went out under.
local function strong_screen()
    local screen = swipe_screen()
    screen.strong = false
    function screen:setSwipeStrong(on)
        self.log[#self.log + 1] = { op = on and "strong" or "light" }
        self.strong = on
    end
    local inner = screen.refreshUI
    function screen:refreshUI(...)
        inner(self, ...)
        self.log[#self.log].strong = self.strong
    end
    return screen
end

t.test("strong: a screen that can be told is told every pixel, before the refresh", function()
    local screen = strong_screen()
    PageWipe.sweep(screen, new_page(), REGION, "left", { dither = false })
    assert(ops_of(screen) == "strong arm dir refresh arm", "got: " .. ops_of(screen))
    assert(screen.log[4].strong == true, "the strong sweep went out light")
    -- The device puts it back by itself: nothing here undoes it after.
end)

t.test("strong: a strong sweep that fails puts the light sweep back itself", function()
    -- The device puts strong back once a sweep is done, and none went out.
    local function fails(how)
        local screen = strong_screen()
        how(screen)
        local ok = pcall(PageWipe.sweep, screen, new_page(), REGION, "left", { dither = false })
        assert(not ok, "the failure was swallowed")
        assert(screen.strong == false, "a failed strong sweep left every pixel driven: " .. ops_of(screen))
        local last = screen.log[#screen.log]
        assert(last.op == "arm" and last.on == false, "the sweep stayed armed: " .. ops_of(screen))
        return ops_of(screen)
    end
    -- The refresh fails.
    local got = fails(function(screen)
        local inner = screen.refreshUI
        function screen:refreshUI(...) inner(self, ...); error("panel busy") end
    end)
    assert(got == "strong arm dir refresh light arm", "got: " .. got)
    -- The aim fails.
    got = fails(function(screen) function screen:setSwipeDirection() error("cannot aim") end end)
    assert(got == "strong arm light arm", "got: " .. got)
    -- The screen refuses to arm.
    got = fails(function(screen)
        function screen:setSwipeAnimations(on)
            if on then error("cannot arm") end
            self.log[#self.log + 1] = { op = "arm", on = on }
        end
    end)
    assert(got == "strong light arm", "got: " .. got)
    -- A light sweep that fails has nothing to put back beyond its own ask.
    local screen = strong_screen()
    function screen:setSwipeDirection() error("cannot aim") end
    assert(not pcall(PageWipe.sweep, screen, new_page(), REGION, "left"))
    assert(ops_of(screen) == "light arm arm", "got: " .. ops_of(screen))
end)

t.test("strong: every light sweep asks for the light one first", function()
    local screen = strong_screen()
    PageWipe.sweep(screen, new_page(), REGION, "left", { dither = false })
    PageWipe.sweep(screen, new_page(), REGION, "right")
    assert(ops_of(screen) == "strong arm dir refresh arm light arm dir refresh arm", "got: " .. ops_of(screen))
    assert(screen.log[#screen.log - 1].strong == false, "the light sweep went out with every pixel driven")
end)

t.test("strong: a call that fails leaves the sweep to go out as the device has it", function()
    local screen = swipe_screen()
    function screen:setSwipeStrong() error("no switch") end
    PageWipe.sweep(screen, new_page(), REGION, "left", { dither = false })
    assert(ops_of(screen) == "arm dir refresh arm", "the sweep went differently: " .. ops_of(screen))
end)

t.test("strong: nothing to tell (a stock driver): the sweep is sent as any other", function()
    local screen = swipe_screen()
    PageWipe.sweep(screen, new_page(), REGION, "left", { dither = true })
    assert(ops_of(screen) == "arm dir refresh arm", "the sweep went differently: " .. ops_of(screen))
end)

t.test("strong: a screen whose sweep keeps the waveform gets a flashing refresh, dither and all", function()
    local screen = strong_screen()
    screen.swipe_keeps_waveform = true
    function screen:refreshFull(x, y, w, h, dither)
        self.log[#self.log + 1] = { op = "flash", x = x, y = y, w = w, h = h, dither = dither }
    end
    assert(PageWipe.strongFlashes(screen), "the screen is not seen to flash")
    PageWipe.sweep(screen, new_page(), REGION, "left", { dither = true })
    assert(ops_of(screen) == "arm dir flash arm", "the sweep went differently: " .. ops_of(screen))
    local f = screen.log[3]
    assert(f.x == REGION.x and f.y == REGION.y and f.w == REGION.w and f.h == REGION.h, "the flash is not the region")
    assert(f.dither == true, "the colour flash's dither was lost")
    -- Its light sweep is the ordinary one.
    PageWipe.sweep(screen, new_page(), REGION, "left")
    assert(screen.log[#screen.log - 1].op == "refresh", "the light sweep flashed")
    -- A Kindle-built screen is not one of them.
    assert(not PageWipe.strongFlashes(swipe_screen()), "a plain screen is seen to flash")
end)

t.test("strong: run() hands a page turn's strong pass on to the sweep", function()
    -- Told every pixel, on a screen that can be told.
    local screen = strong_screen()
    PageWipe.run(screen, new_page(), REGION, true, PageWipe.SWEEPS.fast, { dither = false })
    assert(ops_of(screen) == "strong arm dir refresh arm", "got: " .. ops_of(screen))
    assert(screen.log[4].strong == true, "the page turn's strong pass went out light")
    -- A flashing refresh, dither and all, on one whose sweep keeps the waveform.
    screen = strong_screen()
    screen.swipe_keeps_waveform = true
    function screen:refreshFull(x, y, w, h, dither)
        self.log[#self.log + 1] = { op = "flash", dither = dither }
    end
    PageWipe.run(screen, new_page(), REGION, false, PageWipe.SWEEPS.fast, { dither = true })
    assert(ops_of(screen) == "arm dir flash arm", "got: " .. ops_of(screen))
    assert(screen.log[2].left == false and screen.log[3].dither == true, "the strong pass lost its way or its dither")
end)

-- The plugin loads nothing into a device and touches no file of its own: what
-- a device announces on its screen object is all it goes by.
t.test("the page wipe loads no kernel module and touches no file", function()
    local f = assert(io.open("lib/bookshelf_page_wipe.lua"))
    local src = f:read("*a"); f:close()
    local code = src:gsub("%-%-[^\n]*", "")
    for _i, call in ipairs({ "io.open", "io.popen", "io.lines", "io.output", "os.execute",
                             "os.remove", "os.rename", "require(\"lfs\")", "require(\"libs/libkoreader-lfs\")" }) do
        assert(not code:find(call, 1, true), "the page wipe calls " .. call)
    end
    for _i, word in ipairs({ "insmod", "rmmod", "modprobe", ".ko\"", ".ko'" }) do
        assert(not src:lower():find(word, 1, true), "the page wipe loads a kernel module: " .. word)
    end
end)

t.test("sweep: sideways is aimed with KOReader's own call, left for a forward turn", function()
    for way, left in pairs({ left = true, right = false }) do
        -- A screen that could be aimed up and down as well: it is not asked.
        local screen = vertical_screen()
        PageWipe.sweep(screen, new_page(), REGION, way)
        assert(ops_of(screen) == "arm dir refresh arm", way .. " got: " .. ops_of(screen))
        assert(screen.log[2].left == left, way .. " was aimed the other way")
    end
end)

t.test("sweep: up and down go to the screen's own call for them, the whole picture in place", function()
    for way, down in pairs({ down = true, up = false }) do
        local screen = vertical_screen()
        yields = 0
        PageWipe.sweep(screen, new_page(), REGION, way)
        assert(ops_of(screen) == "arm vdir refresh arm", way .. " got: " .. ops_of(screen))
        assert(screen.log[1].on == true and screen.log[4].on == false)
        assert(screen.log[2].down == down, way .. " was aimed the other way")
        local r = screen.log[3]
        assert(r.x == REGION.x and r.y == REGION.y and r.w == REGION.w and r.h == REGION.h,
            "the refresh is not the region")
        assert(r.frame == string.rep("N", REGION.w),
            "the driver was asked to sweep a picture that is not all there: " .. r.frame)
        assert(yields == 0, "the driver paces its own sweep; nothing to yield for")
        assert(row(screen.bb, 0, 0, W) == string.rep("O", W), "row above region changed")
        assert(row(screen.bb, H - 1, 0, W) == string.rep("O", W), "row below region changed")
    end
end)

t.test("sweep: a Kindle-built screen is aimed up and down where its left and right are kept", function()
    -- What the driver is told for each way at each rotation: KOReader's own
    -- table for a turned screen, a row per rotation, in its order L R D U
    -- (ffi/framebuffer_mxcfb.lua, _MTK_SetSwipeDirection). The left and right
    -- columns are what its setSwipeDirection writes; down and up are ours.
    local TURNED = { [0] = { 2, 3, 0, 1 }, [1] = { 0, 1, 3, 2 }, [2] = { 3, 2, 1, 0 }, [3] = { 1, 0, 2, 3 } }
    with_ffi(function()
        for rotation = 0, 3 do
            for way, column in pairs({ down = 3, up = 4 }) do
                local screen = kindle_screen(rotation)
                PageWipe.sweep(screen, new_page(), REGION, way)
                assert(ops_of(screen) == "arm refresh arm", way .. " got: " .. ops_of(screen))
                local r = screen.log[2]
                assert(r.direction == TURNED[rotation][column],
                    ("rotation %d, %s: the driver was told %s, wanted %d")
                        :format(rotation, way, tostring(r.direction), TURNED[rotation][column]))
                assert(r.frame == string.rep("N", REGION.w), "swept a picture that is not all there")
            end
        end
        -- A rotation nobody has heard of is read as upright, not as an error.
        local screen = kindle_screen(7)
        PageWipe.sweep(screen, new_page(), REGION, "down")
        assert(screen.log[2].direction == MTK.MTK_SWIPE_DOWN)
    end)
end)

t.test("sweep: a screen with its own call for up and down is asked, not written to", function()
    with_ffi(function()
        local screen = kindle_screen(0)
        function screen:setSwipeDirectionVertical(down)
            self.log[#self.log + 1] = { op = "vdir", down = down }
        end
        PageWipe.sweep(screen, new_page(), REGION, "up")
        assert(ops_of(screen) == "arm vdir refresh arm", "got: " .. ops_of(screen))
        assert(screen.update_data.swipe_data.direction == MTK.MTK_SWIPE_LEFT,
            "the aim was written behind the back of the screen's own call")
    end)
end)

t.test("sweep: a way the screen cannot be aimed is refused before anything is drawn", function()
    local function refused(screen, way)
        local ok = pcall(PageWipe.sweep, screen, new_page(), REGION, way)
        assert(not ok, tostring(way) .. " was not refused")
        assert(#screen.log == 0, tostring(way) .. ": the screen was asked for " .. ops_of(screen))
        for y = 0, H - 1 do
            assert(row(screen.bb, y, 0, W) == string.rep("O", W),
                tostring(way) .. ": the picture went on screen with nothing to show it")
        end
    end
    -- KOReader's two calls and nothing else: sideways only.
    refused(swipe_screen(), "up"); refused(swipe_screen(), "down")
    -- No such way.
    refused(vertical_screen(), "sideways"); refused(vertical_screen(), nil)
    refused(vertical_screen(), true)
    with_ffi(function()
        -- The driver's values without anywhere to put them.
        refused(swipe_screen(), "up")
        local screen = swipe_screen()
        screen.update_data = { swipe_data = {} }      -- another driver's update
        refused(screen, "down")
    end)
    -- Somewhere to put them without the driver's values (not this driver).
    refused(kindle_screen(0), "up")
end)

t.test("a step count still runs the software wipe on a screen that can sweep", function()
    local screen = swipe_screen()
    PageWipe.run(screen, new_page(), REGION, true, 5)
    local refreshes = 0
    for _i, e in ipairs(screen.log) do
        assert(e.op == "refresh", "the software wipe touched the driver's sweep: " .. e.op)
        refreshes = refreshes + 1
    end
    assert(refreshes == 5, "expected 5 strip refreshes, got " .. refreshes)
end)

-- ── which animation a setting resolves to ──────────────────────────────────
-- A device that can sweep (light or stock), or none, and a reset between.
local SweepDevice = dofile("tests/_sweep_device.lua")(Device, stored, PageWipe)
local can_sweep, can_sweep_light = SweepDevice.can_sweep, SweepDevice.can_sweep_light
local reset, sweep_of = SweepDevice.reset, SweepDevice.strips_of

t.test("the speeds resolve to their step counts, Off and LCD to nothing", function()
    reset()
    assert(PageWipe.resolveSteps() == 5, "the default is Fast")
    stored.shelf_page_animation = "medium"
    assert(PageWipe.resolveSteps() == 8)
    stored.shelf_page_animation = "slow"
    assert(PageWipe.resolveSteps() == 16)
    stored.shelf_page_animation = "off"
    assert(PageWipe.resolveSteps() == nil)
    stored.shelf_page_animation = "fast"
    Device.hasEinkScreen = function() return false end
    assert(PageWipe.resolveSteps() == nil, "nothing to animate on an LCD")
    reset()
end)

t.test("a stock sweep (no announcement) leaves the speeds on the wipe", function()
    -- Stock, a driver's sweep drives every pixel: a dark wave over covers.
    reset(); can_sweep()
    for mode, steps in pairs(PageWipe.STEPS) do
        stored.shelf_page_animation = mode
        assert(PageWipe.resolveSteps() == steps, mode .. " left the wipe on a stock sweep")
    end
    reset()
end)

t.test("an announced light sweep plays every speed, cut into the speed's strips", function()
    reset(); can_sweep_light()
    for mode, strips in pairs(PageWipe.SWEEP_STRIPS) do
        stored.shelf_page_animation = mode
        local got = PageWipe.resolveSteps()
        assert(sweep_of(got) == strips, mode .. ": got " .. tostring(got))
        assert(type(got) ~= "number", "what run() takes in place of a step count must not be one")
    end
    assert(PageWipe.sweepOn() == true)
    stored.shelf_page_animation = "off"
    assert(PageWipe.resolveSteps() == nil, "Off is off with a light sweep too")
    -- The announcement alone chooses it: there is no setting.
    reset(); can_sweep({ swipe_changed_only = true })
    assert(PageWipe.sweepOn() == true, "the announcement did not choose the sweep")
    -- Switched off: the wipe, the strong pass included, as without the patch.
    stored.page_sweep_off = true
    stored.shelf_page_animation = "fast"
    assert(PageWipe.sweepOn() == false, "switched off, the sweep still played")
    assert(PageWipe.resolveSteps() == 5)
    assert(PageWipe.resolveStrong() == nil, "switched off, the flash was still swept")
    stored.page_sweep_off = nil
    assert(PageWipe.sweepOn() == true)
    -- A stock sweep is never used, whatever was stored before.
    reset(); can_sweep(); stored.page_sweep = true
    assert(PageWipe.resolveSteps() == 5, "a stock sweep was played")
    assert(PageWipe.sweepOn() == false)
    reset()
end)

t.test("the wipe's step count is never a sweep, whatever the device", function()
    local devices = {
        function() end, function() can_sweep() end, function() can_sweep_light() end,
        function() can_sweep_light({ setSwipeDirectionVertical = function() end }) end,
    }
    for i, setup in ipairs(devices) do
        for mode, steps in pairs(PageWipe.STEPS) do
            reset(); setup()
            stored.shelf_page_animation, stored.start_menu_animation = mode, mode
            assert(PageWipe.resolveWipeSteps() == steps, ("device %d, %s: got %s"):format(i, mode,
                tostring(PageWipe.resolveWipeSteps())))
            assert(PageWipe.resolveWipeSteps("start_menu_animation") == steps)
        end
        reset(); setup()
        stored.shelf_page_animation = "off"
        assert(PageWipe.resolveWipeSteps() == nil, "Off is off")
        stored.shelf_page_animation = "hardware"
        assert(PageWipe.resolveWipeSteps() == PageWipe.STEPS.slow, "a Hardware stored before is Slow")
        stored.shelf_page_animation = "fast"
        Device.hasEinkScreen = function() return false end
        assert(PageWipe.resolveWipeSteps() == nil, "nothing to animate on an LCD")
    end
    reset()
end)

t.test("a Hardware stored before reads as Slow, swept or wiped", function()
    reset()
    stored.shelf_page_animation = "hardware"
    assert(PageWipe.resolveSteps() == PageWipe.STEPS.slow, "no sweep: the Slow wipe")
    can_sweep()
    assert(PageWipe.resolveSteps() == PageWipe.STEPS.slow, "a stock sweep: the Slow wipe")
    can_sweep_light()
    assert(sweep_of(PageWipe.resolveSteps()) == 24, "a light sweep: the Slow sweep")
    stored.start_menu_animation = "hardware"
    can_sweep_light({ setSwipeDirectionVertical = function() end })
    assert(sweep_of(PageWipe.resolveSteps("start_menu_animation")) == 24)
    reset()
end)

t.test("the announcement without a sweep to play it is the wipe", function()
    local function wipes(what)
        stored.shelf_page_animation = "fast"
        assert(PageWipe.resolveSteps() == 5, what)
        assert(PageWipe.resolveStrong() == nil, what .. " (strong)")
    end
    reset(); Device.screen = { swipe_changed_only = true }; stored.page_sweep = true
    wipes("no capability")
    can_sweep_light(); Device.canDoSwipeAnimation = function() return false end
    wipes("capability false")
    can_sweep_light(); Device.screen.setSwipeDirection = nil
    wipes("no setSwipeDirection")
    can_sweep_light(); Device.screen.setSwipeAnimations = nil
    wipes("no setSwipeAnimations")
    reset()
end)

t.test("KOReader's do-nothing base calls are no sweep, whatever the capability says", function()
    reset(); can_sweep_light()
    local base = { setSwipeAnimations = function() end, setSwipeDirection = function() end }
    package.loaded["ffi/framebuffer"] = base
    Device.screen.setSwipeAnimations = base.setSwipeAnimations
    assert(PageWipe.hardwareOffered() == false, "the base stub was taken for a sweep")
    stored.shelf_page_animation = "slow"
    assert(PageWipe.resolveSteps() == 16)
    assert(PageWipe.resolveStrong() == nil)
    -- A screen with its own call (a Kindle's, the Libra Colour patch's) is one.
    Device.screen.setSwipeAnimations = function() end
    assert(PageWipe.hardwareOffered() == true)
    assert(sweep_of(PageWipe.resolveSteps()) == 24)
    reset()
end)

t.test("night mode keeps the wipe, by either night flag", function()
    reset(); can_sweep_light({ getHWNightmode = function() return true end })
    assert(PageWipe.hardwareOffered() == true, "night mode is a state, not the device")
    assert(PageWipe.hardwareReady() == false)
    assert(PageWipe.sweepOn() == false)
    assert(PageWipe.resolveSteps() == 5, "the driver's night mode")
    assert(PageWipe.resolveStrong() == nil)
    reset(); can_sweep_light({ night_mode = true })
    assert(PageWipe.resolveSteps() == 5, "KOReader's night mode")
    assert(PageWipe.resolveStrong() == nil)
    -- A screen with no night-mode getter at all is a day screen.
    reset(); can_sweep_light(); Device.screen.getHWNightmode = nil
    assert(sweep_of(PageWipe.resolveSteps()) == 6)
    reset()
end)

t.test("the strong pass: a page turn's sweep wherever one can be played, stock or announced, at the speed's strips", function()
    for _i, light in ipairs({ false, true }) do
        reset(); can_sweep(nil, light)
        for mode, strips in pairs(PageWipe.SWEEP_STRIPS) do
            stored.shelf_page_animation = mode
            assert(sweep_of(PageWipe.resolveStrong()) == strips,
                ("%s, light=%s: got %s"):format(mode, tostring(light), tostring(PageWipe.resolveStrong())))
        end
        stored.shelf_page_animation = "off"
        assert(PageWipe.resolveStrong() == nil, "Off is off")
        stored.shelf_page_animation = "fast"
        Device.hasEinkScreen = function() return false end
        assert(PageWipe.resolveStrong() == nil, "nothing to sweep on an LCD")
    end
    -- A stock sweep in night mode, or none at all: no strong sweep.
    reset(); can_sweep({ night_mode = true })
    assert(PageWipe.resolveStrong() == nil, "a stock sweep in night mode")
    reset()
    assert(PageWipe.resolveStrong() == nil)
    reset()
end)

-- The start menu opens up or down, which KOReader's two calls cannot aim: its
-- setting resolves to the sweep only on a screen that can be aimed that way.
t.test("the start menu's setting resolves to the sweep only where the screen can be aimed up and down", function()
    -- Sideways only: the page turn has the sweep, the start menu its wipe.
    reset(); can_sweep_light()
    stored.shelf_page_animation, stored.start_menu_animation = "slow", "slow"
    assert(PageWipe.hardwareOffered("start_menu_animation") == false)
    assert(sweep_of(PageWipe.resolveSteps()) == 24)
    assert(PageWipe.resolveSteps("start_menu_animation") == PageWipe.STEPS.slow,
        "the start menu was handed " .. tostring(PageWipe.resolveSteps("start_menu_animation")))
    assert(PageWipe.resolveStrong("start_menu_animation") == nil)
    -- A call of its own for up and down.
    reset(); can_sweep_light({ setSwipeDirectionVertical = function() end })
    stored.start_menu_animation = "medium"
    assert(sweep_of(PageWipe.resolveSteps("start_menu_animation")) == 12)
    assert(sweep_of(PageWipe.resolveSteps()) == 6, "one surface's choice reached the other")
    -- Built the way KOReader's Kindle framebuffer is.
    reset(); can_sweep_light({ update_data = { swipe_data = { direction = MTK.MTK_SWIPE_RIGHT } } })
    stored.start_menu_animation = "fast"
    with_ffi(function()
        assert(PageWipe.hardwareOffered("start_menu_animation") == true)
        assert(sweep_of(PageWipe.resolveSteps("start_menu_animation")) == 6)
        assert(sweep_of(PageWipe.resolveStrong("start_menu_animation")) == 6)
        assert(Device.screen.update_data.swipe_data.direction == MTK.MTK_SWIPE_RIGHT,
            "asking whether the screen can be aimed moved its aim")
    end)
    -- The same screen without the driver's values is not that driver's.
    assert(PageWipe.hardwareOffered("start_menu_animation") == false)
    assert(PageWipe.resolveSteps("start_menu_animation") == PageWipe.STEPS.fast)
    -- Stock (no announcement): the wipe, the strong pass included (a stock
    -- sweep carries only a page turn's flash).
    reset(); can_sweep({ setSwipeDirectionVertical = function() end })
    stored.start_menu_animation = "fast"
    assert(PageWipe.resolveSteps("start_menu_animation") == PageWipe.STEPS.fast)
    assert(PageWipe.resolveStrong("start_menu_animation") == nil)
    reset()
end)

t.test("the start menu's sweep needs the capability too, and waits out night mode", function()
    local vertical = { setSwipeDirectionVertical = function() end }
    reset(); can_sweep_light(vertical); Device.canDoSwipeAnimation = function() return false end
    assert(PageWipe.resolveSteps("start_menu_animation") == PageWipe.STEPS.fast)
    reset(); can_sweep_light(vertical); Device.screen.setSwipeAnimations = nil
    assert(PageWipe.resolveSteps("start_menu_animation") == PageWipe.STEPS.fast)
    for _i, night in ipairs({ { night_mode = true }, { getHWNightmode = function() return true end } }) do
        reset(); can_sweep_light(vertical)
        for k, v in pairs(night) do Device.screen[k] = v end
        assert(PageWipe.hardwareOffered("start_menu_animation") == true)
        assert(PageWipe.resolveSteps("start_menu_animation") == PageWipe.STEPS.fast)
        assert(PageWipe.resolveStrong("start_menu_animation") == nil)
    end
    reset()
end)


-- ── full screen shelves: the wipe up and down ─────────────────────────────
-- A column of the region read top to bottom, e.g. "OOONNN".
local function column(bb, x, y0, h)
    local out = {}
    for y = y0, y0 + h - 1 do out[#out + 1] = bb.px[y][x] end
    return table.concat(out)
end

for _, up in ipairs({ true, false }) do
    t.test(("the vertical wipe reveals %s, a row band at a time"):format(up and "upward" or "downward"), function()
        local screen = { bb = make_bb(W, H, "O") }
        local frames, rects = {}, {}
        function screen:refreshUI(x, y, w, h)
            rects[#rects + 1] = { x = x, y = y, w = w, h = h }
            frames[#frames + 1] = column(self.bb, REGION.x, REGION.y, REGION.h)
        end
        local steps = 3
        PageWipe.runVertical(screen, new_page(), REGION, up, steps)
        for i = 1, steps do
            local d = math.floor(REGION.h * i / steps)
            local want = up and (string.rep("O", REGION.h - d) .. string.rep("N", d))
                or (string.rep("N", d) .. string.rep("O", REGION.h - d))
            assert(frames[i] == want, ("frame %d want %s got %s"):format(i, want, frames[i]))
            if i < steps then
                local r = rects[i]
                assert(r.x == REGION.x and r.w == REGION.w, "a strip is not the region's width")
                assert(r.h == d - math.floor(REGION.h * (i - 1) / steps), "a strip is not the band revealed")
            end
        end
        -- Lands whole, and keeps to the region.
        for y = REGION.y, REGION.y + REGION.h - 1 do
            assert(row(screen.bb, y, REGION.x, REGION.w) == string.rep("N", REGION.w))
        end
        assert(row(screen.bb, 0, 0, W) == string.rep("O", W), "row above the region changed")
        assert(row(screen.bb, H - 1, 0, W) == string.rep("O", W), "row below the region changed")
        assert(row(screen.bb, REGION.y, 0, REGION.x) == string.rep("O", REGION.x), "left margin changed")
    end)
end

t.test("full screen shelves sweep up and down only where the panel can be aimed that way", function()
    reset(); can_sweep_light()
    assert(PageWipe.hardwareOffered("full_screen_animation") == false,
        "offered on a screen that cannot be aimed up or down")
    assert(PageWipe.resolveSteps("full_screen_animation") == PageWipe.STEPS.medium,
        "not the software wipe at Normal by default")
    reset(); can_sweep_light({ setSwipeDirectionVertical = function() end })
    assert(PageWipe.hardwareOffered("full_screen_animation") == true)
    assert(sweep_of(PageWipe.resolveSteps("full_screen_animation")) == PageWipe.SWEEP_STRIPS.medium,
        "the sweep at Normal by default")
    reset()
end)

t.test("a vertical sweep is aimed the way the front travels", function()
    for _, up in ipairs({ true, false }) do
        local screen = vertical_screen()
        PageWipe.runVertical(screen, new_page(), REGION, up, PageWipe.SWEEPS.medium)
        local aimed
        for _i, e in ipairs(screen.log) do if e.op == "vdir" then aimed = e.down end end
        assert(aimed == not up, "aimed the wrong way, up=" .. tostring(up))
    end
end)


t.test("KOReader's waits on the driver are lifted only while the strips go out", function()
    for _, strong in ipairs({ false, true }) do
        local wait = function() end
        local class = { mech_wait_update_complete = wait }
        local screen = setmetatable({ bb = make_bb(W, H, "O"), wait_for_submission_after = true },
            { __index = class })
        local seen = {}
        local function note(kind)
            seen[#seen + 1] = { after = screen.wait_for_submission_after,
                complete = screen.mech_wait_update_complete, kind = kind }
        end
        function screen:refreshUI() note("ui") end
        function screen:refreshFull() note("flash") end
        PageWipe.run(screen, new_page(), REGION, true, 3, strong and { dither = true } or nil)
        assert(#seen == 3, "strips sent: " .. #seen)
        for _i, e in ipairs(seen) do
            assert(e.after == false, "a strip waited for its submission")
            if strong then
                assert(e.complete == false, "a flashing strip waited for the last to finish")
            else
                assert(e.complete == wait, "a quiet wipe lifted the wait for flashes")
            end
        end
        assert(screen.wait_for_submission_after == true, "the submission wait was not put back")
        assert(rawget(screen, "mech_wait_update_complete") == nil
            and screen.mech_wait_update_complete == wait, "the inherited wait was not left inherited")
    end
    -- Put back even when a strip fails.
    local screen = { bb = make_bb(W, H, "O"), wait_for_submission_after = true }
    function screen:refreshUI() error("driver said no") end
    assert(not pcall(PageWipe.run, screen, new_page(), REGION, true, 3))
    assert(screen.wait_for_submission_after == true, "a failing wipe left the wait lifted")
end)


t.test("a wipe in flashes reaches a pixel into the strip sent before only, and rounds only its outer edges", function()
    for _, case in ipairs({ { vertical = false, far = true }, { vertical = false, far = false },
                            { vertical = true, far = true }, { vertical = true, far = false } }) do
        local BW, BH = 200, 120
        local region = { x = 3, y = 5, w = 190, h = 110 }
        local screen = { bb = make_bb(BW, BH, "O"), alignment_constraint = 16, dither_alignment_constraint = 16 }
        local rects, ui = {}, 0
        function screen:refreshFull(x, y, w, h, d)
            -- KOReader's own rounding is off while the strips go out.
            assert(not screen.alignment_constraint and not screen.dither_alignment_constraint,
                "a strip went out with KOReader's rounding on")
            rects[#rects + 1] = { x = x, y = y, w = w, h = h, d = d }
        end
        function screen:refreshUI() ui = ui + 1 end
        local new_bb = make_bb(BW, BH, "N")
        if case.vertical then
            PageWipe.runVertical(screen, new_bb, region, case.far, 7, { dither = true })
        else
            PageWipe.run(screen, new_bb, region, case.far, 7, { dither = true })
        end
        assert(screen.alignment_constraint == 16 and screen.dither_alignment_constraint == 16,
            "KOReader's rounding was not put back")
        assert(ui == 0, "something besides the strips was refreshed")
        local spans = {}
        for _i, r in ipairs(rects) do
            assert(r.d == true, "a strip lost the flash's dither")
            local a0 = case.vertical and r.y or r.x
            local a1 = a0 + (case.vertical and r.h or r.w)
            local b0 = case.vertical and r.x or r.y
            local b1 = b0 + (case.vertical and r.w or r.h)
            -- Across the wipe: the region rounded out to the grid.
            assert(b0 % 16 == 0 and b1 % 16 == 0, "a strip's breadth is not rounded out")
            spans[#spans + 1] = { a0, a1 }
        end
        table.sort(spans, function(p, q) return p[1] < q[1] end)
        assert(#spans >= 5, "the grid swallowed the strips: " .. #spans)
        -- Outer edges rounded out; every seam on the grid, and the strip sent
        -- later reaching one pixel past it into the one sent before it, so
        -- the overlap always lies inside a strip already playing.
        assert(spans[1][1] % 16 == 0 and spans[#spans][2] % 16 == 0, "an outer edge is not rounded out")
        local first = case.vertical and region.y or region.x
        local last = first + (case.vertical and region.h or region.w)
        assert(spans[1][1] <= first and spans[#spans][2] >= last, "the strips do not cover the region")
        for i = 2, #spans do
            -- from_far: strips go out high to low, so the lower strip (sent
            -- later) reaches up one pixel. Otherwise low to high, and the
            -- higher strip (sent later) reaches down one pixel.
            local seam = case.far and spans[i][1] or (spans[i][1] + 1)
            if case.far then
                assert(spans[i - 1][2] == seam + 1, ("strips meet wrongly at %d"):format(seam))
            else
                assert(spans[i - 1][2] == seam, ("strips meet wrongly at %d"):format(seam))
            end
            assert(seam % 16 == 0, ("a seam at %d is off the 16 px grid"):format(seam))
        end
    end
end)


t.done()
