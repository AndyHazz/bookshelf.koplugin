-- tests/_test_page_wipe_hardware.lua
-- The panel's own sweep under Behavior > Page turn animation and Start menu
-- animation, outside the animation itself (tests/_test_page_wipe.lua has
-- that): the settings rows (the same four speeds everywhere, no choice of its
-- own), the page turn that plays it, and the start menu's opening and closing.
--
-- The row is the plugin's real one, read out of lib/bookshelf_settings.lua by
-- name and run over the real resolver, so "what the row ticks" and "what a
-- turn runs" are checked against each other rather than against a copy.
--
-- Run from the plugin root: lua tests/_test_page_wipe_hardware.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

-- ── stubs ───────────────────────────────────────────────────────────────────
package.loaded["ui/uimanager"] = { yieldToEPDC = function() end }
-- One table each, changed in place by the tests: the module holds on to what
-- it required.
local Device = { hasEinkScreen = function() return true end }
package.loaded["device"] = Device
local stored, log = {}, {}
local Store = {
    read  = function(k) return stored[k] end,
    save  = function(k, v) stored[k] = v; log[#log + 1] = "save " .. k .. "=" .. tostring(v) end,
    flush = function() log[#log + 1] = "flush" end,
}
package.loaded["lib/bookshelf_settings_store"] = Store

local PageWipe = require("lib/bookshelf_page_wipe")
local t = dofile("tests/_helpers.lua").runner()

local function read(path)
    local f = assert(io.open(path))
    local s = f:read("*a"); f:close()
    return s
end
local function code_of(src) return (src:gsub("%-%-[^\n]*", "")) end

-- A device that can sweep (light or stock), or none, and a reset between
-- that also clears what the settings store was asked.
local SweepDevice = dofile("tests/_sweep_device.lua")(Device, stored, PageWipe)
local can_sweep, can_sweep_light = SweepDevice.can_sweep, SweepDevice.can_sweep_light
local strips_of = SweepDevice.strips_of
-- A screen extra with a call for aiming up and down as well, which is what
-- the start menu's sweep takes.
local VERTICAL = { setSwipeDirectionVertical = function() end }
local function reset()
    SweepDevice.reset()
    for i = #log, 1, -1 do log[i] = nil end
end

-- ── the settings row ───────────────────────────────────────────────────────
local SETTINGS = read("lib/bookshelf_settings.lua")
local row_src = SETTINGS:match(
    "\n(    local function animRow%(title, key, help%).-\n    end)\n    local items = {}\n")
assert(row_src, "animRow moved")

local function anim_row(title, key, help)
    local env = setmetatable({ _ = function(s) return s end, BookshelfSettings = Store },
        { __index = _G })
    local chunk = assert((loadstring or load)(row_src .. "\nreturn animRow", "animRow", "t", env))
    if setfenv then setfenv(chunk, env) end
    return chunk()(title, key, help)
end

local HELP = "Animate shelf page turns."
local function page_row() return anim_row("Page turn animation", "shelf_page_animation", HELP) end
local function menu_row() return anim_row("Start menu animation", "start_menu_animation", HELP) end
-- The row's choices in order, the ticked one starred: "Off Fast* Normal Smooth".
local function choices(row)
    local out = {}
    for _i, r in ipairs(row.sub_item_table_func()) do
        out[#out + 1] = r.text .. (r.checked_func() and "*" or "")
    end
    return table.concat(out, " ")
end
local function is(got, want)
    assert(got == want, ("got: %s\nwant: %s"):format(tostring(got), tostring(want)))
end

-- Every kind of device: no sweep, a stock one, a light one sideways only,
-- and a light one that can be aimed up and down as well.
local DEVICES = {
    { "no sweep",                 function() end },
    { "a stock sweep",            function() can_sweep(VERTICAL) end },
    { "a light sweep, sideways",  function() can_sweep_light() end },
    { "a light sweep, all ways",  function() can_sweep_light(VERTICAL) end },
}

t.test("both rows offer the four speeds and no more, on every device", function()
    for _i, d in ipairs(DEVICES) do
        reset(); d[2]()
        is(choices(page_row()), "Off Fast* Normal Smooth")
        is(choices(menu_row()), "Off Fast* Normal Smooth")
        is(page_row().help_text, HELP)
        is(menu_row().help_text, HELP)
    end
    reset()
end)

t.test("the row reads the speed the way a turn does, from PageWipe.speedOf", function()
    local code = code_of(row_src)
    assert(code:find("PageWipe.speedOf(key)", 1, true), "the row reads the setting by itself")
    assert(not code:find('"hardware"', 1, true), "the row keeps its own copy of the legacy mapping")
    assert(not code:find("BookshelfSettings.read", 1, true), "the row reads the setting by itself")
end)

t.test("a Hardware stored before reads as Smooth, on every device", function()
    for _i, d in ipairs(DEVICES) do
        reset(); d[2]()
        stored.shelf_page_animation, stored.start_menu_animation = "hardware", "hardware"
        is(page_row().text_func(), "Page turn animation: Smooth")
        is(choices(page_row()), "Off Fast Normal Smooth*")
        is(menu_row().text_func(), "Start menu animation: Smooth")
        is(choices(menu_row()), "Off Fast Normal Smooth*")
    end
    reset()
end)

t.test("with a light sweep, picking a speed stores it and is the sweep the next turn plays", function()
    reset(); can_sweep_light()
    local rows = page_row().sub_item_table_func()
    is(rows[2].text, "Fast"); rows[2].callback()
    is(table.concat(log, ", "), "save shelf_page_animation=fast, flush")
    is(PageWipe.resolveSteps(), PageWipe.SWEEPS.fast)
    is(strips_of(PageWipe.resolveSteps()), 6)
    rows[4].callback()
    is(PageWipe.resolveSteps(), PageWipe.SWEEPS.slow)
    is(strips_of(PageWipe.resolveSteps()), 24)
    is(choices(page_row()), "Off Fast Normal Smooth*")
    rows[1].callback()
    is(PageWipe.resolveSteps(), nil)
    reset()
end)

t.test("the start menu's speeds are its own, and sweep only where it can be aimed up and down", function()
    reset(); can_sweep_light(VERTICAL)
    local rows = menu_row().sub_item_table_func()
    rows[4].callback()
    is(table.concat(log, ", "), "save start_menu_animation=slow, flush")
    is(strips_of(PageWipe.resolveSteps("start_menu_animation")), 24)
    -- The page turn's setting is untouched: its own default.
    is(strips_of(PageWipe.resolveSteps()), PageWipe.SWEEP_STRIPS[PageWipe.DEFAULTS.shelf_page_animation])
    is(choices(page_row()), "Off Fast* Normal Smooth")
    -- Sideways only: the menu keeps its wipe at the same speed.
    can_sweep_light()
    is(PageWipe.resolveSteps("start_menu_animation"), PageWipe.STEPS.slow)
    reset()
end)

t.test("in night mode the speed stands, and the turn wipes meanwhile", function()
    reset(); can_sweep_light({ night_mode = true })
    stored.shelf_page_animation = "slow"
    is(choices(page_row()), "Off Fast Normal Smooth*")
    is(PageWipe.resolveSteps(), PageWipe.STEPS.slow)
    reset()
end)

-- ── the page turn ──────────────────────────────────────────────────────────
local WIDGET = dofile("tests/_widget_source.lua")

local band_src = WIDGET:match("\n(function BookshelfWidget%._wipeBand%(.-\nend)\n")
assert(band_src, "_wipeBand moved")
local function wipe_band(...)
    local BW = {}
    local env = setmetatable({ BookshelfWidget = BW }, { __index = _G })
    local chunk = assert((loadstring or load)(band_src, "band", "t", env))
    if setfenv then setfenv(chunk, env) end
    chunk()
    return BW._wipeBand(...)
end

-- A PW5-sized shelf: rows from 700 down, the footer's band from 1560.
local SHELF_H, ROWS_TOP = 1648, 700
local FOOTER_RECT, FOOTER_BAND = { x = 500, y = 1580, w = 240, h = 50 }, { y = 1560, h = 88 }

t.test("the animation stops at the footer, which is refreshed apart", function()
    local rh, apart = wipe_band(SHELF_H, ROWS_TOP, FOOTER_RECT, FOOTER_BAND)
    is(rh, FOOTER_BAND.y - ROWS_TOP); is(apart, true)
end)

t.test("with no footer band to stop at, the animation runs to the bottom", function()
    for _i, case in ipairs({
        { nil, FOOTER_BAND }, { FOOTER_RECT, nil }, { nil, nil },
        { FOOTER_RECT, { y = ROWS_TOP, h = 88 } },      -- a band that starts at the rows
        { FOOTER_RECT, { y = ROWS_TOP - 40, h = 88 } },
    }) do
        local rh, apart = wipe_band(SHELF_H, ROWS_TOP, case[1], case[2])
        is(rh, SHELF_H - ROWS_TOP); is(apart, false)
    end
end)

local swap = WIDGET:match("\nfunction BookshelfWidget:_swapShelvesInPlace%(%)(.-)\nend\n")
assert(swap, "_swapShelvesInPlace moved")
local swap_code = code_of(swap)

-- Every place `name` is assigned in `code` (not compared): the right-hand
-- sides' first words, in order.
local function assigned(code, name)
    local out, from = {}, 1
    while true do
        local s, e = code:find(name, from, true)
        if not s then break end
        local before = s > 1 and code:sub(s - 1, s - 1) or " "
        local rhs = code:match("^%s*=%s*([%w_%.]+)", e + 1)
        if rhs and not before:match("[%w_%.]") then out[#out + 1] = rhs end
        from = e + 1
    end
    return out
end
-- Nothing may step, count or compare with the resolver's answer: it is a step
-- count or one of PageWipe.SWEEPS. Where the two differ the page turn asks
-- PageWipe.isSweep; otherwise it hands the answer to PageWipe.run as it is.
local function used_as_number(code, name)
    return code:find(name .. "%s*[%+%-%*/%%<>]") or code:find("[%+%-%*/%%<>]%s*" .. name .. "[^%w_]")
        or code:find(name .. "%s*[~=]=") or code:find("[~=]=%s*" .. name .. "[^%w_]")
        or code:find("for%s[^\n]-" .. name) or code:find("math%.[%w_]+%([^\n]-" .. name)
end

-- The one rule that changes the answer rather than dropping it: a turn due a
-- flash is swept as the strong pass where the panel has a sweep of its own,
-- and is not animated where it has none. It can only narrow: `anim_steps and`.
local FLASH_RULE = "if flash then anim_steps = anim_steps and (PageWipe.resolveStrong() or anim_steps) end"

-- Issue 247: the first turn after a full-screen refresh, on colour, skips
-- the software wipe (its strips wait on the refresh draining) but not the
-- panel's own sweep, which is one update.
local FIRST_TURN_RULE = "if anim_steps and self._full_refresh_pending and not PageWipe.isSweep(anim_steps)"

local rules_s = swap_code:find("local anim_steps = _wipe_dir and shelf_top and _pageAnimSteps()", 1, true)
local rules_e = swap_code:find("\n    if anim_steps then", 1, true)
assert(rules_s and rules_e and rules_s < rules_e, "the page turn's animation decision moved")
local RULES = swap_code:sub(rules_s, rules_e)

t.test("the page turn's rules only ever narrow, and only the first-turn rule asks which animation it is", function()
    is(table.concat(assigned(RULES, "anim_steps"), " "), "_wipe_dir nil anim_steps nil")
    local a, b = RULES:find(FLASH_RULE, 1, true)
    assert(a, "the flash rule changed: " .. FLASH_RULE)
    -- No other rule tells the sweep from the wipe: one that looked at WHICH
    -- animation it is could let one through.
    local others = RULES:sub(1, a - 1) .. RULES:sub(b + 1)
    -- The colour first-turn rule asks one thing, on purpose: is it a sweep?
    -- (It skips only the software wipe.) Only to drop the wipe, never to
    -- let anything else through.
    local c, d = others:find(FIRST_TURN_RULE, 1, true)
    assert(c, "the colour first-turn rule changed: " .. FIRST_TURN_RULE)
    others = others:sub(1, c - 1) .. others:sub(d + 1)
    for _i, word in ipairs({ "isSweep", "SWEEPS", "resolveStrong", ".strips" }) do
        assert(not others:find(word, 1, true), "another rule looks at the animation: " .. word)
    end
    assert(not used_as_number(swap_code, "anim_steps"), "the page turn does sums with the animation")
end)

-- The flash rule itself, run over the real resolver.
local function flash_rule(flash, anim_steps)
    local env = setmetatable({ flash = flash, anim_steps = anim_steps, PageWipe = PageWipe },
        { __index = _G })
    local chunk = assert((loadstring or load)(FLASH_RULE .. "\nreturn anim_steps", "rule", "t", env))
    if setfenv then setfenv(chunk, env) end
    return chunk()
end

t.test("a turn due a flash is swept as the strong pass where the panel has a sweep, and wiped in flashes where it has none", function()
    -- A software wipe only: the wipe carries the flash (its strips flash).
    reset(); stored.shelf_page_animation = "slow"
    is(flash_rule(true, PageWipe.STEPS.slow), PageWipe.STEPS.slow)
    is(flash_rule(false, PageWipe.STEPS.slow), PageWipe.STEPS.slow)
    -- A stock sweep (no announcement): the plain turn keeps the wipe, and a
    -- turn due a flash gives way to the sweep, which on a Kindle drives
    -- every pixel without a flash, at the speed's strips.
    can_sweep()
    is(strips_of(flash_rule(true, PageWipe.STEPS.slow)), 24)
    is(flash_rule(false, PageWipe.STEPS.slow), PageWipe.STEPS.slow)
    -- A light sweep: the same sweep, strong for this one.
    can_sweep_light()
    is(flash_rule(true, PageWipe.SWEEPS.slow), PageWipe.SWEEPS.slow)
    stored.shelf_page_animation = "fast"
    is(strips_of(flash_rule(true, PageWipe.SWEEPS.fast)), 6)
    -- What an earlier rule dropped (a window on top) stays dropped.
    is(flash_rule(true, nil), nil)
    is(flash_rule(true, false), false)
    -- Night mode, and a base screen's do-nothing calls: no sweep to carry
    -- the flash, so the wipe it was handed carries it.
    can_sweep_light({ night_mode = true })
    is(flash_rule(true, PageWipe.STEPS.fast), PageWipe.STEPS.fast)
    can_sweep_light()
    local base = { setSwipeAnimations = Device.screen.setSwipeAnimations }
    package.loaded["ffi/framebuffer"] = base
    is(flash_rule(true, PageWipe.STEPS.fast), PageWipe.STEPS.fast)
    package.loaded["ffi/framebuffer"] = nil
    reset()
end)

-- The turn's whole decision, its real lines, run over the real resolver:
-- what the turn plays, and whether the first-turn flag is left set.
local decision_s = swap_code:find("local anim_steps = _wipe_dir and shelf_top and _pageAnimSteps()", 1, true)
local decision_e = swap_code:find("local refresh_mode = flash and \"full\" or \"ui\"", 1, true)
assert(decision_s and decision_e and decision_s < decision_e, "the page turn's decision moved")
local DECISION = swap_code:sub(decision_s, decision_e - 1)
local function decide(o)
    local shelf = { _full_refresh_pending = o.pending }
    Device.hasColorScreen = function() return o.colour end
    local env = setmetatable({
        _wipe_dir = 1, shelf_top = 700, self = shelf, PageWipe = PageWipe, Device = Device,
        _pageAnimSteps = function() return PageWipe.resolveSteps() end,
        UIManager = { getTopmostVisibleWidget = function() return shelf end },
        BookshelfWidget = { _pageTurnFlashDue = function() return o.flash or false end },
    }, { __index = _G })
    local chunk = assert((loadstring or load)(DECISION .. "\nreturn anim_steps, self._full_refresh_pending",
        "decision", "t", env))
    if setfenv then setfenv(chunk, env) end
    local steps, left = chunk()
    Device.hasColorScreen = nil
    return steps, left
end

t.test("on colour the first turn after a full refresh skips the software wipe, not the panel's sweep", function()
    reset(); stored.shelf_page_animation = "fast"
    -- A software wipe: skipped once on colour, then played; never on grey.
    is(decide{ colour = true, pending = true }, nil)
    is(decide{ colour = true, pending = false }, PageWipe.STEPS.fast)
    is(decide{ colour = false, pending = true }, PageWipe.STEPS.fast)
    -- A stock sweep (no announcement) leaves the speed on the wipe: skipped.
    can_sweep()
    is(decide{ colour = true, pending = true }, nil)
    -- A light sweep: played on the first turn too.
    can_sweep_light()
    is(decide{ colour = true, pending = true }, PageWipe.SWEEPS.fast)
    stored.shelf_page_animation = "slow"
    is(strips_of(decide{ colour = true, pending = true }), 24)
    -- Due a flash as well: the strong sweep, on the first turn too.
    stored.shelf_page_animation = "fast"
    is(decide{ colour = true, pending = true, flash = true }, PageWipe.SWEEPS.fast)
    -- A stock sweep (no announcement), due a flash: the flash rule has made
    -- the turn a strong sweep before the first-turn rule looks, so it plays.
    can_sweep()
    is(decide{ colour = true, pending = true, flash = true }, PageWipe.SWEEPS.fast)
    -- No sweep at all, due a flash: the plain flash, as before.
    reset(); stored.shelf_page_animation = "fast"
    is(decide{ colour = true, pending = true, flash = true }, nil)
    -- The flag is spent by the turn whichever way it went.
    local _s, left = decide{ colour = true, pending = true }
    is(left, nil)
    reset(); _s, left = decide{ colour = true, pending = true }
    is(left, nil)
    reset()
end)

t.test("the strong sweep is keyed on the flash and carries its dither", function()
    -- The flash is decided before the rule that reads it.
    local f = swap_code:find("local flash = _wipe_dir and BookshelfWidget._pageTurnFlashDue() or false", 1, true)
    local r = swap_code:find(FLASH_RULE, 1, true)
    assert(f and r and f < r, "the flash is decided after the rule that reads it")
    assert(swap_code:find("if flash then\n%s+strong = { dither = %(AntiGhost and AntiGhost%.dither%(\"full\", self%.dithered%)%) or self%.dithered }"),
        "the strong sweep is not keyed on the flash, or lost its dither")
    assert(swap_code:find("PageWipe.run(Screen, new_bb, region, _wipe_dir > 0, anim_steps, strong)", 1, true),
        "the sweep is not handed strong")
    -- A sweep that flashes moves its edge as the plain flash does.
    assert(swap_code:find("local flashes = strong and %(not PageWipe%.isSweep%(anim_steps%)\n%s+or PageWipe%.strongFlashes%(Screen%)%)\n%s+if flashes then\n%s+local fy = self:_flashRegionTop%(ry, shelf_top%)"),
        "a flashing sweep's or wipe's edge is not moved clear of the chrome")
end)

t.test("a page turn hands the wipe exactly what the setting resolved to", function()
    assert(WIDGET:find("local function _pageAnimSteps()\n    return PageWipe.resolveSteps()\nend", 1, true),
        "_pageAnimSteps no longer asks the shared resolver")
    assert(swap_code:find("PageWipe.run(Screen, new_bb, region, _wipe_dir > 0, anim_steps, strong)", 1, true),
        "the wipe is not handed the resolver's answer")
    -- The one thing the turn itself asks of the answer, outside the flash
    -- rule: is it a sweep? For the colour first-turn rule, for the footer's
    -- band, and for whether its strips flash.
    local asked = 0
    for _m in swap_code:gmatch("PageWipe%.isSweep%(anim_steps%)") do asked = asked + 1 end
    is(asked, 3)
    assert(swap_code:find(FIRST_TURN_RULE, 1, true), "the first-turn rule no longer asks")
    is(select(2, swap_code:gsub("anim_steps%s*[=~]=", "")), 0)
end)

t.test("the sweep keeps to the shelf; what changes over the chrome is refreshed once it is done", function()
    local top   = swap_code:find("local panel_bottom = sweep and self:_ornGestureTop() or nil", 1, true)
    local above = swap_code:find("later[#later + 1] = Geom:new{ x = 0, y = ry, w = self.width, h = panel_bottom - ry }", 1, true)
    local band  = swap_code:find("rh, footer_apart = BookshelfWidget._wipeBand(self.height, ry,", 1, true)
    local blit  = swap_code:find("later[#later + 1] = r", 1, true)
    local run   = swap_code:find("PageWipe.run(Screen, new_bb, region", 1, true)
    local later = swap_code:find("UIManager:scheduleIn(BookshelfWidget._sweepDoneS(anim_steps)", 1, true)
    local apart = run and swap_code:find("if footer_apart then", run, true)
    local free  = swap_code:find("new_bb:free()", 1, true)
    assert(top and above and band and blit and run and later and apart and free, "the sweep's region is not kept to the shelf")
    assert(top < above and above < band and band < blit and blit < run and run < later and later < apart and apart < free,
        "out of order")
    assert(swap_code:find("if sweep and footer_apart then", 1, true), "the footer waits only on a sweep")
    assert(not swap_code:find("Screen:refreshUI(r.x, r.y, r.w, r.h)", 1, true), "the page number is sent straight away")
    assert(not swap_code:find("Screen:refreshUI(0, ry, self.width, panel_bottom - ry)", 1, true),
        "a piece over the chrome is sent before the sweep")
    local after = swap_code:sub(run, free)
    assert(after:find('UIManager:setDirty(nil, "ui", r)', 1, true), "the wipe's footer refresh is gone")
    assert(not after:find("footer_band.y", 1, true), "the footer refresh is decided twice")
end)

-- PW5 driver record (2026-12-12): refreshed after the sweep as "ui", the
-- page number was driven gc16 and flashed on its own; as "partial" (REAGL)
-- the whole box flickered. A plain sweep takes it in; a strong one, which
-- drives every pixel it covers, still leaves it for afterwards.
t.test("a plain sweep turns the page number with the page; a strong one leaves it for after", function()
    local run  = swap_code:find("PageWipe.run(Screen, new_bb, region", 1, true)
    local open = swap_code:find("if sweep and footer_apart then", 1, true)
    assert(run and open and open < run, "the footer is no longer decided before the sweep")
    local body = swap_code:sub(open, run)
    local strong = body:find("if strong then", 1, true)
    local later  = body:find("later[#later + 1] = r", 1, true)
    local into   = body:find("rh = math.max(ry + rh, r.y + r.h) - ry", 1, true)
    assert(strong and later and into, "the footer is not split by the sweep's strength")
    assert(strong < later and later < into, "out of order")
end)

t.test("a flashing sweep's bottom edge sits on the driver's grid, the strip under it later", function()
    local band  = swap_code:find("rh, footer_apart = BookshelfWidget._wipeBand(self.height, ry,", 1, true)
    local grid  = swap_code:find("local bottom = math.floor((ry + rh) / grid) * grid", 1, true)
    local later = swap_code:find("later[#later + 1] = Geom:new{ x = 0, y = bottom, w = self.width, h = ry + rh - bottom }", 1, true)
    local run   = swap_code:find("PageWipe.run(Screen, new_bb, region", 1, true)
    assert(band and grid and later and run, "the flashing sweep's bottom is not kept on the grid")
    assert(band < grid and grid < later and later < run, "out of order")
end)

t.test("the page number waits out the sweep's strips", function()
    local src = WIDGET:match("\n(function BookshelfWidget%._sweepDoneS%(.-\nend)\n")
    assert(src, "_sweepDoneS moved")
    local BW = {}
    local env = setmetatable({ BookshelfWidget = BW }, { __index = _G })
    local chunk = assert((loadstring or load)(src, "sd", "t", env))
    if setfenv then setfenv(chunk, env) end
    chunk()
    assert(BW._sweepDoneS({ strips = 6 }) >= 0.36 and BW._sweepDoneS({ strips = 6 }) < 0.5)
    assert(BW._sweepDoneS({ strips = 24 }) >= 0.71 and BW._sweepDoneS({ strips = 24 }) < 0.85)
    assert(BW._sweepDoneS({ strips = 12 }) < BW._sweepDoneS({ strips = 24 }))
    assert(BW._sweepDoneS(nil) == BW._sweepDoneS({ strips = 12 }))
end)

-- The bar's strip is short, and a device's sweep may send a refresh that
-- small plain: its paging keeps the software wipe at the shelf's speed.
t.test("the shelf bar's paging keeps the software wipe, at the shelf's speed", function()
    local bar = code_of(read("lib/bookshelf_chip_bar.lua"))
    assert(bar:find("local anim_steps = PageWipe.resolveWipeSteps()", 1, true),
        "the bar does not ask for the wipe's step count")
    assert(bar:find("PageWipe.run(Screen, new_bb, region, p > old_page, anim_steps)", 1, true),
        "the bar's wipe is not handed the resolver's answer")
    is(table.concat(assigned(bar, "anim_steps"), " "), "PageWipe.resolveWipeSteps")
    assert(not bar:find("PageWipe.resolveSteps", 1, true), "the bar can be handed a sweep")
    -- Where the shelf sweeps, the bar wipes at the same speed.
    reset(); can_sweep_light(); stored.shelf_page_animation = "slow"
    is(strips_of(PageWipe.resolveSteps()), 24)
    is(PageWipe.resolveWipeSteps(), PageWipe.STEPS.slow)
    reset()
end)

-- ── the start menu ─────────────────────────────────────────────────────────
-- Its opening and closing reveals: the plugin's real lines, read out of
-- lib/bookshelf_start_menu.lua and run over the real PageWipe against a
-- screen that records what it is asked. The panel is a column here, a
-- character a row: both reveals move up and down, never across.
local MENU = read("lib/bookshelf_start_menu.lua")

t.test("the start menu only ever asks for its own setting", function()
    local menu = code_of(MENU)
    local calls = {}
    for name, arg in menu:gmatch("PageWipe%.(resolve%a+)%(([^)]*)%)") do
        calls[#calls + 1] = name
        is(arg, '"start_menu_animation"')
    end
    -- Opening, closing, and the close's strong pass.
    is(table.concat(calls, " "), "resolveSteps resolveSteps resolveStrong")
    -- Its reveal runs up and down: the page turn's wipe runs across.
    assert(not menu:find("PageWipe.run(", 1, true), "the start menu runs the shelf's wipe")
    assert(menu:find("PageWipe.runVertical(", 1, true), "the start menu no longer wipes up and down")
end)

local open_src = MENU:match(
    "\n(            local from_top = menu%.anchor_top\n.-)            logger%.dbg%(string%.format%(\n"
    .. "                \"%[bookshelf perf%] StartMenu: openAnim")
local close_src = MENU:match(
    "\n(            local from_top = self%.anchor_top\n.-)            logger%.dbg%(string%.format%(\n"
    .. "                \"%[bookshelf perf%] StartMenu: closeAnim")
assert(open_src, "the start menu's opening reveal moved")
assert(close_src, "the start menu's closing reveal moved")

-- A column of rows, one character each.
local function column(h, fill)
    local bb = { px = {} }
    for y = 0, h - 1 do bb.px[y] = fill end
    function bb:blitFrom(src, dx, dy, sx, sy, w, bh)
        self.blits = (self.blits or 0) + 1
        self.last_blit = { dx = dx, sx = sx, w = w }
        for j = 0, bh - 1 do
            if src.px[sy + j] ~= nil and self.px[dy + j] ~= nil then self.px[dy + j] = src.px[sy + j] end
        end
    end
    return bb
end
local function rows_of(bb, y, h)
    local out = {}
    for j = y, y + h - 1 do out[#out + 1] = bb.px[j] end
    return table.concat(out)
end

local SCREEN_H = 12
local PANEL = { x = 30, y = 2, w = 400, h = 8 }     -- rows 2..9 of the screen

-- Run one reveal. `showing` is what the screen holds going in, `incoming`
-- what the reveal brings: opening, the background ("B") and the panel ("P");
-- closing, the other way round. Returns what the screen was asked, each
-- refresh with the panel's rows as they stood when it was sent.
local function reveal(src, anchor_top, anim_steps, showing, incoming, vertical, strong, flashes, extra)
    local asked, yields = {}, 0
    local screen = { bb = column(SCREEN_H, showing) }
    if extra then extra(screen, asked) end
    if flashes then
        screen.swipe_keeps_waveform = true
        function screen:refreshFull(x, y, w, h, dither)
            asked[#asked + 1] = { op = "flash", x = x, y = y, w = w, h = h, dither = dither,
                rows = rows_of(self.bb, PANEL.y, PANEL.h) }
        end
    end
    function screen:setSwipeAnimations(on) asked[#asked + 1] = { op = on and "arm" or "disarm" } end
    function screen:setSwipeDirection(left) asked[#asked + 1] = { op = left and "left" or "right" } end
    if vertical ~= false then
        function screen:setSwipeDirectionVertical(down) asked[#asked + 1] = { op = down and "down" or "up" } end
    end
    function screen:refreshUI(x, y, w, h)
        asked[#asked + 1] = { op = "refresh", x = x, y = y, w = w, h = h,
            rows = rows_of(self.bb, PANEL.y, PANEL.h) }
    end
    local picture = column(SCREEN_H, incoming)
    local env = setmetatable({
        menu = { anchor_top = anchor_top }, self = { anchor_top = anchor_top },
        anim_steps = anim_steps, PageWipe = PageWipe, Screen = screen,
        UIManager = { yieldToEPDC = function() yields = yields + 1 end },
        new_bb = picture, bg = picture, _sr = PANEL, r = PANEL, strong = strong,
        rx = PANEL.x, ry = PANEL.y, rw = PANEL.w, rh = PANEL.h,
    }, { __index = _G })
    local chunk = assert((loadstring or load)(src, "reveal", "t", env))
    if setfenv then setfenv(chunk, env) end
    -- The wipe paces itself through the UIManager it required.
    local um = package.loaded["ui/uimanager"]
    local yield = um.yieldToEPDC
    um.yieldToEPDC = function() yields = yields + 1 end
    local ok, err = pcall(chunk)
    um.yieldToEPDC = yield
    if not ok then error(err, 0) end
    local ops, frames = {}, {}
    for _i, e in ipairs(asked) do
        ops[#ops + 1] = e.op
        if e.op == "refresh" or e.op == "flash" then frames[#frames + 1] = e.rows end
    end
    return { ops = table.concat(ops, " "), frames = frames, asked = asked, yields = yields, screen = screen }
end
local function whole_panel(e)
    return e.x == PANEL.x and e.y == PANEL.y and e.w == PANEL.w and e.h == PANEL.h
end

-- The close's own decision, run over the real resolver: what it closes with,
-- and whether that is the strong pass.
local decide_src = MENU:match('\n(    local Ghost = require%("lib/bookshelf_anti_ghost"%)\n.-)    if bg and r and anim_steps and Screen%.refreshUI then\n')
assert(decide_src, "the close's Ghostbusters decision moved")
local function close_decision(anim_steps, busting)
    local ghost = { busting = function() return busting end, dither = function(kind) return "dither " .. kind end }
    local env = setmetatable({ anim_steps = anim_steps, PageWipe = PageWipe,
        require = function(name) assert(name == "lib/bookshelf_anti_ghost", name); return ghost end },
        { __index = _G })
    local chunk = assert((loadstring or load)(decide_src .. "\nreturn anim_steps, strong", "decide", "t", env))
    if setfenv then setfenv(chunk, env) end
    return chunk()
end

t.test("Ghostbusters: the close carries the flash, as a strong sweep or a wipe in flashes, and no flash follows it", function()
    -- No Ghostbusters: the close plays what the setting resolved to.
    reset(); can_sweep_light(VERTICAL); stored.start_menu_animation = "slow"
    local steps, strong = close_decision(PageWipe.SWEEPS.slow, false)
    is(steps, PageWipe.SWEEPS.slow); is(strong, nil)
    -- An announced sweep: swept strong, the speed's strips, the colour
    -- flash's dither.
    reset(); can_sweep_light(VERTICAL); stored.start_menu_animation = "fast"
    steps, strong = close_decision(PageWipe.resolveSteps("start_menu_animation"), true)
    is(strips_of(steps), 6)
    is(strong and strong.dither, "dither full")
    -- No sweep the menu can aim (none, a stock one, sideways only, night
    -- mode): the wipe, every strip a flash.
    for _i, setup in ipairs({ function() end, function() can_sweep(VERTICAL) end, function() can_sweep_light() end,
                              function() can_sweep_light({ night_mode = true, setSwipeDirectionVertical = function() end }) end }) do
        reset(); setup(); stored.start_menu_animation = "fast"
        steps, strong = close_decision(PageWipe.STEPS.fast, true)
        is(steps, PageWipe.STEPS.fast); is(strong and strong.dither, "dither full")
    end
    -- Off stays off.
    reset(); can_sweep_light(VERTICAL)
    steps, strong = close_decision(nil, true)
    is(steps, nil); is(strong, nil)
    reset()

    assert(close_src:find('PageWipe.runVertical(Screen, bg, r, from_top, anim_steps, strong)', 1, true),
        "the close is not handed strong")
    -- The flash after a wipe is only for a close that was not strong.
    assert(code_of(MENU):find("if not strong and Ghost%.busting%(%) and self%._dirty_region then\n%s+Ghost%.dirty%(nil, \"ui\", self%._dirty_region, UIManager%)"),
        "a strong close is still followed by a flash")
end)

t.test("the strong close: one flash on a screen whose sweep flashes, strong strips on one that is told", function()
    local got = reveal(close_src, false, PageWipe.SWEEPS.fast, "P", "B", true, { dither = true }, true)
    is(got.ops, "arm down flash disarm")
    assert(whole_panel(got.asked[3]) and got.asked[3].dither == true, "the flash is not the panel, or lost its dither")
    is(got.frames[1], "BBBBBBBB")
    -- A screen that announces strong strips is asked for them, for this sweep.
    local told = function(screen, asked)
        function screen:setSwipeStrong(on) asked[#asked + 1] = { op = on and "strong" or "light" } end
    end
    got = reveal(close_src, false, PageWipe.SWEEPS.fast, "P", "B", true, { dither = true }, false, told)
    is(got.ops, "strong arm down refresh disarm")
    got = reveal(close_src, false, PageWipe.SWEEPS.fast, "P", "B", true, nil, false, told)
    is(got.ops, "light arm down refresh disarm")
end)

t.test("a sweep opens the start menu in one swept update, away from the edge it hangs off", function()
    -- [anchor_top] = the way the sweep's front travels
    for anchor_top, way in pairs({ [false] = "up", [true] = "down" }) do
        local got = reveal(open_src, anchor_top, PageWipe.SWEEPS.slow, "B", "P")
        is(got.ops, "arm " .. way .. " refresh disarm")
        assert(whole_panel(got.asked[3]), "the swept update is not the panel's region")
        is(got.frames[1], ("P"):rep(PANEL.h))
        is(got.yields, 0)
        is(got.screen.bb.blits, 1)
        is(got.screen.bb.last_blit.dx, PANEL.x); is(got.screen.bb.last_blit.w, PANEL.w)
        -- Nothing above or below the panel was drawn over.
        is(rows_of(got.screen.bb, 0, SCREEN_H), "BB" .. ("P"):rep(PANEL.h) .. "BB")
    end
end)

t.test("a sweep closes the start menu in one swept update, back towards that edge", function()
    for anchor_top, way in pairs({ [false] = "down", [true] = "up" }) do
        local got = reveal(close_src, anchor_top, PageWipe.SWEEPS.slow, "P", "B")
        is(got.ops, "arm " .. way .. " refresh disarm")
        assert(whole_panel(got.asked[3]), "the swept update is not the panel's region")
        is(got.frames[1], ("B"):rep(PANEL.h))
        is(got.yields, 0)
        is(got.screen.bb.blits, 1)
    end
end)

t.test("the start menu's sweeps are cut into the speed's strips, for that sweep only", function()
    for mode, strips in pairs(PageWipe.SWEEP_STRIPS) do
        for _i, src in ipairs({ open_src, close_src }) do
            local seen = {}
            local got = reveal(src, false, PageWipe.SWEEPS[mode], "B", "P", true, nil, false, function(screen, asked)
                function screen:setSwipeSteps(n) asked[#asked + 1] = { op = "steps" }; seen[#seen + 1] = tostring(n) end
            end)
            is(got.ops:gsub("^arm %a+ ", "arm aim "), "arm aim steps refresh steps disarm")
            is(table.concat(seen, " "), strips .. " nil")
        end
    end
end)

t.test("each close sweeps the opposite way from its open", function()
    for _i, anchor_top in ipairs({ false, true }) do
        local open  = reveal(open_src,  anchor_top, PageWipe.SWEEPS.slow, "B", "P").asked[2].op
        local close = reveal(close_src, anchor_top, PageWipe.SWEEPS.slow, "P", "B").asked[2].op
        assert((open == "up" and close == "down") or (open == "down" and close == "up"),
            ("anchor_top=%s opens %s and closes %s"):format(tostring(anchor_top), open, close))
    end
end)

t.test("a speed still steps the start menu's reveal, the same way round, and asks for no sweep", function()
    -- Four steps over eight rows: two rows a frame, the last frame the whole
    -- panel. Opening grows from the anchored edge; closing retracts to it.
    local cases = {
        { open_src,  false, "B", "P", { "BBBBBBPP", "BBBBPPPP", "BBPPPPPP", "PPPPPPPP" } },
        { open_src,  true,  "B", "P", { "PPBBBBBB", "PPPPBBBB", "PPPPPPBB", "PPPPPPPP" } },
        { close_src, false, "P", "B", { "BBPPPPPP", "BBBBPPPP", "BBBBBBPP", "BBBBBBBB" } },
        { close_src, true,  "P", "B", { "PPPPPPBB", "PPPPBBBB", "PPBBBBBB", "BBBBBBBB" } },
    }
    for _i, c in ipairs(cases) do
        local got = reveal(c[1], c[2], 4, c[3], c[4])
        is(got.ops, "refresh refresh refresh refresh")
        is(table.concat(got.frames, " "), table.concat(c[5], " "))
        assert(whole_panel(got.asked[4]), "the last frame is not the whole panel")
        is(got.yields, 3)
    end
end)

t.test("with no sweep, a strong close flashes each strip in turn and sends nothing more", function()
    local got = reveal(close_src, false, 4, "P", "B", false, { dither = true }, true)
    is(got.ops, "flash flash flash flash")
    is(table.concat(got.frames, " "), "BBPPPPPP BBBBPPPP BBBBBBPP BBBBBBBB")
    for _i = 1, 4 do assert(got.asked[_i].dither == true, "a strip lost the flash's dither") end
end)

t.test("a sweep that cannot be played fails the reveal, for the plain show or close to take over", function()
    -- resolveSteps never hands the start menu a sweep its screen cannot aim;
    -- if it ever did, the reveal must not pass for done. Both callers run it
    -- under a pcall and fall back to showing or closing without animation.
    for _i, src in ipairs({ open_src, close_src }) do
        local ok = pcall(reveal, src, false, PageWipe.SWEEPS.slow, "B", "P", false)
        assert(not ok, "a reveal with nothing to play it passed for played")
    end
    local menu = code_of(MENU)
    assert(menu:find("local shown = pcall(function()", 1, true), "the opening reveal lost its pcall")
    assert(menu:find("wiped = pcall(function()", 1, true), "the closing reveal lost its pcall")
end)

-- ── KOReader's side of it ──────────────────────────────────────────────────
-- What the sweep is built on, read from the KOReader tree when one is here:
-- the capability, the two calls on every screen, the reader's own order and
-- sense of direction, which a page turn follows, and where its Kindle screen
-- keeps the aim, which is where the start menu's up and down are written.
local KO = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
local function ko(path)
    local f = io.open(KO .. "/" .. path)
    if not f then return nil end
    local s = f:read("*a"); f:close()
    return s
end

t.test("KOReader: the capability and both calls exist on every device", function()
    local dev, fb = ko("frontend/device/generic/device.lua"), ko("ffi/framebuffer.lua")
    if not (dev and fb) then return t.skip("no KOReader tree here") end
    assert(dev:find("canDoSwipeAnimation = no", 1, true), "the generic device lost canDoSwipeAnimation")
    assert(fb:find("function fb:setSwipeAnimations(", 1, true), "the base screen lost setSwipeAnimations")
    assert(fb:find("function fb:setSwipeDirection(", 1, true), "the base screen lost setSwipeDirection")
end)

t.test("KOReader: the reader arms, then aims with forward, as the shelf does", function()
    local view = ko("frontend/apps/reader/modules/readerview.lua")
    if not view then return t.skip("no KOReader tree here") end
    local arm = view:find("Screen:setSwipeAnimations(true)", 1, true)
    local aim = view:find("Screen:setSwipeDirection(forward)", 1, true)
    assert(arm and aim and arm < aim, "the reader's page-turn sweep is asked for differently now")
    -- Ours, asked for real: the same two calls, in that order, `forward`
    -- meaning the same thing, and the refresh straight after.
    for _i, forward in ipairs({ true, false }) do
        local asked = {}
        local screen = { bb = { blitFrom = function() end } }
        function screen:setSwipeAnimations(on) asked[#asked + 1] = "arm " .. tostring(on) end
        function screen:setSwipeDirection(left) asked[#asked + 1] = "aim " .. tostring(left) end
        function screen:refreshUI() asked[#asked + 1] = "refresh" end
        PageWipe.run(screen, {}, { x = 0, y = 0, w = 100, h = 100 }, forward, PageWipe.SWEEPS.fast)
        is(table.concat(asked, ", "), ("arm true, aim %s, refresh, arm false"):format(tostring(forward)))
    end
end)

t.test("KOReader: the Kindle screen keeps its aim where up and down are written, turned the same way", function()
    local fb_src, header, base = ko("ffi/framebuffer_mxcfb.lua"), ko("ffi/mxcfb_kindle_h.lua"),
        ko("ffi/framebuffer.lua")
    if not (fb_src and header and base) then return t.skip("no KOReader tree here") end
    -- The driver's four values, by the names PageWipe asks ffi.C for.
    local C = {}
    local enum = assert(header:match("enum MTK_SWIPE_DIRECTION_ENUM (%b{})"), "the driver's directions moved")
    for name, value in enum:gmatch("(MTK_SWIPE_%u+) = (%d+)") do C[name] = tonumber(value) end
    for _i, name in ipairs({ "MTK_SWIPE_DOWN", "MTK_SWIPE_UP", "MTK_SWIPE_LEFT", "MTK_SWIPE_RIGHT" }) do
        assert(C[name], "KOReader no longer declares " .. name)
    end
    -- KOReader's own aim, its real lines: where it writes, and how it turns
    -- left and right for a rotated screen.
    local body = fb_src:match("\nfunction framebuffer:_MTK_SetSwipeDirection%(left%)\n(.-)\nend\n")
    assert(body, "KOReader's _MTK_SetSwipeDirection moved")
    assert(body:find("self.update_data.swipe_data.direction = swipe_direction", 1, true),
        "KOReader keeps the sweep's aim somewhere else now")
    local function bits(a, b, keep)
        local out, place = 0, 1
        while a > 0 or b > 0 do
            local x, y = a % 2, b % 2
            if keep(x, y) then out = out + place end
            a, b, place = (a - x) / 2, (b - y) / 2, place * 2
        end
        return out
    end
    local env = setmetatable({
        C = C,
        bxor = function(a, b) return bits(a, b, function(x, y) return x ~= y end) end,
        bor  = function(a, b) return bits(a, b, function(x, y) return x + y > 0 end) end,
    }, { __index = _G })
    local chunk = assert((loadstring or load)("return function(self, left)\n" .. body .. "\nend",
        "ko_aim", "t", env))
    if setfenv then setfenv(chunk, env) end
    local ko_aim = chunk()
    local function rotation(name)
        return assert(tonumber(base:match("fb%." .. name .. "%s*=%s*(%d+)")), name .. " moved")
    end
    local UPRIGHT, UPSIDE_DOWN = rotation("DEVICE_ROTATED_UPRIGHT"), rotation("DEVICE_ROTATED_UPSIDE_DOWN")
    local function ko_told(turn, left)
        local fb = { cur_rotation_mode = turn, DEVICE_ROTATED_UPRIGHT = UPRIGHT,
                     DEVICE_ROTATED_UPSIDE_DOWN = UPSIDE_DOWN, update_data = { swipe_data = {} } }
        ko_aim(fb, left)
        return fb.update_data.swipe_data.direction
    end
    -- Each quarter turn of the screen moves the driver's direction one place
    -- round the compass. KOReader's own answers for "left" over the four
    -- rotations ARE that compass, in order; its "right" sits opposite.
    local compass, place = {}, {}
    for turn = 0, 3 do
        compass[turn] = ko_told(turn, true)
        assert(place[compass[turn]] == nil, "KOReader's rotations no longer go round the compass")
        place[compass[turn]] = turn
        is(ko_told(turn, false), ko_told((turn + 2) % 4, true))
    end
    is(compass[0], C.MTK_SWIPE_LEFT)
    -- Ours for down and up, on a screen built like KOReader's, must sit on the
    -- same compass: down a quarter turn on from wherever down starts.
    local real_ffi = package.loaded["ffi"]
    package.loaded["ffi"] = { C = C }
    local ok, err = pcall(function()
        for turn = 0, 3 do
            for way, upright in pairs({ down = C.MTK_SWIPE_DOWN, up = C.MTK_SWIPE_UP }) do
                local screen = { bb = { blitFrom = function() end }, cur_rotation_mode = turn,
                                 update_data = { swipe_data = { direction = C.MTK_SWIPE_LEFT } },
                                 setSwipeAnimations = function() end, setSwipeDirection = function() end }
                local told
                function screen:refreshUI() told = self.update_data.swipe_data.direction end
                PageWipe.sweep(screen, {}, { x = 0, y = 0, w = 100, h = 100 }, way)
                is(told, compass[(place[upright] + turn) % 4])
            end
        end
    end)
    package.loaded["ffi"] = real_ffi
    if not ok then error(err, 0) end
end)

t.done()
