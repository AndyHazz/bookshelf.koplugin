--[[--
Software page-turn "wipe" animation for shelf pagination.

Reveals an incoming page over the outgoing one strip-by-strip within a region,
issuing a refresh per strip so it plays out as visible motion: grayscale
("ui"), or on a greyscale MTK Kindle a light REAGL partial update (quietStrip).

THE SCREEN ITSELF HOLDS THE OUTGOING PAGE. Only the incoming one is passed in,
in the screen's own coordinate space, and each frame blits the next strip of it
over what is already there. There is no copy of the outgoing page at all.

This used to copy BOTH pages out of the framebuffer first, because the caller
painted the new page into the screen and so destroyed the old one. Those copies
were pure loss: framebuffer reads run at ~30MB/s uncached, and they landed
squarely in the gap between the gesture and the first pixel moving. Painting
the new page into an offscreen buffer instead leaves the outgoing one intact on
screen, and is FASTER than painting into the framebuffer besides. Measured on a
PW5: 101ms paint + two 41ms copies = 183ms, against 79ms for the offscreen
paint alone. The offscreen frame was verified byte-identical to the
framebuffer one.

E-INK ONLY. The effect exists because each `refreshUI` triggers a slow,
individually visible EPDC panel update; the `yieldToEPDC` between strips
paces them. On an LCD/OLED those refreshes complete in microseconds and get
coalesced into a single frame, so nothing is seen. Callers MUST gate on
`Device:hasEinkScreen()` and skip this entirely otherwise (it would be pure
wasted work).

THE PANEL'S OWN SWEEP. Some panel drivers can sweep a single update across the
screen by themselves, timed frame by frame in the driver, and KOReader exposes
that for its reader's page turns (`Device:canDoSwipeAnimation()`,
`Screen:setSwipeAnimations`, `Screen:setSwipeDirection`). It is played only
where a start-up patch has changed the driver and says so
(Screen.swipe_changed_only, below): there it plays every animation, with no
setting (`sweepOn`). A stock driver's sweep (a Kindle's) drives every pixel of
every strip, harsher than the wipe, and that device wipes like any other: the
same shelf for everyone without the patch (maintainer). Fast, Normal and
Smooth play the sweep, cut into SWEEP_STRIPS for the speed: `resolveSteps` hands back one of PageWipe.SWEEPS in
place of a step count (`PageWipe.isSweep` tells them apart). `run` given that
puts the whole incoming page on screen and sends ONE flagged refresh instead of
a strip per frame; the page turn passes whatever `resolveSteps` gave it
straight to it. The shelf bar's paging keeps the wipe (`resolveWipeSteps`).
The start menu steps its own reveal, so it tests for the sweep itself and
calls `sweep` with the way its panel opens or closes (up or down).

Where the sweep is played, a turn due a flash under Anti-ghosting is swept as
the strong pass (`resolveStrong`): the animation stays and the sweep clears
the ghosts. A stock sweep plays that pass too, for page turns only (it is
what a stock sweep already is). Elsewhere the wipe carries the flash, every
strip a flash.

WHAT A DEVICE ANNOUNCES. A device whose driver has been changed (by a KOReader
start-up patch of its own: none of this ships with the plugin, and nothing here
loads or names a module) says so on its screen object. Every one is optional,
and read only where the sweep can be played (`hardwareReady`):

  Screen.swipe_changed_only   true: this screen's sweep drives only the pixels
                              that change. Nothing here reads it: the choice
                              is the reader's either way.
  Screen:setSwipeStrong(on)   on = true: the next sweep drives every pixel (the
                              strong pass). The device puts it back by itself
                              once that sweep is done; on = false puts it back
                              now, and costs nothing when it already is.
  Screen:setSwipeSteps(n)     the strips the next sweeps are cut into, n = nil
                              for the device's own count again. Only asked of a
                              screen that keeps no request of its own (a
                              Kindle's is written directly, see sweepRequest).
  Screen.swipe_keeps_waveform true: the sweep keeps the refresh's own waveform,
                              so a strong sweep goes out as a flashing refresh
                              and rolls across as a flash.
]]--

local UIManager = require("ui/uimanager")
local Device = require("device")
local BookshelfSettings = require("lib/bookshelf_settings_store")

local PageWipe = {}

