-- tests/_test_color_pair_rows.lua
-- Colors menu: each pair of colour rows (panels, badges, folder labels, selected
-- shelf) is ONE row that opens the pair picker (Settings:_pickColorPair). Tap
-- passes the right keys, fields, sample and refresh; long-press clears both keys
-- in the edit slot; the label reads "name: text on background".
--
-- Usage (from plugin root): lua tests/_test_color_pair_rows.lua

package.path = "./?.lua;./?/init.lua;" .. package.path

local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

-- ── Settings-store backing (same in-memory pattern as _test_settings_store) ──
local lua_store = { migrated = true }
package.loaded["datastorage"] = {
    getSettingsDir = function() return "/tmp/bookshelf-color-pair-rows-test" end,
}
package.loaded["logger"] = {
    dbg = function() end, info = function() end,
    warn = function() end, err = function() end,
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(_path, attr)
        if attr == "mode" then return "file" end
        return nil
    end,
}
package.loaded["luasettings"] = {
    open = function(_self, _path)
        return {
            readSetting = function(_, k) return lua_store[k] end,
            saveSetting = function(_, k, v) lua_store[k] = v end,
            delSetting  = function(_, k) lua_store[k] = nil end,
            flush       = function() end,
            isTrue      = function(_, k) return lua_store[k] == true end,
            nilOrTrue   = function(_, k)
                local v = lua_store[k]; return v == nil or v == true
            end,
        }
    end,
}
_G.G_reader_settings = {
    readSetting = function(_, k) return nil end,
    delSetting  = function(_, k) end,
    -- The colour rows ask for night_mode to decide which key suffix to write and
    -- which way round "% black" reads. Day mode keeps both straightforward.
    isTrue      = function(_, k) return false end,
}
local BookshelfSettings = dofile("lib/bookshelf_settings_store.lua")
package.loaded["lib/bookshelf_settings_store"] = BookshelfSettings

local function resetStore()
    for k in pairs(lua_store) do lua_store[k] = nil end
    lua_store.migrated = true
end

-- ── KOReader widget stubs bookshelf_settings.lua needs just to load ─────────
package.loaded["ui/widget/menu"]         = {}
package.loaded["ui/widget/notification"] = {}
package.loaded["ui/widget/spinwidget"]   = {}
package.loaded["ffi/util"]               = { template = function(s, ...)
    local a = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
end }
package.loaded["lib/bookshelf_i18n"]     = {
    gettext = function(s) return s end,
    ngettext = function(s, p, n) return n == 1 and s or p end,
}
package.loaded["lib/bookshelf_fonts"]    = {}

-- Real bookshelf_focus.lua has no requires of its own; Focus.reinit no-ops
-- when dialog.reinit is absent (our stub dialogs never set it), so loading
-- it for real needs no stubbing.
package.loaded["lib/bookshelf_focus"] = nil

