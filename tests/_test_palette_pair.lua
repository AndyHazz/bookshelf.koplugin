-- tests/_test_palette_pair.lua
-- The colour picker's pair mode: a box's background and text picked in one
-- picker, a Background / Text tab over one swatch grid, and a strip of
-- sample text in the two colours under the title. The single-colour picker
-- every other caller opens is unchanged.
--
-- Usage (from plugin root): lua tests/_test_palette_pair.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

-- KOReader's widgets as plain tables: new() runs init() as Widget:new does.
local function widget()
    local C = {}
    function C:new(o)
        o = o or {}
        setmetatable(o, { __index = self })
        if o.init then o:init() end
        return o
    end
    function C:extend(o) o = o or {}; return setmetatable(o, { __index = self }) end
    function C:getSize() return self.dimen or { w = 10, h = 10 } end
    function C:paintTo() end
    return C
end
for _i, name in ipairs({ "ui/widget/container/centercontainer", "ui/widget/container/framecontainer",
        "ui/widget/horizontalgroup", "ui/widget/horizontalspan", "ui/widget/container/inputcontainer",
        "ui/widget/container/widgetcontainer", "ui/widget/focusmanager", "ui/widget/inputtext",
        "ui/widget/container/leftcontainer", "ui/widget/linewidget",
        "ui/widget/container/movablecontainer", "ui/widget/titlebar", "ui/widget/verticalgroup",
        "ui/widget/verticalspan" }) do
    package.loaded[name] = widget()
end
package.loaded["ui/widget/inputtext"].getText = function(self) return self.text end