-- Mode -> step count. More steps = smoother but slower (each step is a
-- physical e-ink refresh). "off" is handled by the caller (no call).
PageWipe.STEPS = { fast = 5, medium = 8, slow = 16 }

-- A value the settings once had for the panel's own sweep (never released;
-- only ever on the maintainer's devices). It reads as Slow.
local LEGACY_HARDWARE = "hardware"

-- How long to pace between strip refreshes. Measured on a PW5 (1236x882
-- region, 8 steps), sweeping this value and timing the parts separately:
--
--   yield   blit   refresh   yield   total
--    20ms   11ms      41ms   142ms   201ms
--    10ms   18ms      44ms    72ms   138ms
--     5ms   17ms      66ms    38ms   132ms
--     1ms   15ms      96ms    12ms   134ms
--     0ms   10ms     110ms     1ms   137ms
--
-- refreshUI BLOCKS while the EPDC is still busy, so the wait is paid either
-- way: shrink the yield and refresh grows to match. What matters is
-- yield+refresh, which bottoms out at ~102ms for 5ms and below, is 120ms at
-- 10ms, and 186ms at 20ms. So 20ms over-slept by ~80ms per page turn beyond
-- anything the panel asked for, while going below 5ms buys nothing. Measured
-- with "ui" strips; a greyscale MTK Kindle's go out as REAGL partials now
-- (quietStrip).
--
-- Kaleido caveat: colour panels drain a full refresh far more slowly (#247,
-- which is why the first wipe after one is skipped on colour). That path is
-- unchanged, but this value has only been measured on greyscale.
local EPDC_YIELD_US = 5000

