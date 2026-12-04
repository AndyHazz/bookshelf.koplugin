-- tests/_test_pick_color_pair.lua
-- Settings:_pickColorPair: the settings seam for the pair picker (a box's
-- background and text in one picker). Each slot writes its own key, the night
-- slot pre-inverted as _pickColor writes it; a store (a series' box look)
-- keeps plain "bg" / "fg" keys and the colours as picked. Default clears
-- both, Cancel restores both, and one debounced refresh covers both slots.
--
-- Usage (from plugin root): lua tests/_test_pick_color_pair.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

-- ── Stubs bookshelf_settings.lua needs to load ──────────────────────────────
local lua_store = { migrated = true }
package.loaded["datastorage"] = { getSettingsDir = function() return "/tmp/bookshelf-pick-pair-test" end }
package.loaded["logger"] = { dbg = function() end, info = function() end, warn = function() end, err = function() end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function(_p, a) return a == "mode" and "file" or nil end }
package.loaded["luasettings"] = { open = function()
    return { readSetting = function(_, k) return lua_store[k] end, saveSetting = function(_, k, v) lua_store[k] = v end,
             delSetting = function(_, k) lua_store[k] = nil end, flush = function() end,
             isTrue = function(_, k) return lua_store[k] == true end }
end }
_G.G_reader_settings = { readSetting = function() return nil end, delSetting = function() end,
                         isTrue = function() return false end }
package.loaded["lib/bookshelf_settings_store"] = dofile("lib/bookshelf_settings_store.lua")
package.loaded["ui/widget/menu"] = {}
package.loaded["ui/widget/notification"] = {}
package.loaded["ui/widget/spinwidget"] = {}
package.loaded["ffi/util"] = { template = function(s) return s end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end,
    ngettext = function(s, p, n) return n == 1 and s or p end }
package.loaded["lib/bookshelf_fonts"] = {}

local colour_screen = true
package.loaded["device"] = { screen = {
    getWidth = function() return 600 end, getHeight = function() return 800 end,
    scaleBySize = function(_, n) return n end,
    isColorEnabled = function() return colour_screen end,
} }

-- UIManager: scheduleIn is recorded, not run, so the debounce can be watched.
local scheduled, sched_calls
package.loaded["ui/uimanager"] = {
    show = function() end, close = function() end, setDirty = function() end,
    scheduleIn = function(_, _s, f) sched_calls = sched_calls + 1; scheduled[f] = true end,
    unschedule = function(_, f) scheduled[f] = nil end,
}
local function fireScheduled()
    local fs = {}
    for f in pairs(scheduled) do fs[#fs + 1] = f end
    for _i, f in ipairs(fs) do scheduled[f] = nil; f() end
end

-- The edit slot: "" (day) or "_night".
local suffix = ""
package.loaded["lib/bookshelf_cover_progress"] = {
    editSuffix = function() return suffix end,
    rawColors = function() return {} end,
}
local function inv(v)
    if v.grey then return { grey = 255 - v.grey } end
    local r, g, b = tonumber(v.hex:sub(2, 3), 16), tonumber(v.hex:sub(4, 5), 16), tonumber(v.hex:sub(6, 7), 16)
    return { hex = string.format("#%02X%02X%02X", 255 - r, 255 - g, 255 - b) }
end
package.loaded["lib/bookshelf_color"] = {
    toStorageShape = function(hex) return { hex = hex:upper() } end,
    invertValue = inv,
    defaultHexFor = function() return nil end,
}

-- The theme seam: an in-memory table.
local tp = {}
local function snap(v) return { value = v } end
package.loaded["lib/bookshelf_theme_pack"] = {
    partRead = function(k) return tp[k] end,
    partSave = function(k, v) tp[k] = v end,
    partDelete = function(k) tp[k] = nil end,
    partSnapshot = function(k) return snap(tp[k]) end,
    partRestore = function(k, s) tp[k] = s.value end,
}

-- Ornaments' deferred-write window, counted.
local orn_begin, orn_end = 0, 0
package.loaded["lib/bookshelf_ornaments"] = {
    _defer = false,
    beginDeferred = function() orn_begin = orn_begin + 1 end,
    endDeferred = function() orn_end = orn_end + 1 end,
}

package.loaded["lib/bookshelf_settings"] = nil
local Settings = dofile("lib/bookshelf_settings.lua")

local spec
Settings._plugin = {
    showColorPairPicker = function(_self, s) spec = s end,
    hideMenu = function() return function() end end,
}

local function reset()
    for k in pairs(tp) do tp[k] = nil end
    scheduled, sched_calls = {}, 0
    suffix, colour_screen, spec = "", true, nil
    orn_begin, orn_end = 0, 0
end

local function panelPair()
    return {
        bg = { raw_key = "panel_color", field = "panel_color", default_pct = 0 },
        fg = { raw_key = "panel_ink", field = "panel_ink", default_pct = 100, auto = true },
        sample = "Sample",
        start = "bg",
    }
end

local function open(pair, store)
    local refreshed = 0
    Settings:_pickColorPair(pair or panelPair(), "Box colors", nil,
        function() refreshed = refreshed + 1 end, nil, store)
    assert(spec, "no pair picker opened")
    return function() return refreshed end
end

t.test("the spec: title, sample, start, labels, both slots", function()
    reset()
    open()
    eq(spec.title, "Box colors"); eq(spec.sample, "Sample"); eq(spec.start, "bg")
    eq(spec.slots.bg.label, "Background"); eq(spec.slots.fg.label, "Text")
    eq(spec.greys, false)
    assert(spec.on_closed, "no close hook")
end)

t.test("writes each slot to its own key in the edit slot", function()
    reset()
    suffix = "_night"
    open()
    -- No night pre-inversion asserted here: see the next test.
    spec.slots.bg.on_apply("#102030")
    spec.slots.fg.on_apply("#FFFFFF")
    assert(tp.panel_color_night, "bg not written to panel_color_night")
    assert(tp.panel_ink_night, "fg not written to panel_ink_night")
    eq(tp.panel_color, nil); eq(tp.panel_ink, nil)
    reset()
    open()
    spec.slots.bg.on_apply("#102030")
    spec.slots.fg.on_apply("#405060")
    eq(tp.panel_color.hex, "#102030"); eq(tp.panel_ink.hex, "#405060")
end)

t.test("night slot pre-inverted per key", function()
    reset()
    suffix = "_night"
    open()
    spec.slots.bg.on_apply("#000000")
    spec.slots.fg.on_apply("#102030")
    eq(tp.panel_color_night.hex, "#FFFFFF")
    eq(tp.panel_ink_night.hex, "#EFDFCF")
end)

t.test("night slot shows the stored colour turned back", function()
    reset()
    suffix = "_night"
    tp.panel_color_night = { hex = "#FFFFFF" }
    open()
    eq(spec.slots.bg.current_hex, "#000000")
end)

t.test("store: no suffix, no inversion", function()
    reset()
    suffix = "_night"
    local st, flushed = {}, 0
    local store = {
        partRead = function(k) return st[k] end,
        partSave = function(k, v) st[k] = v end,
        partDelete = function(k) st[k] = nil end,
        partSnapshot = function(k) return snap(st[k]) end,
        partRestore = function(k, s) st[k] = s.value end,
        flush = function() flushed = flushed + 1 end,
    }
    st.bg = { hex = "#112233" }
    local refreshed = open(nil, store)
    eq(spec.slots.bg.current_hex, "#112233", "a store's colour is shown as stored")
    spec.slots.bg.on_apply("#000000")
    spec.slots.fg.on_apply("#102030")
    eq(st.bg.hex, "#000000"); eq(st.fg.hex, "#102030")
    eq(next(tp), nil, "the theme seam was written")
    eq(flushed, 0, "flushed before the picker closed")
    spec.on_closed()
    eq(refreshed(), 1, "the pending refresh did not fire as it closed")
    eq(flushed, 1, "the store's deferred writes were not flushed as it closed")
end)

t.test("store: a non-integer or out-of-range grey is clamped to a byte", function()
    reset()
    local st = { bg = { grey = 127.6 }, fg = { grey = 300 } }
    local store = {
        partRead = function(k) return st[k] end, partSave = function() end,
        partDelete = function() end, partSnapshot = function(k) return snap(st[k]) end,
        partRestore = function() end,
    }
    open(nil, store)
    eq(spec.slots.bg.current_hex, "#808080")
    eq(spec.slots.fg.current_hex, "#FFFFFF")
end)

t.test("a themed store keeps colours as the theme does; a plain store keeps them as picked", function()
    local function mkstore(themed)
        local st = {}
        return st, {
            themed = themed,
            partRead = function(k) return st[k] end,
            partSave = function(k, v) st[k] = v end,
            partDelete = function(k) st[k] = nil end,
            partSnapshot = function(k) return snap(st[k]) end,
            partRestore = function(k, s) st[k] = s.value end,
        }
    end
    -- Colour: raw_key + edit suffix, night pre-inverted, as the theme path.
    reset()
    suffix = "_night"
    local st, store = mkstore(true)
    open(nil, store)
    spec.slots.bg.on_apply("#000000")
    spec.slots.fg.on_apply("#102030")
    eq(st.panel_color_night.hex, "#FFFFFF"); eq(st.panel_ink_night.hex, "#EFDFCF")
    eq(st.bg, nil); eq(st.fg, nil); eq(next(tp), nil, "the theme seam was written")
    -- Greys: the same bytes the theme path stores.
    reset()
    suffix, colour_screen = "_night", false
    open()
    spec.slots.bg.on_apply("#808080")
    local want = tp.panel_color_night
    assert(want and want.grey, "theme path stored no grey")
    reset()
    suffix, colour_screen = "_night", false
    st, store = mkstore(true)
    open(nil, store)
    spec.slots.bg.on_apply("#808080")
    eq(st.panel_color_night.grey, want.grey)
    -- No flag: literal "bg" / "fg", as picked (no inversion, grey as is).
    reset()
    suffix = "_night"
    st, store = mkstore(nil)
    open(nil, store)
    spec.slots.bg.on_apply("#000000")
    eq(st.bg.hex, "#000000"); eq(st.panel_color_night, nil)
    reset()
    suffix, colour_screen = "_night", false
    st, store = mkstore(nil)
    open(nil, store)
    spec.slots.bg.on_apply("#808080")
    eq(st.bg.grey, 0x80)
end)

t.test("cancel restores both", function()
    reset()
    tp.panel_color = { hex = "#AABBCC" }
    open()
    spec.slots.bg.on_apply("#102030")
    spec.slots.fg.on_apply("#405060")
    spec.slots.bg.on_revert()
    spec.slots.fg.on_revert()
    eq(tp.panel_color.hex, "#AABBCC")
    eq(tp.panel_ink, nil)
end)

t.test("default clears both", function()
    reset()
    tp.panel_color = { hex = "#AABBCC" }; tp.panel_ink = { hex = "#000000" }
    open()
    spec.slots.bg.on_default(); spec.slots.fg.on_default()
    eq(tp.panel_color, nil); eq(tp.panel_ink, nil)
end)

t.test("one debounced refresh", function()
    reset()
    local refreshed = open()
    spec.slots.bg.on_apply("#102030")
    spec.slots.fg.on_apply("#405060")
    eq(refreshed(), 0, "a tap refreshed at once")
    local n = 0
    for _f in pairs(scheduled) do n = n + 1 end
    eq(n, 1, "more than one refresh pending")
    fireScheduled()
    eq(refreshed(), 1)
    spec.on_closed()
    eq(refreshed(), 1, "closing refreshed again with nothing pending")
    eq(orn_begin, 1); eq(orn_end, 1)
end)

t.test("fg auto: an Auto tile, marked when unset, that clears the key", function()
    reset()
    open()
    local at = spec.slots.fg.auto_tile
    assert(at, "no Auto tile")
    eq(at.label, "Auto"); eq(at.selected, true)
    eq(spec.slots.bg.auto_tile, nil, "bg has an Auto tile")
    reset()
    tp.panel_ink = { hex = "#123456" }
    local refreshed = open()
    eq(spec.slots.fg.auto_tile.selected, false)
    spec.slots.fg.auto_tile.on_tap()
    eq(tp.panel_ink, nil)
    fireScheduled()
    eq(refreshed(), 1)
end)

t.test("a slot's special tile is passed through", function()
    reset()
    local tile = { label = "Wood", selected = true, on_tap = function() end }
    local pair = panelPair()
    pair.bg.special_tile = tile
    open(pair)
    eq(spec.slots.bg.special_tile, tile)
    eq(spec.slots.bg.current_hex, nil, "a swatch marked with the tile on")
end)

t.test("greyscale: greys, a seen grey stored as the byte that paints it", function()
    reset()
    colour_screen = false
    open()
    eq(spec.greys, true)
    spec.slots.bg.on_apply("#404040")
    eq(tp.panel_color.grey, 0x40)
    reset()
    colour_screen = false
    suffix = "_night"
    open()
    spec.slots.bg.on_apply("#404040")
    eq(tp.panel_color_night.grey, 0xFF - 0x40, "the night slot's grey is not pre-inverted")
end)

t.test("greyscale with a store: stored as seen, in night mode too", function()
    reset()
    colour_screen = false
    suffix = "_night"
    local st = {}
    local store = {
        partRead = function(k) return st[k] end, partSave = function(k, v) st[k] = v end,
        partDelete = function(k) st[k] = nil end, partSnapshot = function(k) return snap(st[k]) end,
        partRestore = function(k, s) st[k] = s.value end,
    }
    st.bg = { grey = 0x40 }
    open(nil, store)
    eq(spec.slots.bg.current_hex, "#404040")
    spec.slots.fg.on_apply("#C0C0C0")
    eq(st.fg.grey, 0xC0)
end)

t.test("default_hex: an unset slot's hex field and preview", function()
    reset()
    local pair = panelPair()
    pair.bg.default_hex = "#8a6a4a"
    pair.fg.default_hex = "#FFFFFF"
    open(pair)
    eq(spec.slots.bg.current_hex, nil)
    eq(spec.slots.bg.hex_text, "#8A6A4A")
    eq(spec.slots.fg.hex_text, "#FFFFFF", "Auto on: the preview still needs the unset text colour")
    reset()
    suffix = "_night"
    tp.panel_color_night = { hex = "#FFFFFF" }
    open(pair)
    eq(spec.slots.bg.current_hex, "#000000", "a stored colour lost to default_hex")
    eq(spec.slots.bg.hex_text, nil)
end)

t.test("default_hex with a store, on a greyscale screen in night mode: the chip as given", function()
    reset()
    colour_screen = false
    suffix = "_night"
    local st = {}
    local store = {
        partRead = function(k) return st[k] end, partSave = function(k, v) st[k] = v end,
        partDelete = function(k) st[k] = nil end, partSnapshot = function(k) return snap(st[k]) end,
        partRestore = function(k, s) st[k] = s.value end,
    }
    local pair = panelPair()
    pair.bg.default_hex = "#404040"
    open(pair, store)
    eq(spec.slots.bg.current_hex, "#404040")
end)

t.done()
