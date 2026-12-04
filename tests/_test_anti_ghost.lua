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

t.test("the start menu's wiped close flashes the Ghostbusters way", function()
    local s = io.open("lib/bookshelf_start_menu.lua"):read("*a")
    assert(not s:find('setDirty(nil, "flashui"', 1, true), "a literal flashui is back")
end)

t.done()