-- UIManager: record calls instead of doing anything.
local ui_calls
package.loaded["ui/uimanager"] = {
    show     = function(_, w) ui_calls[#ui_calls + 1] = { op = "show", w = w } end,
    -- refreshtype/region are captured too: a close with no refreshtype reaches
    -- _refresh(nil), which KOReader DROPS, so an opaque full-screen widget must
    -- pass them explicitly or nothing is flushed to an e-ink panel.
    close    = function(_, w, refreshtype, region)
        ui_calls[#ui_calls + 1] = { op = "close", w = w,
                                    refreshtype = refreshtype, region = region }
    end,
    setDirty = function(_, w, kind) ui_calls[#ui_calls + 1] = { op = "setDirty", w = w, kind = kind } end,
    -- The nudge's preview waits for the taps to pause; here it runs at once.
    scheduleIn = function(_, _t, f) f() end,
    unschedule = function() end,
}

-- ButtonDialog: hand back the plain constructor table untouched. No
-- .reinit/.movable fields, so Focus.reinit() and the `if dialog.movable`
-- guards both no-op exactly as they would for a dialog nobody ever dragged.
package.loaded["ui/widget/buttondialog"] = {
    new = function(_, o) return o end,
}
-- The size nudges are a page now (Settings:_nudgePage over PageDialog):
-- show() records the spec as the "dialog", the way ButtonDialog's stub does.
package.loaded["lib/bookshelf_page_dialog"] = {
    show = function(o)
        o.refresh = function() end
        package.loaded["ui/uimanager"]:show(o)
        return o
    end,
}

-- StartMenu / ReviewsModal: bespoke fakes wired up per-test below (the real
-- modules are full widget trees; bookshelf_settings.lua only ever touches
-- their `._live` preview handle and a couple of opener methods).
local StartMenuStub = { _live = nil }
package.loaded["lib/bookshelf_start_menu"] = StartMenuStub
local ReviewsModalStub = { _live = nil }
package.loaded["lib/bookshelf_reviews_modal"] = ReviewsModalStub

-- lib/bookshelf_space (required at load) needs a device to require; it reads
-- screen only at call time.
package.loaded["device"] = package.loaded["device"] or { screen = {
    getWidth = function() return 600 end, getHeight = function() return 800 end,
    scaleBySize = function(_, n) return n end,
    isColorEnabled = function() return true end,
} }

local raw = {}
local suffix = ""
package.loaded["ffi/blitbuffer"] = {
    COLOR_WHITE = "white", COLOR_BLACK = "black",
    Color8      = function(n) return { grey = n } end,
    ColorRGB32  = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end,
}
package.loaded["lib/bookshelf_cover_progress"] = {
    modeSuffix   = function() return suffix end,
    editSuffix   = function() return suffix end,
    setEditSlot  = function() end,
    rawColors    = function() return raw end,
    favoriteIcon = function() return "heart" end,
    badgeMode    = function() return "heart" end,
}
local tp_deleted = {}
package.loaded["lib/bookshelf_theme_pack"] = {
    partRead = function() return nil end,
    partSave = function() end,
    partSnapshot = function() return {} end,
    partRestore = function() end,
    partDelete = function(k) tp_deleted[#tp_deleted + 1] = k end,
    partClear = function() end,
}

local CHIP_RECT = { x = 20, y = 300, w = 1224, h = 60 }
local bw
local function makeBw()
    bw = { rebuild_count = 0, _rebuild = function(self) self.rebuild_count = self.rebuild_count + 1 end,
           _chip_bar = { recolour_count = 0,
               dimen = { x = CHIP_RECT.x, y = CHIP_RECT.y, w = CHIP_RECT.w, h = CHIP_RECT.h },
               recolour = function(self) self.recolour_count = self.recolour_count + 1; return CHIP_RECT end } }
    return bw
end

package.loaded["lib/bookshelf_settings"] = nil
local Settings = dofile("lib/bookshelf_settings.lua")

local spec_seen
local function setup()
    for k in pairs(raw) do raw[k] = nil end
    tp_deleted, ui_calls = {}, {}
    suffix, spec_seen = "", nil
    Settings._bw = makeBw()
    Settings._plugin = {
        hideMenu = function() return function() end end,
        showColorPairPicker = function(_self, s) spec_seen = s end,
        showColorPicker = function() error("a pair row opened the single picker") end,
        ui = {},
    }
end

local function tm() return { n = 0, updateItems = function(self) self.n = self.n + 1 end } end
local function label(it) return it.text or (it.text_func and it.text_func()) or "" end
local function find(items, prefix)
    for _i, it in ipairs(items) do
        if label(it):find(prefix, 1, true) == 1 then return it end
    end
end
local function has(items, s)
    for _i, it in ipairs(items) do
        if label(it):find(s, 1, true) then return true end
    end
    return false
end

-- name, old row labels, expected bg/fg, sample, hold keys
local PAIRS = {
    { name = "Panel colors", old = { "Panel color:", "Panel text:" },
      bg = { "panel_color", "panel_color", 0 }, fg = { "panel_ink", "panel_ink", 100 },
      sample = "12:30  85%", clears = { "panel_color", "panel_ink" } },
    { name = "Badge colors", old = { "Badge foreground", "Badge background" },
      bg = { "badge_bg", "badge_bg", 0 }, fg = { "badge_fg", "badge_fg", 100 },
      sample = "3/12", clears = { "badge_bg", "badge_fg" } },
    { name = "Folder label colors", old = { "Folder overlay background", "Folder text color" },
      bg = { "folder_overlay_bg", "folder_bg", 20 }, fg = { "folder_overlay_fg", "folder_fg", 100 },
      sample = "Folder", clears = { "folder_overlay_bg", "folder_overlay_fg" } },
    { name = "Selected shelf colors", old = { "Selected shelf background", "Selected shelf text" },
      bg = { "chip_selected_bg", "chip_selected_bg", 100 }, fg = { "chip_selected_fg", "chip_selected_fg", 0 },
      sample = "Shelf", clears = { "chip_selected_bg", "chip_selected_fg" } },
}

for _i, p in ipairs(PAIRS) do
    t.test(p.name .. ": one row, the two old rows gone", function()
        setup()
        local items = Settings:_colorsSubItems()
        assert(find(items, p.name .. ":"), "no " .. p.name .. " row")
        for _j, old in ipairs(p.old) do
            assert(not has(items, old), "the old row is still there: " .. old)
        end
    end)

    t.test(p.name .. ": tap opens the pair picker with the right keys", function()
        setup()
        local row = find(Settings:_colorsSubItems(), p.name .. ":")
        row.callback(tm())
        assert(spec_seen, "no pair picker opened")
        eq(spec_seen.title, p.name)
        eq(spec_seen.sample, p.sample)
        eq(spec_seen.start, "bg")
        assert(spec_seen.slots.bg and spec_seen.slots.fg, "a slot is missing")
    end)

    t.test(p.name .. ": the pair def carries the old rows' keys, fields and defaults", function()
        setup()
        local seen
        local real = Settings._pickColorPair
        Settings._pickColorPair = function(_self, pair) seen = pair end
        local row = find(Settings:_colorsSubItems(), p.name .. ":")
        row.callback(tm())
        Settings._pickColorPair = real
        eq({ seen.bg.raw_key, seen.bg.field, seen.bg.default_pct }, p.bg)
        eq({ seen.fg.raw_key, seen.fg.field, seen.fg.default_pct }, p.fg)
        eq(seen.sample, p.sample)
        eq(seen.fg.auto, p.name == "Panel colors" and true or nil, "Auto is the panel text's alone")
    end)

    t.test(p.name .. ": hold clears both keys in the edit slot, one menu update", function()
        setup()
        suffix = "_night"
        local row = find(Settings:_colorsSubItems(), p.name .. ":")
        local menu = tm()
        row.hold_callback(menu)
        eq(tp_deleted, { p.clears[1] .. "_night", p.clears[2] .. "_night" })
        eq(menu.n, 1)
    end)

    t.test(p.name .. ": the text reads fg on bg", function()
        setup()
        raw[p.bg[2]] = { grey = 10 }
        raw[p.fg[2]] = { grey = 200 }
        local txt = label(find(Settings:_colorsSubItems(), p.name .. ":"))
        local fg_txt = Settings.valueText(raw[p.fg[2]])
        local bg_txt = Settings.valueText(raw[p.bg[2]])
        assert(fg_txt ~= bg_txt, "the two values must differ for this check")
        local a, b = txt:find(" on ", 1, true)
        assert(a, "no 'on' in " .. txt)
        local before, after = txt:sub(1, a - 1), txt:sub(b + 1)
        assert(before:find(fg_txt, 1, true), "fg value not before 'on': " .. txt)
        assert(not before:find(bg_txt, 1, true) or fg_txt:find(bg_txt, 1, true), "bg value before 'on': " .. txt)
        eq(after, bg_txt, "bg value not after 'on'")
    end)
end

t.test("Panel colors: unset text with a panel color shows Auto", function()
    setup()
    raw.panel_color = { grey = 40 }
    local txt = label(find(Settings:_colorsSubItems(), "Panel colors:"))
    assert(txt:find("Auto on", 1, true), txt)
    raw.panel_ink = { grey = 255 }
    txt = label(find(Settings:_colorsSubItems(), "Panel colors:"))
    assert(not txt:find("Auto", 1, true), txt)
end)

t.test("Wallpaper's panel colors: the same single row, on the shelf's slot", function()
    setup()
    local rows = Settings:_panelColorItems(true)
    eq(#rows, 1)
    assert(label(rows[1]):find("Panel colors:", 1, true) == 1)
    eq(rows[1].separator, true)
end)

t.test("Selected shelf colors: recolours the strip in place, anchored under it", function()
    setup()
    local row = find(Settings:_colorsSubItems(), "Selected shelf colors:")
    row.callback(tm())
    assert(type(spec_seen.anchor) == "function", "not anchored to the strip")
    spec_seen.slots.bg.on_apply("#808080")
    spec_seen.on_closed()
    assert(bw._chip_bar.recolour_count > 0, "the strip was not recoloured")
    eq(bw.rebuild_count, 0, "the shelf was rebuilt")
    local before = bw._chip_bar.recolour_count
    row.hold_callback(tm())
    assert(bw._chip_bar.recolour_count > before, "clearing did not repaint the strip")
    eq(bw.rebuild_count, 0)
end)

t.test("pairs without painted defaults offer them as the unset slots' colours", function()
    setup()
    local rows = Settings:_colorsSubItems()
    find(rows, "Selected shelf colors:").callback(tm())
    eq(spec_seen.slots.fg.hex_text, "#FFFFFF", "Selected shelf text default")
    eq(spec_seen.slots.bg.hex_text, "#000000", "Selected shelf fill default")
    find(rows, "Folder label colors:").callback(tm())
    eq(spec_seen.slots.fg.hex_text, "#000000", "Folder text default")
    eq(spec_seen.slots.bg.hex_text, "#E7C9A9", "Folder background default")
end)

t.test("Colors: nineteen rows, the shelf menu rows together at the end", function()
    setup()
    local items = Settings:_colorsSubItems()
    eq(#items, 19)
    local n = #items
    assert(label(items[n - 1]):find("Shelf menu background", 1, true))
    assert(label(items[n]):find("Selected shelf colors", 1, true))
end)

t.done()
