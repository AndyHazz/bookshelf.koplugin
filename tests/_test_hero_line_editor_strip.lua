-- tests/_test_hero_line_editor_strip.lua
-- The hero line editor's preview, Save and Cancel when the status line is on
-- the expanded shelf's strip or over the micro modules (bw:_statusOnStrip).
--
-- Usage (from plugin root): lua tests/_test_hero_line_editor_strip.lua
--
-- Why this suite exists: there the status line is not in a hero card. The
-- preview used to swap the hero card's right column anyway; expanded keeps a
-- hero card off screen for the swipe back, so the swap "worked", changed
-- nothing visible, and a bigger font only showed at the next rebuild, after
-- Save included (maintainer). On the strip the draft has to reach read()
-- (Regions.preview) and the shelf has to rebuild, because the strip's height
-- is part of the layout. In the book hero the swap is still the preview.
--
-- Real: lib/bookshelf_hero_line_editor.lua and lib/bookshelf_hero_regions.lua.
-- Stubbed: the shared editor (captures the spec it is handed), the settings
-- store, and UIManager's scheduler.

package.path = "./?.lua;./?/init.lua;" .. package.path

local stored
package.loaded["lib/bookshelf_settings_store"] = {
    read   = function(k) if k == "hero_regions" then return stored end end,
    save   = function(k, v) if k == "hero_regions" then stored = v end end,
    delete = function(k) if k == "hero_regions" then stored = nil end end,
}
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["lib/bookshelf_hero_bar"] = { availableStyles = function() return {} end }

local SPEC
package.loaded["lib/bookshelf_line_editor"] = {
    edit = function(spec) SPEC = spec end,
}

