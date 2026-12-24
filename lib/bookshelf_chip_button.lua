-- bookshelf_chip_button.lua
-- A small bordered, rounded, white "chip" button: an optional leading icon
-- plus a centered text label, sized to an explicit height so it lines up with
-- whatever row it sits in (an input field, a line of body text). Originally
-- the Icons Library's search/clear button style (bookshelf_library_modal.lua,
-- _renderSearchInput's local chipButton); pulled out here, with an icon slot
-- and invert-on-tap-state added, so any small independent action button in
-- the app can reuse the same look instead of re-implementing it.

local Blitbuffer      = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer  = require("ui/widget/container/framecontainer")
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local IconWidget      = require("ui/widget/iconwidget")
local InputContainer  = require("ui/widget/container/inputcontainer")
local LeftContainer   = require("ui/widget/container/leftcontainer")
local Size            = require("ui/size")
local TextWidget      = require("lib/bookshelf_colour_text")
local Device          = require("device")
local Screen          = Device.screen
local Space           = require("lib/bookshelf_space")

-- FrameContainer that pixel-inverts its own rect after painting -- the same
-- device-independent "selected/active" idiom used by the Tags-tab pills and
-- the segmented source-chip bars (paint black-on-white then flip via a
-- blitbuffer primitive, since some builds don't honour a TextWidget's
-- fgcolor). Lets the button show a "busy"/pressed state without the icon and
-- label needing any color awareness of their own.
local ChipFrame = FrameContainer:extend{}
function ChipFrame:paintTo(bb, x, y)
    FrameContainer.paintTo(self, bb, x, y)
    local r = self.radius or 0
    if self.square_bottom and r > 0 and self.dimen then
        -- Square bottom corners and an open bottom: the bottom r rows
        -- filled out to the edges (over the frame's own bottom line) and the
        -- sides drawn straight down. Flush with the screen's edge, a line
        -- along it looked cut off (maintainer).
        local w, h, b = self.dimen.w, self.dimen.h, self.bordersize or 0
        local Color = require("lib/bookshelf_color")
        if self.background then
            Color.paintRect(bb, x, y + h - r, w, r, self.background)
        end
        if b > 0 then
            local ink = self.color or Blitbuffer.COLOR_BLACK
            Color.paintRect(bb, x, y + h - r, b, r, ink)
            Color.paintRect(bb, x + w - b, y + h - r, b, r, ink)
        end
    end
    if (self.inverted or self._pressed) and self.dimen then
        require("lib/bookshelf_popup_kit").invertRounded(bb, x, y,
            self.dimen.w, self.dimen.h, r, self.square_bottom)
    end
end

local ChipButton = {}

-- A minus or a plus drawn as bars of one stroke (opts.sign), where the
-- symbols font's minus ran wider and heavier than its plus, so "-10" read
-- wider than "+10" (maintainer). len: the bar's length; the plus is a
-- square of it.
-- (Made on first use: the widget base is loaded then, not with the module.)
local Sign
local function signClass()
    if Sign then return Sign end
    Sign = require("ui/widget/container/widgetcontainer"):extend{
        sign = 1, len = 10, stroke = 2, color = nil }
    -- box: the room it takes up, where it is drawn larger than that, centred.
    function Sign:getSize()
        local side = self.box or self.len
        return Geom:new{ w = side, h = side }
    end
    function Sign:paintTo(bb, x, y)
        local side = self.box or self.len
        self.dimen = Geom:new{ x = x, y = y, w = side, h = side }
        local over = math.floor((side - self.len) / 2)
        x, y = x + over, y + over
        local Color = require("lib/bookshelf_color")
        local c = self.color or Blitbuffer.COLOR_BLACK
        local L, t = self.len, self.stroke
        local mid = math.floor((L - t) / 2)
        Color.paintRect(bb, x, y + mid, L, t, c)
        if self.sign > 0 then Color.paintRect(bb, x + mid, y, t, L, c) end
    end
    return Sign
end

-- sign(sign, px, color) -> the Sign for a label whose face is px pixels:
-- about a digit's width, its stroke a digit's.
function ChipButton.sign(sign, px, color)
    px = px or Space.px(18)
    local t = math.max(2, math.floor(px / 12 + 0.5))
    local L = math.floor(px * 0.5 + 0.5)
    if (L - t) % 2 == 1 then L = L + 1 end
    return signClass():new{ sign = sign, len = L, stroke = t, color = color }
end

-- A sign alone in its button: its length as a share of the button's height
-- inside the border.
ChipButton.SIGN_SHARE = 0.4
-- A chevron's, as a share of a sign's, the stroke the same: a plus as much
-- larger as it was at first (0.45 to 0.38) looked too big beside one on the
-- PW5 (maintainer).
ChipButton.CHEVRON_SHARE = 0.93

-- The symbols font's chevrons (mdi-chevron-*), which are drawn when alone in
-- a button: { direction, how many }.
ChipButton.CHEVRONS = {
    ["\xEE\xA1\x80"] = { "left", 1 },  ["\xEE\xA1\x81"] = { "right", 1 },
    ["\xEE\xA1\x82"] = { "up", 1 },    ["\xEE\xA0\xBF"] = { "down", 1 },
    ["\xEE\xA0\xBC"] = { "left", 2 },  ["\xEE\xA0\xBD"] = { "right", 2 },
}

-- chevronPixels(dir, count, len, stroke) -> { { x, y, ink 0..1 }, ... }, from
-- the chevron's centre: two strokes at a right angle, len from tip to tip,
-- their edges softened (45 degrees shows its steps otherwise). count 2: a
-- double one. Worked out once for each shape.
local _chevrons = {}
function ChipButton.chevronPixels(dir, count, len, stroke)
    local key = dir .. count .. ":" .. len .. ":" .. stroke
    if _chevrons[key] then return _chevrons[key] end
    local R2 = math.sqrt(2)
    local reach = (len - stroke / R2) / 2          -- tip of the centre line to its corner
    local apart = (count - 1) * stroke * R2 * 2.2   -- a little over a stroke between
    -- Drawn pointing right, its box centred, then turned.
    local mid = (reach + stroke / (2 * R2) + apart) / 2
    local out, half = {}, math.ceil(len / 2 + apart) + 2
    for py = -half, half - 1 do
        for px = -half, half - 1 do
            local ink, ay = 0, math.abs(py + 0.5)
            for i = 0, count - 1 do
                local x = px + 0.5 + mid - i * apart
                local across = stroke / 2 + 0.5 - math.abs(x + ay - reach) / R2
                local along = reach * R2 + 0.5 - (reach - x + ay) / R2
                ink = math.max(ink, math.min(1, across, along))
            end
            if ink > 0.02 then
                local x, y = px, py
                if dir == "left" then x = -1 - px
                elseif dir == "down" then x, y = py, px
                elseif dir == "up" then x, y = py, -1 - px end
                out[#out + 1] = { x, y, ink }
            end
        end
    end
    _chevrons[key] = out
    return out
end

local Chevron
local function chevronClass()
    if Chevron then return Chevron end
    Chevron = require("ui/widget/container/widgetcontainer"):extend{
        dir = "right", count = 1, len = 10, stroke = 2, w = 10, h = 10, color = nil }
    function Chevron:getSize() return Geom:new{ w = self.w, h = self.h } end
    function Chevron:paintTo(bb, x, y)
        self.dimen = Geom:new{ x = x, y = y, w = self.w, h = self.h }
        local Color = require("lib/bookshelf_color")
        local ink = self.color and self.color:getColor8().a or 0
        local cx, cy = x + math.floor(self.w / 2), y + math.floor(self.h / 2)
        for _i, p in ipairs(ChipButton.chevronPixels(self.dir, self.count, self.len, self.stroke)) do
            Color.paintRect(bb, cx + p[1], cy + p[2], 1, 1,
                Blitbuffer.Color8(math.floor(255 - (255 - ink) * p[3] + 0.5)))
        end
    end
    return Chevron
end

-- loneMark(height, border) -> the length and stroke of a sign alone in a
-- button this high, which its chevrons go by.
local function loneMark(height, border)
    local len = math.floor((height - 2 * border) * ChipButton.SIGN_SHARE)
    local stroke = math.max(2, math.floor(len / 6.5 + 0.5))
    if (len - stroke) % 2 == 1 then len = len - 1 end   -- the plus's bars centred
    return len, stroke
end

-- build(opts) -> a tappable widget, opts.height tall, bordered/rounded/white
-- (pixel-inverted to black/white when opts.inverted), containing an optional
-- leading icon and/or a centered text label.
--   opts.text       label text (optional if icon-only)
--   opts.label      a label widget built already, in place of opts.text (a
--                   shelf's name with its icons and pictures)
--   opts.face       label font face (required when opts.text is set)
--   opts.bold       label bold (default false)
--   opts.icon       stock icon name, e.g. "close" (resources/icons/mdlight)
--   opts.icon_size  icon square size in px (required when opts.icon is set)
--   opts.icon_glyph a Nerd Font PUA glyph instead of a stock SVG icon (takes
--                   priority over opts.icon when both are set); a chevron
--                   with no text is drawn to match the signs
--   opts.icon_face  font face for opts.icon_glyph (required when it's set),
--                   e.g. BFont:getFace("symbols", size)
--   opts.sign       -1 or 1: a drawn minus or plus as the icon (ChipButton.sign),
--                   sized to opts.sign_px or the label's face (opts.face);
--                   with no text, larger, the button no bigger
--   opts.height     outer row height, required -- match the sibling row
--   opts.border     border thickness (default Size.border.default)
--   opts.radius     corner radius (default Size.radius.default)
--   opts.pad_h      horizontal inner padding (default Screen:scaleBySize(12))
--   opts.gap        icon/label gap when both are set (default Screen:scaleBySize(6))
--   opts.icon_after put the icon after the label instead of before (default false)
--   opts.width      at least this wide (buttons stacked in a column, one
--                   width); an icon and a label start at the left, else centred
--   opts.centre     an icon and a label centred all the same (a row of
--                   one-width nudges: "-10" beside "-")
--   opts.inverted   render pixel-inverted (busy/active state)
--   opts.square_bottom only the top corners rounded: a button flush with the
--                   bottom of the screen (the layout editor's footer)
--   opts.on_tap     function() fired on tap
--   opts.on_hold    function() fired on a long-press (a nudge's big step)
--   opts.instant    act at once, with no pressed look first: a tap whose
--                   result shows at once (a nudge's value), where the pressed
--                   frame was one more refresh for every tap (maintainer)
--   opts.flash      a nudge: shown inverted at once in a black and white
--                   refresh, then the tap acts (Kit.flashThen)
--   opts.enabled    false: grey border, label and icon, and a tap does nothing
function ChipButton.build(opts)
    -- Can't act now: light grey all over, the border lighter still. Dark
    -- grey read as nearly black on the PW5 (maintainer).
    local fg = opts.enabled == false and Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_BLACK
    local border = opts.border or Size.border.default
    local pad_h  = opts.pad_h or Space.px(12)
    local gap    = opts.gap or Space.px(6)
    local height = opts.height

    local icon_widget
    if opts.sign then
        icon_widget = ChipButton.sign(opts.sign,
            opts.sign_px or (opts.face and opts.face.size) or nil,
            opts.enabled == false and fg or nil)
        -- Alone in its button (a stepper's - and +) the sign is drawn larger:
        -- a digit's size read small there (maintainer). It keeps the small
        -- one's box, so the button and its hit area stay the size they were,
        -- and stops short of the border.
        if not (opts.text or opts.label) then
            local len, stroke = loneMark(height, border)
            local room = icon_widget.len + 2 * (pad_h - Space.px(3))
            if len > icon_widget.len and len <= room then
                icon_widget.box = icon_widget.len
                icon_widget.len, icon_widget.stroke = len, stroke
            end
        end
    elseif opts.icon_glyph then
        icon_widget = TextWidget:new{
            text = opts.icon_glyph, face = opts.icon_face, fgcolor = fg,
        }
        -- A chevron alone in its button is drawn, to match the drawn signs
        -- beside it: the font's was smaller and its stroke its own. In the
        -- glyph's box, so the button stays the size it was.
        local chev = not (opts.text or opts.label) and ChipButton.CHEVRONS[opts.icon_glyph]
        if chev then
            local len, stroke = loneMark(height, border)
            local box = icon_widget:getSize()
            if icon_widget.free then icon_widget:free() end
            icon_widget = chevronClass():new{ dir = chev[1], count = chev[2],
                len = math.floor(len * ChipButton.CHEVRON_SHARE + 0.5),
                stroke = stroke,
                w = box.w, h = box.h, color = opts.enabled == false and fg or nil }
        end
    elseif opts.icon then
        icon_widget = IconWidget:new{
            icon = opts.icon, width = opts.icon_size, height = opts.icon_size,
            -- Greyed with the label when the button can't act.
            dim = opts.enabled == false or nil,
        }
    end
    local label_widget = opts.label
    if not label_widget and opts.text then
        label_widget = require("lib/bookshelf_cap_centre").centre(TextWidget:new{
            text = opts.text, face = opts.face, bold = opts.bold or false,
            fgcolor = fg,
        })
    end
    local content = {}
    local function addPart(w)
        if not w then return end
        if #content > 0 then content[#content + 1] = HorizontalSpan:new{ width = gap } end
        content[#content + 1] = w
    end
    if opts.icon_after then
        addPart(label_widget); addPart(icon_widget)
    else
        addPart(icon_widget); addPart(label_widget)
    end
    local row = HorizontalGroup:new{ align = "center", unpack(content) }
    local row_size = row:getSize()
    local inner_h = math.max(height - 2 * border, row_size.h)

    local frame = ChipFrame:new{
        bordersize     = border,
        padding        = 0,
        padding_left   = pad_h,
        padding_right  = pad_h,
        padding_top    = 0,
        padding_bottom = 0,
        margin         = 0,
        radius         = opts.radius or Space.radius.default,
        background     = Blitbuffer.COLOR_WHITE,
        -- Greyed all over when it can't act: the border too, not the label
        -- alone, which was too easy to miss (maintainer).
        color          = opts.enabled == false and Blitbuffer.COLOR_LIGHT_GRAY or nil,
        inverted       = opts.inverted or false,
        square_bottom  = opts.square_bottom or nil,
        -- An icon and a label start at the left, so a column of them lines
        -- up (maintainer); a label or an icon alone is centred.
        ((icon_widget and label_widget and not opts.centre) and LeftContainer or CenterContainer):new{
            dimen = Geom:new{ w = math.max(row_size.w,
                (opts.width or 0) - 2 * pad_h - 2 * border), h = inner_h },
            row,
        },
    }
    local btn_w = frame:getSize().w
    local btn = InputContainer:new{ dimen = Geom:new{ w = btn_w, h = height }, frame }
    -- As a stock Button's: the keys pass over one that can't act (Kit.keyFocus).
    btn.enabled = opts.enabled ~= false
    btn.ges_events = { TapSelect = { GestureRange:new{ ges = "tap", range = btn.dimen } } }
    -- Shown pressed (inverted) at once, then the tap acts: a slow action
    -- still shows it was taken.
    btn.onTapSelect = function()
        if opts.on_tap and opts.enabled ~= false then
            if opts.instant then opts.on_tap()
            elseif opts.flash then require("lib/bookshelf_popup_kit").flashThen(btn, frame, opts.on_tap)
            else require("lib/bookshelf_popup_kit").pressThen(btn, frame, opts.on_tap) end
        end
        return true
    end
    if opts.on_hold then
        btn.ges_events.HoldSelect = { GestureRange:new{ ges = "hold", range = btn.dimen } }
        btn.onHoldSelect = function()
            if opts.enabled ~= false then
                -- A nudge's hold (its big step) acts at once too.
                if opts.instant or opts.flash then opts.on_hold()
                else require("lib/bookshelf_popup_kit").pressThen(btn, frame, opts.on_hold) end
            end
            return true
        end
    end
    -- Dpad/keyboard focus: the kit's ring inside the button (popup kit's
    -- invertRing), not the button inverted, which looked like a button that
    -- is on (an active header button is inverted too).
    local focused = false
    function btn:paintTo(bb, x, y)
        InputContainer.paintTo(self, bb, x, y)
        if focused then
            local Kit = require("lib/bookshelf_popup_kit")
            if Kit.focusCard(frame, bb) then return end
            local sz = frame:getSize()
            Kit.invertRing(bb, x, y, sz.w, sz.h, Kit.focusWidth(), frame.radius or 0,
                frame.square_bottom)
        end
    end
    btn.onFocus = function() focused = true; return true end
    btn.onUnfocus = function() focused = false; return true end
    return btn
end

return ChipButton
