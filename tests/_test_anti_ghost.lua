-- tests/_test_anti_ghost.lua
-- Ghostbusters asks for "full" (GC16), not "flashui": on the Kobo Libra
-- Colour (MTK) and many Kindles KOReader drives flashui with the AUTO
-- waveform, which can pick a light one, and closing KOReader's menu left its
-- icons ghosted on the top panel.
-- Run from the plugin root: lua tests/_test_anti_ghost.lua
package.path = "./?.lua;" .. package.path
local t = dofile("tests/_helpers.lua").runner()

local mode, eink = "off", true
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(k) if k == "anti_ghosting" then return mode end end,
    isTrue = function() return false end,
    save = function() end,
}
package.loaded["device"] = { hasEinkScreen = function() return eink end }
package.loaded["lib/bookshelf_anti_ghost"] = nil
local Ghost = require("lib/bookshelf_anti_ghost")

t.test("Ghostbusters flashes with a full refresh, on e-ink only", function()
    mode, eink = "ghostbusters", true
    assert(Ghost.refresh("ui") == "full", Ghost.refresh("ui"))
    assert(Ghost.refreshFull("ui") == "full")
    eink = false
    assert(Ghost.refresh("ui") == "ui")
end)

t.test("Off and Auto keep the caller's quiet mode", function()
    eink = true
    for _i, m in ipairs({ "off", "auto" }) do
        mode = m
        assert(Ghost.refresh("ui") == "ui", m)
        assert(Ghost.refresh("partial") == "partial", m)
    end
end)

-- On a Kaleido colour panel a full flash goes out as the colour waveform
-- (KOReader promotes a dithered full refresh to GCC16 there): the greyscale
-- GC16 that carried a change left the old picture in the coloured top panel
-- (Kobo Libra Colour, Colour panel dithering off), the colour one none.
t.test("a full flash on a colour panel is sent dithered, whatever the shelf's own flag", function()
    local D = package.loaded["device"]
    local kaleido, colour = true, true
    D.hasKaleidoWfm = function() return kaleido end
    D.screen = { isColorEnabled = function() return colour end }
    assert(Ghost.colourFlash() == true)
    assert(Ghost.dither("full", nil) == true, "the flash went out greyscale")
    assert(Ghost.dither("full", false) == true)
    assert(Ghost.dither("ui", nil) == nil, "a quiet refresh was dithered")
    assert(Ghost.dither("ui", true) == true, "the shelf's own dither (Colour panel dithering) was dropped")
    colour = false
    assert(Ghost.colourFlash() == false, "colour off is greyscale to KOReader")
    assert(Ghost.dither("full", nil) == nil)
    kaleido, colour = false, true
    assert(Ghost.colourFlash() == false)
    D.hasKaleidoWfm, D.screen = nil, nil
    assert(Ghost.colourFlash() == false, "a device without the question")
end)

t.test("dirty() sends refresh()'s mode with the colour flash's dither", function()
    local D = package.loaded["device"]
    D.hasKaleidoWfm = function() return true end
    D.screen = { isColorEnabled = function() return true end }
    local got
    package.loaded["ui/uimanager"] = { setDirty = function(_s, w, m, r, d) got = { w = w, m = m, r = r, d = d } end }
    mode, eink = "ghostbusters", true
    local w = { dithered = nil }
    Ghost.dirty(w, "ui")
    assert(got.w == w and got.m == "full" and got.r == nil and got.d == true)
    Ghost.dirty("all", "ui", { x = 1 })
    assert(got.w == "all" and got.r.x == 1 and got.d == true)
    mode = "off"
    Ghost.dirty(w, "ui")
    assert(got.m == "ui" and got.d == nil, "Off flashed or dithered")
    w.dithered = true
    Ghost.dirty(w, "ui")
    assert(got.d == true, "the widget's own dither was dropped")
    D.hasKaleidoWfm, D.screen = nil, nil
end)

t.test("the start menu's wiped close flashes the Ghostbusters way", function()
    local s = io.open("lib/bookshelf_start_menu.lua"):read("*a")
    assert(not s:find('setDirty(nil, "flashui"', 1, true), "a literal flashui is back")
end)

t.done()