local scheduled, dirty = {}, {}
package.loaded["ui/uimanager"] = {
    scheduleIn = function(_s, secs, fn) scheduled[#scheduled + 1] = { secs = secs, fn = fn } end,
    unschedule = function(_s, fn)
        for i = #scheduled, 1, -1 do
            if scheduled[i].fn == fn then table.remove(scheduled, i) end
        end
    end,
    setDirty = function(_s, w, mode) dirty[#dirty + 1] = { w = w, mode = mode } end,
}

local Regions = require("lib/bookshelf_hero_regions")
local LineEditor = dofile("lib/bookshelf_hero_line_editor.lua")
local t = dofile("tests/_helpers.lua").runner()

local function eq(a, e, msg)
    if a ~= e then error((msg or "") .. " expected=" .. tostring(e) .. " got=" .. tostring(a), 2) end
end

-- A shelf that records what was asked of it. `strip` says where the status
-- line is drawn: on the strip (expanded or micro) or in the book hero.
-- `seen` is the status size read() answered with at each rebuild, which is
-- what the real rebuild would lay the strip out from.
local function shelf(strip)
    local bw = { rebuilds = 0, swaps = 0, seen = {} }
    function bw:_statusOnStrip() return strip end
    function bw:_rebuild()
        self.rebuilds = self.rebuilds + 1
        self.seen[#self.seen + 1] = Regions.read().status.font_size
    end
    function bw:_swapHeroRightColumnInPlace(regions)
        self.swaps = self.swaps + 1
        self.swapped = regions
        return not strip
    end
    return bw
end

local function open(bw, key)
    stored, SPEC, scheduled, dirty = nil, nil, {}, {}
    Regions.invalidateCache()
    LineEditor.show(key or "status", bw)
    assert(SPEC, "the editor was not opened")
    return SPEC
end

local function draftOf(spec, size)
    local d = {}
    for k, v in pairs(spec.line) do d[k] = v end
    d.font_size = size
    return d
end

local function runScheduled()
    local due = scheduled
    scheduled = {}
    for _i, s in ipairs(due) do s.fn() end
end

local DEFAULT = Regions.read().status.font_size

t.test("on the strip a preview reaches read() and rebuilds once the taps pause, no swap", function()
    local bw = shelf(true)
    local spec = open(bw)
    spec.on_preview(draftOf(spec, 30))
    spec.on_preview(draftOf(spec, 31))
    eq(bw.swaps, 0, "the off-screen hero card was swapped")
    eq(#scheduled, 1, "each tap queued its own rebuild")
    eq(bw.rebuilds, 0, "the rebuild did not wait for the taps to pause")
    eq(Regions.read().status.font_size, 31, "read() does not answer with the draft")
    eq(stored, nil, "a preview wrote to settings")
    runScheduled()
    eq(bw.rebuilds, 1)
    eq(bw.seen[1], 31, "the rebuild laid the strip out from the stored size")
    eq(dirty[1] and dirty[1].w, bw, "the rebuilt shelf was not repainted")
end)

t.test("on the strip Save writes, rebuilds at once and ends the preview", function()
    local bw = shelf(true)
    local spec = open(bw)
    spec.on_preview(draftOf(spec, 26))
    spec.on_save(draftOf(spec, 26))
    eq(#scheduled, 0, "a preview rebuild was left queued after Save")
    eq(bw.rebuilds, 1, "Save did not rebuild the strip")
    eq(bw.seen[1], 26)
    eq(stored and stored.status and stored.status.font_size, 26, "Save did not write")
    eq(bw.swaps, 0)
    Regions.invalidateCache()
    eq(Regions.read().status.font_size, 26, "the saved size is not what read() answers")
end)

t.test("on the strip Cancel puts the stored size back and rebuilds", function()
    local bw = shelf(true)
    local spec = open(bw)
    spec.on_preview(draftOf(spec, 40))
    spec.on_cancel()
    eq(#scheduled, 0, "a preview rebuild was left queued after Cancel")
    eq(bw.rebuilds, 1, "Cancel did not rebuild the strip")
    eq(bw.seen[1], DEFAULT, "Cancel left the draft on the strip")
    eq(Regions.read().status.font_size, DEFAULT, "the draft outlived Cancel")
    eq(bw.swaps, 0)
end)

t.test("in the book hero the preview is still the swap, with no rebuild", function()
    local bw = shelf(false)
    local spec = open(bw)
    spec.on_preview(draftOf(spec, 22))
    eq(bw.swaps, 1, "the book hero lost its live preview")
    eq(bw.swapped.status.font_size, 22)
    eq(#scheduled, 0); eq(bw.rebuilds, 0)
    spec.on_cancel()
    eq(bw.swaps, 2, "Cancel did not swap the stored line back")
    eq(bw.rebuilds, 0)
end)

t.test("only the status line goes through the strip: other regions keep the swap", function()
    local bw = shelf(true)
    local spec = open(bw, "title")
    local d = {}
    for k, v in pairs(spec.line) do d[k] = v end
    d.font_size = 33
    spec.on_preview(d)
    eq(bw.swaps, 1, "the title's preview stopped swapping")
    eq(#scheduled, 0); eq(bw.rebuilds, 0)
end)

t.test("a shelf without the strip check (older callers) takes the swap", function()
    local bw = shelf(true)
    bw._statusOnStrip = nil
    local spec = open(bw)
    spec.on_preview(draftOf(spec, 28))
    eq(bw.swaps, 1); eq(#scheduled, 0)
end)

-- Settings:_toggleRegionEnabled, the status row's on/off switch in the menu:
-- on the strip, turning the line off or on gives back or takes its room, so
-- it rebuilds too. Run from source against the real Regions.
local src = io.open("lib/bookshelf_settings.lua"):read("*a")
local TOGGLE = assert(src:match("\nfunction Settings:_toggleRegionEnabled%(key, touchmenu_instance%)\n(.-)\nend\n"),
    "_toggleRegionEnabled missing")
local toggle = assert(load("return function(self, key, touchmenu_instance)\n" .. TOGGLE .. "\nend", "toggle", "t", {
    require = function(name)
        assert(name == "lib/bookshelf_hero_regions", "unexpected require " .. name)
        return Regions
    end,
    UIManager = package.loaded["ui/uimanager"],
}))()

t.test("the status switch rebuilds the strip, and still swaps in the book hero", function()
    local bw = shelf(true)
    open(bw)
    local updates = 0
    local menu = { updateItems = function() updates = updates + 1 end }
    local was = Regions.read().status.disabled == true
    toggle({ _bw = bw }, "status", menu)
    eq(Regions.read().status.disabled == true, not was, "the switch did not flip")
    eq(bw.rebuilds, 1, "the strip was not rebuilt")
    eq(bw.swaps, 0, "the off-screen hero card was swapped")
    eq(dirty[1] and dirty[1].w, bw)
    eq(updates, 1)

    local hero = shelf(false)
    open(hero)
    toggle({ _bw = hero }, "status", menu)
    eq(hero.swaps, 1); eq(hero.rebuilds, 0)

    local other = shelf(true)
    open(other, "title")
    toggle({ _bw = other }, "title", menu)
    eq(other.swaps, 1, "another region on the expanded shelf stopped swapping")
    eq(other.rebuilds, 0)
end)

t.done()