local shown, closed = {}, {}
package.loaded["ui/uimanager"] = {
    setDirty = function() end,
    show = function(_s, w) shown[#shown + 1] = w end,
    close = function(_s, w) closed[#closed + 1] = w end,
}
local function rgb32(r, g, b) return { r = r, g = g, b = b, getR = function(c) return c.r end } end
package.loaded["ffi/blitbuffer"] = { COLOR_BLACK = 0, COLOR_WHITE = 1, COLOR_DARK_GRAY = 2,
    COLOR_GRAY = 3, COLOR_LIGHT_GRAY = 4, ColorRGB32 = rgb32,
    gray = function(v) return v end, Color8 = function(v) return v end }
package.loaded["ui/geometry"] = { new = function(_s, o) return o end }
package.loaded["ui/gesturerange"] = { new = function(_s, o) return o end }
package.loaded["ui/size"] = setmetatable({}, { __index = function()
    return setmetatable({}, { __index = function() return 1 end }) end })
package.loaded["ui/font"] = {}
package.loaded["ui/widget/notification"] = { notify = function() end }
package.loaded["device"] = {
    screen = { scaleBySize = function(_s, v) return v end,
               getWidth = function() return 1000 end, getHeight = function() return 1400 end },
    hasKeys = function() return true end,
    isTouchDevice = function() return true end,
    input = { group = { Back = "Back" } },
}
package.loaded["lib/bookshelf_space"] = setmetatable({ px = function(v) return v end },
    { __index = function() return setmetatable({}, { __index = function() return 1 end }) end })
package.loaded["lib/bookshelf_colour_text"] = { new = function(_s, o)
    o.getSize = function() return { w = 60, h = 30 } end
    o.free = function() end
    return o
end }
package.loaded["lib/bookshelf_fonts"] = { getFace = function() return "face", false end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }

local Palette = require("lib/bookshelf_color_palette")
local Bookshelf = { hideMenu = function() return function() end end }
Palette.attach(Bookshelf)

-- What a cell holds: a swatch's hex, a word tile's or a tab's label.
local function swatchHex(cell) return cell[1] and cell[1].hex end
local function cellText(cell)
    local c = cell[1]
    if c and c.text then return c.text end
    c = c and c[1]
    if c and c.text then return c.text end
    return c and c[1] and c[1].text
end

-- holds(tree, x): x is somewhere in the widget tree.
local function holds(tree, x, depth)
    depth = depth or 0
    if tree == x then return true end
    if type(tree) ~= "table" or depth > 12 then return false end
    for i = 1, #tree do if holds(tree[i], x, depth + 1) then return true end end
    return false
end

local function gridRows(w)
    local first
    for y, row in ipairs(w.layout) do
        if swatchHex(row[1]) then first = first or y end
    end
    return first
end

local function tapHex(w, hex)
    for _y, row in ipairs(w.layout) do
        for _x, cell in ipairs(row) do
            if swatchHex(cell) == hex then return cell:onTap() end
        end
    end
    error("no swatch " .. hex)
end

local function markedHex(w)
    for _y, row in ipairs(w.layout) do
        for _x, cell in ipairs(row) do
            if cell[1] and cell[1].hex and cell[1].selected then return cell[1].hex end
        end
    end
end

local function pair(o)
    o = o or {}
    local log = { bg = {}, fg = {} }
    local function slot(key, label)
        return {
            label = label,
            current_hex = o[key .. "_hex"],
            hex_text = o[key .. "_text"],
            on_apply = function(hex) log[key][#log[key] + 1] = "apply " .. hex end,
            on_default = function() log[key][#log[key] + 1] = "default" end,
            on_revert = function() log[key][#log[key] + 1] = "revert" end,
            special_tile = o[key .. "_special"] and { label = "Wood", selected = o[key .. "_special"] == "on",
                on_tap = function() log[key][#log[key] + 1] = "special" end } or nil,
            auto_tile = o[key .. "_auto"] and { label = "Auto", selected = o[key .. "_auto"] == "on",
                on_tap = function() log[key][#log[key] + 1] = "auto" end } or nil,
        }
    end
    local closes = 0
    Bookshelf:showColorPairPicker{
        title = "Box look", sample = "Discworld", start = o.start or "bg", greys = o.greys,
        on_closed = function() closes = closes + 1 end,
        slots = { bg = slot("bg", "Background"), fg = slot("fg", "Text") },
    }
    return shown[#shown], log, function() return closes end
end

t.test("single picker unchanged", function()
    Bookshelf:showColorPicker("Pick", "#000000", nil, function() end, function() end, function() end)
    local w = shown[#shown]
    eq(w.pair, nil)
    eq(w._preview, nil, "the single picker has a preview strip")
    eq(gridRows(w), 1, "a row above the grid in the single picker")
    eq(markedHex(w), "#000000")
end)

t.test("tap applies to the active slot", function()
    local w, log = pair()
    eq(w.active, "bg")
    tapHex(w, "#C00000")
    eq(log.bg[1], "apply #C00000"); eq(#log.fg, 0, "the text took the background's tap")
    eq(markedHex(w), "#C00000")
    w:_switchTab("fg")
    eq(w.active, "fg")
    eq(markedHex(w), nil, "the text tab marks the background's colour")
    tapHex(w, "#FFD700")
    eq(log.fg[1], "apply #FFD700"); eq(#log.bg, 1)
    eq(markedHex(w), "#FFD700")
    w:_switchTab("bg")
    eq(markedHex(w), "#C00000", "the background tab forgot its colour")
end)

t.test("preview follows both slots", function()
    local w = pair()
    tapHex(w, "#C00000")
    w:_switchTab("fg")
    tapHex(w, "#FFD700")
    local bg, fg = w:_previewColors()
    eq(bg.r, 0xC0); eq(bg.g, 0); eq(bg.b, 0)
    eq(fg.r, 0xFF); eq(fg.g, 0xD7); eq(fg.b, 0)
    -- The strip drawn is rebuilt with them.
    eq(w._preview.bg.r, 0xC0); eq(w._preview.fg.g, 0xD7)
    eq(w._preview.text_widget.text, "Discworld")
end)

t.test("an untouched pair previews the colours painted", function()
    local w = pair{ bg_text = "#8B4513", fg_text = "#FFFFFF", fg_auto = "on" }
    local bg, fg = w:_previewColors()
    eq(bg.r, 0x8B); eq(fg.r, 0xFF)
end)

t.test("auto text is contrast", function()
    local w = pair{ bg_hex = "#000000", fg_auto = "on" }
    local _bg, fg = w:_previewColors()
    eq(fg.r, 255); eq(fg.g, 255); eq(fg.b, 255)
    w = pair{ bg_hex = "#FFFFFF", fg_auto = "on" }
    _bg, fg = w:_previewColors()
    eq(fg.r, 0); eq(fg.g, 0); eq(fg.b, 0)
end)

t.test("a fixed-text pair previews its painted text over a picked background", function()
    -- No Auto tile on the text slot: the shelf paints the default text
    -- whatever the background, so the strip must too.
    local w = pair{ bg_hex = "#FFE080", fg_text = "#FFFFFF" }
    local bg, fg = w:_previewColors()
    eq(bg.r, 0xFF); eq(bg.g, 0xE0)
    eq(fg.r, 255); eq(fg.g, 255); eq(fg.b, 255)
    w = pair{ bg_hex = "#202020", fg_text = "#000000" }
    local _bg2
    _bg2, fg = w:_previewColors()
    eq(fg.r, 0); eq(fg.g, 0); eq(fg.b, 0)
end)

t.test("tapping Auto goes back to contrast and keeps the picker open", function()
    local w, log = pair{ start = "fg", bg_hex = "#000000", fg_hex = "#404040", fg_auto = "off" }
    local _bg, fg = w:_previewColors()
    eq(fg.r, 0x40)
    local auto
    for _y, row in ipairs(w.layout) do
        for _x, cell in ipairs(row) do if cellText(cell) == "Auto" then auto = cell end end
    end
    assert(auto, "no Auto tile on the text tab")
    local n = #closed
    auto:onTap()
    eq(log.fg[1], "auto")
    _bg, fg = w:_previewColors()
    eq(fg.r, 255, "Auto did not preview the contrast")
    eq(markedHex(w), nil, "a swatch is still marked under Auto")
    eq(#closed, n, "Auto closed the picker")
    -- A swatch picked after it clears Auto.
    tapHex(w, "#808080")
    _bg, fg = w:_previewColors()
    eq(fg.r, 0x80)
end)

local function tile(w, label)
    for _y, row in ipairs(w.layout) do
        for _x, cell in ipairs(row) do if cellText(cell) == label then return cell end end
    end
end

-- The keyboard as the widget sees it: up until something closes it.
local function keyboard(w)
    local kb = { up = true, closes = 0 }
    w._keyboardVisible = function() return kb.up end
    w.hex_input.onCloseKeyboard = function() kb.up = false; kb.closes = kb.closes + 1 end
    return kb
end

t.test("the wood tile keeps the picker open and the grid marks nothing while it is on", function()
    local w, log = pair{ bg_hex = "#C00000", bg_special = "on" }
    eq(markedHex(w), nil, "a swatch marked while the wood is on")
    tapHex(w, "#0000CD")
    eq(markedHex(w), "#0000CD")
    eq(w._slots.bg.special_tile.selected, false, "the wood stayed on after a swatch")
    local n = #closed
    tile(w, "Wood"):onTap()
    eq(log.bg[#log.bg], "special")
    eq(#closed, n, "the wood closed the pair picker")
    eq(markedHex(w), nil, "a swatch marked while the wood is on")
    local bg = w:_previewColors()
    eq(bg.b, 0xCD, "the preview dropped the last colour")
end)

t.test("a tile closes the keyboard before the picker is drawn again", function()
    local w = pair{ start = "fg", fg_hex = "#404040", fg_auto = "off" }
    local kb = keyboard(w)
    tile(w, "Auto"):onTap()
    eq(kb.closes, 1, "the keyboard stayed up over a rebuilt picker")
end)

t.test("a typed hex that unmarks Auto draws the tiles again", function()
    local w = pair{ start = "fg", bg_hex = "#000000", fg_auto = "on" }
    w.hex_input.text = "808080"
    w:_updatePreview()
    eq(w._slots.fg.auto_tile.selected, false)
    eq(markedHex(w), "#808080", "the picker was not drawn again")
    -- With the keyboard up, once the keyboard goes.
    w = pair{ start = "fg", bg_hex = "#000000", fg_auto = "on" }
    local kb = keyboard(w)
    w.hex_input.text = "808080"
    w:_updatePreview()
    eq(markedHex(w), nil, "rebuilt under the keyboard")
    w:_closeKeyboard()
    eq(kb.closes, 1)
    eq(markedHex(w), "#808080", "not drawn again once the keyboard went")
end)

t.test("default clears both, cancel reverts both", function()
    local w, log, closes = pair()
    w.default_callback()
    eq(table.concat(log.bg, ","), "default"); eq(table.concat(log.fg, ","), "default")
    assert(closed[#closed] == w, "not closed"); eq(closes(), 1)
    w, log, closes = pair()
    w.revert_callback()
    eq(table.concat(log.bg, ","), "revert"); eq(table.concat(log.fg, ","), "revert")
    assert(closed[#closed] == w, "not closed"); eq(closes(), 1)
    -- Back is Cancel.
    w, log = pair()
    w:onClose()
    eq(table.concat(log.bg, ","), "revert"); eq(table.concat(log.fg, ","), "revert")
    -- Apply only closes.
    w, log, closes = pair()
    w.ok_callback()
    eq(#log.bg + #log.fg, 0); eq(closes(), 1)
end)

t.test("greys pair", function()
    local w = pair()
    assert(holds(w[1], w.hex_input), "no hex field on a colour pair")
    w = pair{ greys = true }
    eq(swatchHex(w.layout[gridRows(w)][1]), "#FFFFFF")
    eq(#w.layout[gridRows(w)], 5)
    assert(not holds(w[1], w.hex_input), "a hex field on a greyscale pair")
    w:_switchTab("fg")
    eq(swatchHex(w.layout[gridRows(w)][1]), "#FFFFFF", "the text tab left the greys")
    -- Fifteen greys, three rows, on both tabs.
    local n = 0
    for _y, row in ipairs(w.layout) do if swatchHex(row[1]) then n = n + #row end end
    eq(n, 15)
end)

t.test("keys reach the tabs", function()
    local w = pair()
    local tabs_at
    for y, row in ipairs(w.layout) do
        if #row == 2 and cellText(row[1]) == "Background" and cellText(row[2]) == "Text" then tabs_at = y end
    end
    assert(tabs_at, "no row with the two tabs")
    assert(tabs_at < gridRows(w), "the tabs are not above the grid")
    w.layout[tabs_at][2]:onTap()
    eq(w.active, "fg", "pressing Text did not switch")
end)

t.done()