-- Per-surface animation settings (#259) and their defaults. The start menu
-- reveals a taller region than a page wipe, so it defaults one notch
-- snappier. The settings menu rows read the same defaults.
PageWipe.DEFAULTS = {
    shelf_page_animation = "fast",    -- shelf page turns + chip-bar paging
    start_menu_animation = "fast",    -- start menu open/close reveal
    full_screen_animation = "medium", -- full screen shelves on and off
}

-- The surfaces whose animation runs up or down rather than across: the
-- panel's sweep is offered there only where it can be aimed that way.
local VERTICAL = { start_menu_animation = true, full_screen_animation = true }

-- The driver's sweep runs four ways. KOReader's setSwipeDirection aims two of
-- them: left for a forward page turn, right for back. verticalAim(screen)
-- returns a function(down) that aims the other two, or nil when this screen
-- cannot be aimed up or down:
--   * a screen with a setSwipeDirectionVertical(down) of its own is asked;
--   * KOReader's Kindle framebuffer keeps the request in the update structure
--     it reuses for every refresh, the direction a field of it that
--     setSwipeDirection writes. The driver's values for down and up go there
--     directly, turned for the screen's rotation exactly as KOReader turns
--     left and right (its _MTK_SetSwipeDirection).
-- Like KOReader's, the aim stays until the next one. The reader aims before
-- every turn it animates, and so does everything here.
local TURNED = {    -- [rotation] = what the driver is told for down / up
    [0] = { down = "DOWN",  up = "UP"    },
    [1] = { down = "RIGHT", up = "LEFT"  },
    [2] = { down = "UP",    up = "DOWN"  },
    [3] = { down = "LEFT",  up = "RIGHT" },
}
local function verticalAim(screen)
    if type(screen.setSwipeDirectionVertical) == "function" then
        return function(down) screen:setSwipeDirectionVertical(down) end
    end
    local ok, aim = pcall(function()
        local C = require("ffi").C
        local value = {
            DOWN = tonumber(C.MTK_SWIPE_DOWN), UP = tonumber(C.MTK_SWIPE_UP),
            LEFT = tonumber(C.MTK_SWIPE_LEFT), RIGHT = tonumber(C.MTK_SWIPE_RIGHT),
        }
        local request = screen.update_data.swipe_data
        assert(tonumber(request.direction), "no direction to aim")
        return function(down)
            local turned = TURNED[screen.cur_rotation_mode or 0] or TURNED[0]
            request.direction = value[turned[down and "down" or "up"]]
        end
    end)
    return ok and aim or nil
end

-- How many strips the panel's own sweep is cut into for each speed (KOReader's
-- Kindle framebuffer keeps the count in the update structure it reuses for
-- every refresh, and asks for the stock reader's 12). A shelf's band is a wall
-- of covers rather than a page of text: 24 strips read as one smooth movement
-- where 12 read as a few jumps, and Slow takes that (maintainer, PW5, the
-- light sweep). The driver times the strips a frame apart on top of a fixed
-- cost of about 420 ms, so on a PW5 the panel is done about 490 ms after the
-- call for 6 strips, 565 ms for 12 and 710 ms for 24; the call itself returns
-- in 1-2 ms.
PageWipe.SWEEP_STRIPS = { fast = 6, medium = 12, slow = 24 }

-- What resolveSteps and resolveStrong hand back for a sweep, one per speed, in
-- place of a step count. Not a number, so nothing can step with it.
PageWipe.SWEEPS = {}
for mode, strips in pairs(PageWipe.SWEEP_STRIPS) do
    PageWipe.SWEEPS[mode] = { sweep = true, strips = strips }
end

-- isSweep(v) -> true when v is one of PageWipe.SWEEPS rather than a step count.
function PageWipe.isSweep(v)
    return type(v) == "table" and v.sweep == true
end

-- sweepRequest(screen) -> the screen's sweep request, where the strip count
-- sits, or nil when this screen keeps none (every device but KOReader's MTK
-- Kindle screens: a missing field of a C struct, or of a table, is an error or
-- a nil, and either way the answer is nil).
local function sweepRequest(screen)
    local ok, request = pcall(function()
        local r = screen.update_data.swipe_data
        assert(tonumber(r.steps), "no strip count")
        return r
    end)
    return ok and request or nil
end

-- A sweep that has to clear ghosts too: a page turn due a flash under
-- Performance tweaks > Anti-ghosting, or the start menu closing under
-- Ghostbusters. The animation stays and the sweep itself is the strong pass,
-- wherever the sweep can be played (resolveStrong); the software wipe still
-- gives way to the plain flash (see the page turn).
--
--   * A screen whose sweep keeps the refresh's own waveform
--     (Screen.swipe_keeps_waveform) is sent the sweep as a flashing refresh,
--     so it plays as a rolling flash, in colour on a colour panel (`dither`).
--   * A screen that can be told to drive every pixel for one sweep
--     (Screen:setSwipeStrong) is told so before it. The device puts it back;
--     every light sweep asks for the light one first besides, in case, and a
--     strong sweep that fails puts it back itself, as none went out.
--   * Anywhere else (a stock Kindle) the driver sweeps every request in its own
--     reader waveform and drives every pixel of every strip: that IS the strong
--     pass, and the request goes out as any other sweep. A full refresh there
--     would only hold the UI until the sweep was over (KOReader waits for a
--     flash's marker), about 0.6 s.

-- strongFlashes(screen) -> true when a strong sweep on this screen goes out as
-- a flashing refresh (the first case above), and so shows its edges as a
-- flash does. Elsewhere it is the driver's own non-flashing waveform.
function PageWipe.strongFlashes(screen)
    return (screen and screen.swipe_keeps_waveform and type(screen.refreshFull) == "function") and true or false
end

-- What a sweep asks of a screen that can drive every pixel on demand, before
-- its refresh goes out: every pixel for a strong one, the light sweep for any
-- other. A failure here leaves the sweep as the device has it; the page still
-- turns.
local function askStrong(screen, on)
    if type(screen.setSwipeStrong) == "function" then
        pcall(screen.setSwipeStrong, screen, on and true or false)
    end
end

-- hardwareOffered(key) -> true when this device's panel driver has a sweep of
-- its own and this KOReader can ask for it, for what the setting `key`
-- animates (nil = shelf page turns). Asked of the capability and the calls,
-- never of a model name: whatever answers them can sweep. A page turn sweeps
-- sideways, which KOReader's two calls cover. The start menu opens up or down,
-- which takes a screen that can be aimed that way (verticalAim).
--
-- KOReader's base screen has both calls on every device, doing nothing
-- (ffi/framebuffer.lua), so the calls alone prove nothing: a screen still
-- answering with the base one has no sweep behind it, whatever the capability
-- says (a third-party patch turning the capability on, say).
function PageWipe.hardwareOffered(key, stock)
    if not (Device.canDoSwipeAnimation and Device:canDoSwipeAnimation()) then return false end
    local screen = Device.screen
    if not (screen ~= nil
            and type(screen.setSwipeAnimations) == "function"
            and type(screen.setSwipeDirection) == "function") then
        return false
    end
    local base = package.loaded["ffi/framebuffer"]
    if type(base) == "table" and base.setSwipeAnimations ~= nil
            and screen.setSwipeAnimations == base.setSwipeAnimations then
        return false
    end
    -- Only a driver a start-up patch has changed, and says so: a stock one
    -- sweeps every pixel of every strip (see the header). `stock`: a stock
    -- one counts too (the strong pass, which is what it already is).
    if not stock and screen.swipe_changed_only ~= true then return false end
    if VERTICAL[key] then return verticalAim(screen) ~= nil end
    return true
end

-- hardwareReady(key) -> true when the sweep can be played RIGHT NOW for a
-- turn (or, by `key`, the start menu's reveal): it is offered
-- (hardwareOffered) and the screen is not in night mode. Whether it is played
-- is for sweepOn (in place of the wipe) and resolveStrong (the strong pass)
-- to say. Night mode keeps the wipe: not every driver sweeps there, and
-- nothing here can ask.
-- Published Kindle driver source turns the request off
-- ("night mode does not support swipe using, turn it off here", in its
-- hwtcon_fb_get_swipe_info) and shows the update plain, a page turn with no
-- animation at all; a PW5 on firmware 5.18.4, asked for a sweep with its
-- panel inverted, played one (641 ms, the day sweep's waveform). So this is a
-- choice of the animation that plays everywhere, not a limit of every device:
-- dropping the two night tests below lets night mode sweep where the driver
-- will. Either flag counts, the driver's own inversion or KOReader's (they
-- can disagree).
function PageWipe.hardwareReady(key, stock)
    if not PageWipe.hardwareOffered(key, stock) then return false end
    local screen = Device.screen
    if screen.night_mode then return false end
    if type(screen.getHWNightmode) == "function" and screen:getHWNightmode() then return false end
    return true
end

-- sweepOn(key) -> true when a turn (or, by `key`, the start menu's reveal)
-- is played by the sweep RIGHT NOW in place of the wipe: wherever it can be
-- played (hardwareReady), unless switched off (PageWipe.SWEEP_OFF_KEY, a row
-- shown only where a patch announces the sweep: the maintainer's way to see
-- the shelf as a device without the patch has it).
PageWipe.SWEEP_OFF_KEY = "page_sweep_off"
function PageWipe.sweepOn(key)
    if BookshelfSettings.read(PageWipe.SWEEP_OFF_KEY) == true then return false end
    return PageWipe.hardwareReady(key)
end

-- speedOf(key) -> the surface's speed as stored: "fast", "medium", "slow",
-- "off" or unknown, its default when nothing is stored, and a "hardware"
-- stored before as "slow". What the settings row ticks and what a turn plays
-- both read it.
function PageWipe.speedOf(key)
    local mode = BookshelfSettings.read(key) or PageWipe.DEFAULTS[key] or "medium"
    if mode == LEGACY_HARDWARE then mode = "slow" end
    return mode
end

-- Resolve an animation preference to what run() takes: a step count, one of
-- PageWipe.SWEEPS for the panel's own sweep (sweepOn), or nil when
-- animation should not run (not an e-ink screen, or the setting is "off").
-- pref_key picks the surface; nil means the base shelf/chip-bar setting. On
-- LCD the per-strip refreshes coalesce so nothing shows -- hence the e-ink
-- gate.
function PageWipe.resolveSteps(pref_key)
    if not (Device.hasEinkScreen and Device:hasEinkScreen()) then return nil end
    local key  = pref_key or "shelf_page_animation"
    local mode = PageWipe.speedOf(key)
    if PageWipe.STEPS[mode] == nil then return nil end  -- "off" / unknown
    if PageWipe.sweepOn(key) then return PageWipe.SWEEPS[mode] end
    return PageWipe.STEPS[mode]
end

-- resolveWipeSteps(pref_key) -> the software wipe's step count for the
-- setting, or nil where it does not animate: never the sweep. For the shelf
-- bar's paging, whose strip is short: a device's sweep may send a refresh that
-- small plain (one sends anything under 256 px a side unswept), and the bar
-- would page with no animation at all.
function PageWipe.resolveWipeSteps(pref_key)
    if not (Device.hasEinkScreen and Device:hasEinkScreen()) then return nil end
    return PageWipe.STEPS[PageWipe.speedOf(pref_key or "shelf_page_animation")]
end

-- resolveStrong(pref_key) -> one of PageWipe.SWEEPS for a turn (or start menu
-- close) that has to clear ghosts as well, or nil when there is no sweep to
-- carry the flash and the wipe carries it, every strip a flash. Where the
-- sweep is played (sweepOn), an announced one is told (see askStrong). A page
-- turn also takes a stock sweep (a Kindle's): it drives every pixel, the
-- strong pass already, and plays without the black of a flash, where the
-- wipe in flashes is slower and flashes strip by strip (maintainer's ruling).
-- Not the start menu or full screen: those keep the wipe on a stock device.
-- Its speed is the surface's own; Off is off.
function PageWipe.resolveStrong(pref_key)
    if not (Device.hasEinkScreen and Device:hasEinkScreen()) then return nil end
    local key  = pref_key or "shelf_page_animation"
    local mode = PageWipe.speedOf(key)
    if PageWipe.STEPS[mode] == nil then return nil end
    if PageWipe.sweepOn(key) then return PageWipe.SWEEPS[mode] end
    if key == "shelf_page_animation" and BookshelfSettings.read(PageWipe.SWEEP_OFF_KEY) ~= true
            and PageWipe.hardwareReady(key, true) then
        return PageWipe.SWEEPS[mode]
    end
    return nil
end

-- quietStrip(screen) -> how to refresh one strip of the software wipe: nil
-- for the screen's own "ui" refresh, or, on a greyscale MTK Kindle, a
-- function sending the strip in the reader's own non-flashing waveform
-- (REAGL, GLR16) as a PARTIAL update. "ui" there picks a GC16-class
-- waveform for every changed grey, which shows each strip as a small flash;
-- REAGL is what the reader's own turns use, and over a band of covers the
-- strips read as one smooth, light movement (maintainer, PW5). KOReader
-- always sends REAGL as a FULL update and waits for the previous one first,
-- which held each strip up to the last: twelve strips took 3.7 s. Unset for
-- the strip only, its REAGL waveform goes out as the partial it is, the way
-- KOReader sends it on the one device that never promoted REAGL (a Kobo
-- Elipsa 2E), with power-up, markers, dither and night handling all
-- KOReader's own.
-- Not on a colour screen: a colour Kindle (Colorsoft, Scribe Colorsoft) keeps
-- its "ui" strips whatever this KOReader says of its waveforms (v2026.07 does
-- not mark them Kaleido; nightlies from October 2026 do), and a Kaleido
-- panel's colour waveforms are another matter. Not in night mode (night is
-- its own waveform there), and not anywhere KOReader's screen is not set up
-- that way.
function PageWipe.quietStrip(screen)
    local ok, quiet = pcall(function()
        if not (Device.isKindle and Device:isKindle() and Device.isMTK and Device:isMTK()) then return nil end
        if Device.hasColorScreen and Device:hasColorScreen() then return nil end
        if screen.night_mode then return nil end
        if type(screen.getHWNightmode) == "function" and screen:getHWNightmode() then return nil end
        if type(screen.refreshPartial) ~= "function" then return nil end
        local reagl = screen.waveform_reagl
        if reagl == nil or screen.waveform_partial ~= reagl then return nil end
        return function(x, y, w, h)
            screen.waveform_reagl = nil
            local sent, err = pcall(screen.refreshPartial, screen, x, y, w, h)
            screen.waveform_reagl = reagl
            if not sent then error(err, 0) end
        end
    end)
    return ok and quiet or nil
end

-- Run the wipe.
--   screen   Device.screen (has .bb, :refreshUI)
--   new_bb   the incoming page, in the SCREEN's coordinate space -- paint the
--            widget into it at its normal position, so a source coordinate is
--            the destination coordinate. Only `region` is ever read from it.
--   region   {x, y, w, h} rectangle to animate; the rest of the screen is
--            left untouched (hero/chips above don't change on pagination).
--   forward  true  = new page reveals from the RIGHT edge (next page)
--            false = new page reveals from the LEFT edge (previous page)
--   steps    number of frames, or one of PageWipe.SWEEPS for the panel's own
--            sweep (sweep below)
--   strong   it is to clear ghosts as well, a table { dither = bool }, or
--            nil: a sweep goes as the strong pass (see strongFlashes above),
--            and the software wipe sends every strip as a flash
--
-- REQUIRED: screen.bb must still hold the OUTGOING page across `region`, which
-- is its natural state -- just do not paint the new page into it first.
--
-- Intermediate frames refresh only the newly revealed strip; the final frame
-- refreshes the whole region once in the strips' own "ui", so there's no
-- mode-switch flash as the animation lands. Not quietStrip's: there the last
-- strip is refreshed as the others are and nothing lands over them. A whole
-- region sent while the strips' REAGL updates still ran had a PW5's driver
-- redo much of the band itself in plain GL16, after them: a flash in the
-- covers' white, and the page number's refresh held about 400 ms rather than
-- 150 (driver record, maintainer's PW5).
-- withoutWaits(screen, strong, fn): fn() with KOReader's waits on the
-- driver lifted for the strips it sends, then put back, whatever fn does.
--   * wait_for_submission_after: an MTK Kobo waits after every partial
--     refresh until the driver has taken it in. On a colour panel that held
--     each strip of a wipe hundreds of ms (Kobo Libra Colour), and the panel's
--     own sweep only ran smoothly once the same wait was lifted for it.
--   * strong strips are flashes, and KOReader waits for each flash to finish
--     before it sends anything more (and for the previous update before a
--     flash). Strips side by side do not overlap, so the driver plays them
--     together, each started a moment after the last: a rolling flash, as the
--     panel's own sweep plays one.
-- Only fields the screen has are touched, and one it only inherited is left
-- inherited again. strong also lifts KOReader's rounding of each refresh
-- out to its grid, which the strips do for themselves.
local function withoutWaits(screen, strong, fn)
    local lift = { wait_for_submission_after = false }
    if strong then
        lift.wait_for_submission_before = false
        lift.mech_wait_update_complete = false
        -- The flashing strips are rounded by softWipe itself (flashRect).
        lift.alignment_constraint = false
        lift.dither_alignment_constraint = false
    end
    local saved = {}
    for k, v in pairs(lift) do
        if screen[k] then
            saved[k] = { rawget(screen, k) }
            rawset(screen, k, v)
        end
    end
    local ok, err = pcall(fn)
    for k, was in pairs(saved) do rawset(screen, k, was[1]) end
    if not ok then error(err, 0) end
end

-- The software wipe across `region`, one strip a frame: along y when
-- `vertical`, along x otherwise; from the far edge (right, or bottom) when
-- `from_far`, from the near one otherwise. strong ({ dither = bool }): every
-- strip is a flash, the strong pass of Anti-ghosting carried by the wipe
-- itself, as the panel's sweep carries it where there is one.
local function softWipe(screen, new_bb, region, vertical, from_far, steps, strong)
    local rx, ry, rw, rh = region.x, region.y, region.w, region.h
    local span = vertical and rh or rw
    local quiet = not strong and PageWipe.quietStrip(screen)
    local flash = strong and type(screen.refreshFull) == "function"
    local flashRect   -- below, once the grid is known
    local function refresh(x, y, w, h)
        if flash then return screen:refreshFull(flashRect(x, y, w, h)) end
        if quiet then return quiet(x, y, w, h) end
        return screen:refreshUI(x, y, w, h)
    end
    -- Every strip is refreshed on its own when each is a flash or a quiet
    -- strip; otherwise the last lands with the whole region (below).
    local each = flash or quiet
    -- The strips' edges on the lines the screen rounds its refreshes out to
    -- (KOReader's alignment, 16 px on an MTK Kobo). Off them, each strip's
    -- refresh grew into its neighbour's and the two collided in the driver,
    -- which played the overlap again once the wipe was done: faint stripes
    -- flashing where the strips had met (Kobo Libra Colour, Ghostbusters).
    local grid = math.max(1, tonumber(screen.alignment_constraint) or 1,
        tonumber(screen.dither_alignment_constraint) or 1)
    local start = vertical and ry or rx
    local function edge(i)
        local d = math.floor(span * i / steps)
        if grid <= 1 or i <= 0 or i >= steps then return d end
        -- Snapped in screen coordinates, kept inside the region.
        local at = from_far and (start + span - d) or (start + d)
        at = math.floor(at / grid + 0.5) * grid
        local snapped = from_far and (start + span - at) or (at - start)
        return math.max(0, math.min(span, snapped))
    end
    -- A flashing strip's rectangle as it goes out. This driver cuts a
    -- refresh at exact coordinates a pixel short now and then (as KOReader
    -- notes for MTK Kobos, and rounds every refresh out to its grid for), and
    -- strips that met exactly on the grid left a 1 px line of the old picture
    -- where they met. Off the grid, the rounding made neighbours overlap by up
    -- to a cell, and the driver played each overlap again after the flashes:
    -- faint stripes; and a pixel past every seam each way, two flashes held
    -- the seam between them, a line out of step while the wipe ran. So
    -- KOReader's rounding is lifted for the strips (withoutWaits), and each
    -- strip reaches 1 px past one seam only: the one it shares with the strip
    -- sent before it, which is already playing there. Reaching into the
    -- strip still to come instead, the next flash found that pixel taken and
    -- the driver held its first line back until the wipe was over (a 1 px gap
    -- paging back, fine paging forward, maintainer's Kobo Libra Colour). Its
    -- outer edges and breadth are rounded out to the grid here, as KOReader
    -- would have.
    local lo_end, hi_end = start, start + span
    local function out(lo, hi)
        return math.floor(lo / grid) * grid, math.ceil(hi / grid) * grid
    end
    flashRect = function(x, y, w, h)
        local a0, a1 = vertical and y or x, vertical and (y + h) or (x + w)
        local b0, b1 = vertical and x or y, vertical and (x + w) or (y + h)
        if a0 <= lo_end then a0 = out(a0, a1)
        elseif not from_far then a0 = a0 - 1 end
        if a1 >= hi_end then local _l; _l, a1 = out(a0, a1)
        elseif from_far then a1 = a1 + 1 end
        b0, b1 = out(b0, b1)
        if vertical then return b0, a0, b1 - b0, a1 - a0, strong.dither end
        return a0, b0, a1 - a0, b1 - b0, strong.dither
    end
    withoutWaits(screen, flash and grid, function()
        local prev_d = 0
        for i = 1, steps do
            local d = math.max(prev_d, edge(i))
            local strip = d - prev_d
            if strip > 0 then
                -- The strip revealed by THIS frame. Source and destination
                -- coincide, so it lands exactly where a normal paint would
                -- have put it.
                local at = from_far and (span - d) or prev_d
                local x, y, w, h
                if vertical then
                    x, y, w, h = rx, ry + at, rw, strip
                else
                    x, y, w, h = rx + at, ry, strip, rh
                end
                screen.bb:blitFrom(new_bb, x, y, x, y, w, h)
                if i < steps or each then
                    refresh(x, y, w, h)
                end
                if i < steps then UIManager:yieldToEPDC(EPDC_YIELD_US) end
            end
            if i == steps and not each then
                -- Land the whole region in one refresh, even when the last
                -- strip rounds to nothing.
                refresh(rx, ry, rw, rh)
            end
            prev_d = d
        end
    end)
end

function PageWipe.run(screen, new_bb, region, forward, steps, strong)
    if PageWipe.isSweep(steps) then
        -- The same sense of `forward` as the software wipe: the new page comes
        -- in from the right going forward, which is the driver's leftward sweep.
        return PageWipe.sweep(screen, new_bb, region, forward and "left" or "right", strong, steps.strips)
    end
    -- The incoming page grows in from the right going forward, from the left
    -- going back.
    softWipe(screen, new_bb, region, false, forward, steps, strong)
end

-- runVertical(screen, new_bb, region, up, steps, strong): run() up or down
-- the region. up: the new picture's front travels upward, from the bottom
-- edge (full screen shelves coming on); otherwise downward, from the top.
-- A sweep needs a screen that can be aimed that way (hardwareOffered of a
-- vertical surface).
function PageWipe.runVertical(screen, new_bb, region, up, steps, strong)
    if PageWipe.isSweep(steps) then
        return PageWipe.sweep(screen, new_bb, region, up and "up" or "down", strong, steps.strips)
    end
    softWipe(screen, new_bb, region, true, up, steps, strong)
end

-- The panel's own sweep: the whole incoming picture goes on screen at once
-- and a single refresh of the region carries the request; the driver cuts it
-- into strips and starts them a frame apart.
--   way   which way the sweep's front travels across the region, as the
--         reader sees it: "left" (what KOReader's reader asks for a forward
--         page turn: the new page comes in from the right), "right", "up" or
--         "down". Up and down only on a screen that can be aimed that way
--         (hardwareOffered of a vertical surface: the start menu, full
--         screen shelves); asked of any other, this
--         fails before anything is put on screen.
--
-- KOReader arms the request for the NEXT refresh the framebuffer sends,
-- whoever sends it, and then forgets it. So the refresh is sent from here,
-- straight after arming (in the reader's own order: arm, then aim), never
-- queued behind whatever UIManager is still holding. And it is disarmed
-- again afterwards whatever happened: a refresh that failed, or one a screen
-- chose not to sweep (too small for it, say) while keeping the request for a
-- later one, must not leave the next refresh of anything at all to be swept.
--
-- "ui", as a turn without animation is, and the software wipe's strips too
-- except on a greyscale MTK Kindle (quietStrip sends them as REAGL partials
-- there).
-- The reader sends its own swept turn as "partial". On a PW5 the driver's log
-- shows the same work for the two: a swept update gets the driver's reader
-- waveform on every strip and every strip in full, then a short pass over the
-- whole region, whatever waveform and update mode came with the request.
-- "partial" only keeps KOReader inside the call until the sweep is over
-- (565-572 ms against 2 ms). So the request is not why a sweep shows more
-- over a band of covers than over a page of text: every pixel of the band is
-- driven either way, and few of a shelf's pixels are white staying white.
--
-- Measured on a PW5 (1236x1053 region; KOReader asks for 12 steps): the
-- refresh call returns in 1-2 ms and the panel is done about 565 ms later,
-- one update that the driver cuts into 12 strips started a frame apart. The
-- Fast wipe, its strips still "ui" then, sent its five updates over about
-- 70 ms and the panel was done about 440 ms after the first of them. So the
-- sweep gave the UI back about 70 ms sooner (a turn's handler returned in
-- 59-71 ms against 137 ms) and took about 125 ms longer on the glass, in 12
-- driver-timed steps where the wipe had 5. An expanded shelf's taller band
-- (1236x1441) took the same 568 ms. Asked for 24 strips instead, the panel is
-- done about 710 ms after the call, which still returns in 1-2 ms.
--
-- strong: nil for the light sweep, or { dither = bool } for one that has to
-- clear ghosts too (see strongFlashes above for what each device does).
-- strips: how many strips to cut it into (SWEEP_STRIPS), or nil for the
-- device's own count. Put back straight after the refresh, whatever happened:
-- the request is the one the reader's turns send too.
function PageWipe.sweep(screen, new_bb, region, way, strong, strips)
    local rx, ry, rw, rh = region.x, region.y, region.w, region.h
    local aim
    if way == "left" or way == "right" then
        aim = function() screen:setSwipeDirection(way == "left") end
    elseif way == "up" or way == "down" then
        local vertical = verticalAim(screen)
        if not vertical then error("this screen's sweep cannot be aimed " .. way, 0) end
        aim = function() vertical(way == "down") end
    else
        error("no such way to sweep: " .. tostring(way), 0)
    end
    screen.bb:blitFrom(new_bb, rx, ry, rx, ry, rw, rh)
    -- This sweep's strip count: written into a Kindle's request, or asked of a
    -- screen that keeps none (Screen:setSwipeSteps). Either way back to the
    -- device's own after the refresh.
    local request = strips and sweepRequest(screen)
    local kept = request and tonumber(request.steps)
    local told_steps = strips and not kept and type(screen.setSwipeSteps) == "function"
    local flashing = strong and PageWipe.strongFlashes(screen)
    if not flashing then askStrong(screen, strong) end
    local ok, err = pcall(function()
        screen:setSwipeAnimations(true)
        aim()
        if kept then request.steps = strips end
        if told_steps then screen:setSwipeSteps(strips) end
        if flashing then
            screen:refreshFull(rx, ry, rw, rh, strong.dither)
        else
            -- No dither: KOReader's reader sends it with its own sweep on colour
            -- pages, but it is untried with a stock sweep here.
            screen:refreshUI(rx, ry, rw, rh)
        end
    end)
    if kept then request.steps = kept end
    if told_steps then pcall(screen.setSwipeSteps, screen, nil) end
    -- A strong sweep that failed went nowhere, so the device has no sweep to
    -- put the light one back after: put it back here.
    if not ok and strong and not flashing then askStrong(screen, false) end
    screen:setSwipeAnimations(false)
    if not ok then error(err, 0) end
end

return PageWipe
