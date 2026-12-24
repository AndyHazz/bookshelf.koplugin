-- bookshelf_reviews_modal.lua
-- A small modal that renders Hardcover review HTML (built + sanitised by
-- bookshelf_tokens.reviewsHtml) through KOReader's MuPDF-backed
-- ScrollHtmlWidget, so reviewer names can be italic, headers bold, and the
-- review body keeps its own paragraph/emphasis formatting.
--
-- This replaces the previous plain-text TextViewer for reviews: TextViewer
-- has no inline markup. We keep a title bar plus Refresh / Close buttons and
-- close on a tap outside the frame, mirroring the standard popup idiom.

local Blitbuffer      = require("ffi/blitbuffer")
local ButtonTable     = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device          = require("device")
local Font            = require("ui/font")
local FontList        = require("fontlist")
local FrameContainer  = require("ui/widget/container/framecontainer")
local Event           = require("ui/event")
local ffiutil         = require("ffi/util")
local FocusManager    = require("ui/widget/focusmanager")
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local IconWidget      = require("ui/widget/iconwidget")
local InputContainer  = require("ui/widget/container/inputcontainer")
local LineWidget      = require("ui/widget/linewidget")
local OverlapGroup    = require("ui/widget/overlapgroup")
local ScrollHtmlWidget = require("ui/widget/scrollhtmlwidget")
local Size            = require("ui/size")
local TextWidget      = require("lib/bookshelf_colour_text")
local TitleBar        = require("ui/widget/titlebar")
local UIManager       = require("ui/uimanager")
local VerticalGroup   = require("ui/widget/verticalgroup")
local Store           = require("lib/bookshelf_settings_store")
local BFont           = require("lib/bookshelf_fonts")
local GestureZones    = require("lib/bookshelf_gesture_zones")
local logger          = require("logger")
local Space           = require("lib/bookshelf_space")
local Screen          = Device.screen
local _               = require("lib/bookshelf_i18n").gettext

-- Shared wall-clock for [bookshelf perf] timestamps (and elapsed-time
-- bookkeeping); see lib/bookshelf_gettime.lua for the fallback contract.
local _gettime = require("lib/bookshelf_gettime")

-- Reader-adjustable font size for each tab's body (Edit buttons, Description
-- HTML, Reviews HTML, Tags pills). Stored as a base point size and run through
-- Screen:scaleBySize like KOReader's dictionary popup. The A- / A+ footer
-- buttons step it within [MIN, MAX] and persist the choice.
--
-- One key per tab (issue: zooming Reviews shouldn't also blow up the Edit
-- tab's buttons). DESC_FONT_KEY keeps its original name for the description
-- tab specifically, so upgraders' existing custom size carries over
-- untouched. TAB_FONT_KEYS maps a tab's `id` to its own key; a tab that has
-- never been zoomed falls back to the CURRENT desc_font_size value (not a
-- hardcoded default) in _readFontSize, so nobody's text size jumps on
-- upgrade -- it only diverges once a tab is zoomed independently.
local DESC_FONT_KEY     = "desc_font_size"
local DESC_FONT_DEFAULT = 20
local DESC_FONT_MIN     = 12
local DESC_FONT_MAX     = 40
local DESC_FONT_STEP    = 2
local TAB_FONT_KEYS = {
    edit        = "edit_font_size",
    description = DESC_FONT_KEY,
    reviews     = "reviews_font_size",
    tags        = "tags_font_size",
    cover       = "cover_font_size",
}

-- Percentage scale applied to the tab bar's own label text (issue: labels
-- wrapped to a second row for some users). Global -- one value for the whole
-- label row, set via Settings > Text size > Modal tabs -- unlike the
-- per-tab content sizes above.
local TAB_LABEL_FONT_KEY     = "modal_tab_font_scale"
-- 20: the midpoint, arrived at by trying both ends on a real device.
--
-- The size was applied TWICE for a long time (Font:getFace scales its
-- argument, and it was handed a pre-scaled one), so what every reader
-- actually saw was 13 x scale x scale. On a 1236px short edge that is 56px,
-- and 56px is what "my tabs were fine before" refers to. Simply removing the
-- double scaling would have halved it.
--
-- The size was applied TWICE for years (Font:getFace scales its argument, and
-- it was handed a pre-scaled one), so readers saw 13 x scale x scale: 56px on
-- a 1236px short edge. Removing the double scaling alone left 27, which read
-- as too small; restoring the old 56 then read as too large. 20 is the middle
-- of those two, measured on the device rather than reasoned about.
--
--     short edge / override      was     now
--     600, none                   13      20
--     1236 (PW5)                  56      42
--     1404                        73      47
--     1236 + 400dpi override      69      46
--
-- The point of the change is the SHAPE, not the number: growth is linear in
-- the screen scale instead of squared, which is why other readers' tabs
-- looked worse the bigger their device or the higher their DPI override. The
-- reader-facing "Modal tabs" scale still multiplies this, so the number is a
-- starting point rather than a verdict.
local TAB_LABEL_FONT_BASE    = 20

-- Nerd Font zoom glyphs for the font-size buttons, rendered via KOReader's
-- built-in "symbols" face (the bundled Nerd Font symbols font).
-- U+F00E = nf-fa-search_plus, U+F010 = nf-fa-search_minus.
-- The buttons set font_bold=false: the symbols font has no bold variant, so
-- the ButtonTable default bold would FAUX-bold (synthesise) the glyph and
-- thicken/distort it. Non-bold renders the icon as designed.
local ZOOM_IN_GLYPH  = "\xEF\x80\x8E"
local ZOOM_OUT_GLYPH = "\xEF\x80\x90"

-- Minimal stylesheet for the MuPDF HTML renderer. Keep it conservative --
-- the engine supports a CSS subset. The body margin gives a little side
-- breathing room since the frame itself has no inner horizontal padding.
-- NOTE: the body side margin is intentionally NOT set here -- it's appended
-- in init() as a fixed (DPI-scaled, font-independent) pixel value so that
-- bumping the font size doesn't also widen the side gutter (issue: increasing
-- font shrinks the text column). Paragraph spacing is a clear bottom gap so
-- separate paragraphs read as separate, matching the hero blurb's blank-line
-- separation rather than running together.
local REVIEW_CSS = [[
    @page  { margin: 0; }
    body   { margin: 0; padding: 0; font-family: sans-serif; }
    h1     { font-size: 1.8em; margin: 0 0 0.15em 0; padding: 0; }
    p      { margin: 0 0 0.7em 0; text-align: left; }
    /* A paragraph that contains line breaks arrives as div.p: HtmlBoxWidget's
       <br> workaround injects a <div> that would CLOSE a real <p> and give
       the first break a paragraph margin (issue #338). Same rhythm as p. */
    div.p  { margin: 0 0 0.7em 0; text-align: left; }
    .stars   { font-family: "nerdstars"; font-size: 1.15em; }
    p.stars  { margin: 0.5em 0 0.05em 0; }
    p.rating { margin: 0 0 0.5em 0; }
    p.byline { margin: 0 0 0.25em 0; }
    hr     { border: 0; border-top: 1px solid #888888; margin: 0.7em 0 0.4em 0; }
    i, em       { font-style: italic; }
    b, strong   { font-weight: bold; }
    blockquote  { margin: 0.4em 1em; color: #444444; }
    ul, ol      { margin: 0.3em 0 0.3em 1.2em; }
]]

-- A segmented-control tab strip: text-width cells butted together inside one
-- thin bordered frame, separated by thin lines, with the active cell inverted
-- (black box, white label) -- the same idiom as the source chip bars and the
-- black section-heading strips in the Edit/Tags bodies, so the tabs sit with
-- the content rather than floating above it as a separate folder.
-- Tapping an inactive cell fires on_select(index).
local TabBar = InputContainer:extend{
    tabs        = nil,   -- { "Book", "Hardcover", ... }
    active      = 1,
    active_dark = false, -- active tab's body is dark -> keep its open-bottom black
    width       = nil,
    left_inset  = nil,   -- x of the first tab; align with the body text's left
    font_size   = nil,   -- base point size before Screen:scaleBySize; default below
    on_select   = nil,
    band        = nil,   -- a colour: the strip's ground (the book menu's header
                         -- band), its cells white on it; nil leaves it white
}

function TabBar:init()
    self.left_inset = self.left_inset or Space.px(10)
    self.top_pad    = Space.px(12)   -- gap above the tabs (below title bar)
    self.pad_h      = Space.px(14)
    self.pad_v      = Space.px(6)
    self.border     = Size.border.thin         -- segmented-control frame + separators
    self.sep_w      = Size.border.thin
    -- UNSCALED. Font:getFace runs Screen:scaleBySize over its size argument
    -- itself, so a pre-scaled one is scaled twice -- and the error grows with
    -- the panel, because that scale is a function of the screen's short edge.
    -- At 600px it is 1 and nothing looks wrong; on a 1236x1648 panel it is
    -- about 2, which put these labels at 56px beside a UI using 31
    -- (maintainer: "our tabs are huge apparently by default", from several
    -- screenshots -- it was every larger screen, not one device).
    -- One row, whatever the screen: when the labels do not fit at the chosen
    -- size, narrow the tabs' side padding first, then step the font down (to
    -- no less than 60% of it) until they do (maintainer: "scale the tabs down
    -- as well, when there's not enough space, so they never wrap"). The
    -- wrapping below stays as a last resort, so a tab can never be clipped.
    local size = self.font_size or 13
    do
        local avail   = self.width - 2 * self.left_inset
        local n       = #self.tabs
        local min_pad = Space.px(6)
        local function textWidth(sz)
            local face, total = BFont:getFace("cfont", sz), 0
            for _i, label in ipairs(self.tabs) do
                local tw = TextWidget:new{ text = label, face = face }
                total = total + tw:getSize().w
                tw:free()
            end
            return total
        end
        local text_w = textWidth(size)
        if text_w + 2 * self.pad_h * n > avail and n > 0 then
            local pad = math.floor((avail - text_w) / (2 * n))
            if pad >= min_pad then
                self.pad_h = pad
            else
                self.pad_h = min_pad
                local floor_size = size * 0.6
                while size - 1 >= floor_size and textWidth(size) + 2 * min_pad * n > avail do
                    size = size - 1
                end
            end
        end
    end
    self.face       = BFont:getFace("cfont", size)

    -- Pack tabs into rows that fit self.width, wrapping when the next tab would
    -- overflow (so a narrow screen / high DPI keeps every tab reachable instead
    -- of clipping the right-hand ones off-screen). Each tab records its row.
    self._labels, self._tab_x, self._tab_w, self._tab_row = {}, {}, {}, {}
    local x = self.left_inset
    local row = 1
    local label_h = 0
    for i, label in ipairs(self.tabs) do
        local tw = TextWidget:new{ text = label, face = self.face }
        self._labels[i] = tw
        local sz = tw:getSize()
        local w  = sz.w + 2 * self.pad_h
        if x > self.left_inset and (x + w) > self.width then
            row = row + 1            -- wrap
            x = self.left_inset
        end
        self._tab_x[i]   = x
        self._tab_w[i]   = w
        self._tab_row[i] = row
        x = x + w
        if sz.h > label_h then label_h = sz.h end
    end
    self._n_rows = row
    -- Each row spans the strip, inset alike at both ends: its spare width is
    -- shared among its tabs. Packed at their natural widths, the tabs stopped
    -- short of the right edge, under a baseline and a body that run the full
    -- width (book popup redesign).
    local right = self.width - self.left_inset
    for r = 1, row do
        local idx, used = {}, 0
        for i = 1, #self.tabs do
            if self._tab_row[i] == r then
                idx[#idx + 1] = i
                used = used + self._tab_w[i]
            end
        end
        local spare = right - self.left_inset - used
        if spare > 0 and #idx > 0 then
            local each, extra = math.floor(spare / #idx), spare % #idx
            local tx = self.left_inset
            for k, i in ipairs(idx) do
                self._tab_w[i] = self._tab_w[i] + each + (k <= extra and 1 or 0)
                self._tab_x[i] = tx
                tx = tx + self._tab_w[i]
            end
        end
    end
    self._row_h  = label_h + 2 * self.pad_v
    self.dimen = Geom:new{
        x = 0, y = 0,
        w = self.width,
        -- No trailing border: the baseline is drawn in the last row's bottom
        -- pixels, so the strip ends flush with it. An extra row here left a 1px
        -- white gap between the baseline and the body's heading bar.
        h = self.top_pad + self._n_rows * self._row_h,
    }
    -- On every device, not only touch ones: on a keys-only device Press on a
    -- focused tab arrives as FocusManager's synthetic tap, and this is what
    -- turns it into the switch (GitHub issue 361).
    self.ges_events = {
        TapTab = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }

    -- Per-tab focus cells for the modal's dpad FocusManager. Each is a virtual
    -- focus target (never painted itself): on Focus it sets _focused_idx so
    -- paintTo highlights that tab; its dimen (set in paintTo) is where
    -- FocusManager sends the synthetic tap on Press, which onTapTab turns into a
    -- tab switch. The whole row is inserted into the modal's layout.
    local tb = self
    self.focus_cells = {}
    for i = 1, #self.tabs do
        local cell = InputContainer:new{ dimen = Geom:new{ x = 0, y = 0, w = 0, h = 0 } }
        cell.onFocus = function() tb._focused_idx = i; return true end
        cell.onUnfocus = function()
            if tb._focused_idx == i then tb._focused_idx = nil end
            return true
        end
        self.focus_cells[i] = cell
    end
end

function TabBar:getSize() return self.dimen end

function TabBar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local border  = self.border
    local sep_w   = self.sep_w
    local box_top = y + self.top_pad

    -- On a band: its ground down to the baseline, and each cell white, so the
    -- labels and the inverted active cell read as before.
    if self.band then
        local base_y0 = box_top + self._n_rows * self._row_h - Screen:scaleBySize(2)
        bb:paintRect(x, y, self.dimen.w, base_y0 - y, self.band)
        for i = 1, #self._labels do
            bb:paintRect(x + self._tab_x[i], box_top + (self._tab_row[i] - 1) * self._row_h,
                self._tab_w[i], self._row_h, Blitbuffer.COLOR_WHITE)
        end
    end

    -- Labels first (black text on the white background); pin each focus cell's
    -- dimen to its tab rect for FocusManager. The active cell is inverted after,
    -- flipping its background to black and its label to white.
    for i, tw in ipairs(self._labels) do
        local rr = self._tab_row[i]
        local tx = x + self._tab_x[i]
        local ty = box_top + (rr - 1) * self._row_h
        -- Centred: a row's spare width widens its cells (init).
        tw:paintTo(bb, tx + math.floor((self._tab_w[i] - tw:getSize().w) / 2), ty + self.pad_v)
        if self.focus_cells and self.focus_cells[i] then
            self.focus_cells[i].dimen = Geom:new{
                x = tx, y = ty, w = self._tab_w[i], h = self._row_h }
        end
    end

    -- Invert the active cell -> solid black box with a white label (same idiom
    -- as the source chip bars + the black heading strips in the bodies).
    do
        local rr = self._tab_row[self.active]
        local tx = x + self._tab_x[self.active]
        local ty = box_top + (rr - 1) * self._row_h
        bb:invertRect(tx, ty, self._tab_w[self.active], self._row_h)
    end

    -- Enclosing frame + internal separators, per row. Drawn LAST so they stay
    -- black (the inverted active cell would otherwise flip them to white). A
    -- separator butting the black active cell is black-on-black (invisible) --
    -- the same as the segmented chip bars, where the frame defines that edge.
    for r = 1, self._n_rows do
        local x0, x1, ty
        for i = 1, #self._labels do
            if self._tab_row[i] == r then
                local tx = x + self._tab_x[i]
                x0 = x0 and math.min(x0, tx) or tx
                x1 = x1 and math.max(x1, tx + self._tab_w[i]) or (tx + self._tab_w[i])
                ty = box_top + (r - 1) * self._row_h
            end
        end
        if x0 then
            local rh = self._row_h
            bb:paintRect(x0, ty, x1 - x0, border, Blitbuffer.COLOR_BLACK)               -- top
            bb:paintRect(x0, ty + rh - border, x1 - x0, border, Blitbuffer.COLOR_BLACK) -- bottom
            bb:paintRect(x0, ty, border, rh, Blitbuffer.COLOR_BLACK)                    -- left
            bb:paintRect(x1 - border, ty, border, rh, Blitbuffer.COLOR_BLACK)           -- right
            for i = 1, #self._labels do
                if self._tab_row[i] == r then
                    local tx = x + self._tab_x[i]
                    if tx > x0 then  -- internal boundary (left edge of a non-first cell)
                        bb:paintRect(tx, ty, sep_w, rh, Blitbuffer.COLOR_BLACK)
                    end
                end
            end
        end
    end

    -- Full-width baseline under the strip (the content boundary): the tab cells
    -- sit on a continuous rule that runs past them to both modal edges. Drawn
    -- heavier than the thin segmented frame so it reads as a solid black rule
    -- rather than a faint grey hairline. Overshoots the right by the window
    -- border (same trick as the body's heading bar) so it reaches the frame
    -- edge instead of stopping a hair short.
    local base_h = Screen:scaleBySize(2)
    local base_y = box_top + self._n_rows * self._row_h - base_h
    bb:paintRect(x, base_y, self.dimen.w + Size.border.window, base_h, Blitbuffer.COLOR_BLACK)

    -- The keys' focus: the kit's ring set in from the cell, as on a
    -- segmented control (maintainer: like the reading status), on any tab,
    -- the active one too. An inverted cell read as a second tab picked.
    if self._focused_idx and self._tab_x[self._focused_idx] then
        local Kit = require("lib/bookshelf_popup_kit")
        local fr = self._tab_row[self._focused_idx]
        local inset = border + Space.px(3)
        Kit.invertRing(bb,
            x + self._tab_x[self._focused_idx] + inset,
            box_top + (fr - 1) * self._row_h + inset,
            self._tab_w[self._focused_idx] - 2 * inset,
            self._row_h - 2 * inset,
            Kit.focusWidth(), Space.px(4))
    end
end

function TabBar:onTapTab(_arg, ges)
    if not (ges and ges.pos) then return false end
    local rel_x = ges.pos.x - self.dimen.x
    local rel_y = ges.pos.y - self.dimen.y - self.top_pad
    local row   = math.floor(rel_y / self._row_h) + 1
    for i = 1, #self.tabs do
        if self._tab_row[i] == row
                and rel_x >= self._tab_x[i] and rel_x < self._tab_x[i] + self._tab_w[i] then
            if i ~= self.active and self.on_select then self.on_select(i) end
            return true
        end
    end
    return true   -- swallow taps elsewhere on the strip
end

-- FocusManager (not plain InputContainer) so dpad / keyboard arrows navigate
-- across the tab row, the active tab body, and the footer buttons. FocusManager
-- extends InputContainer, so touch is unaffected. self.layout is (re)built each
-- _assemble; widgets it references must be FRESH each assemble (mergeLayout nils
-- a merged child's layout), so the body and footer are rebuilt per assemble.
local ReviewsModal = FocusManager:extend{
    title      = nil,
    subtitle   = nil,   -- optional second line under the title (e.g. source note)
    html_body  = nil,
    tabs       = nil,   -- optional { {label=, html=}, ... }; >1 shows a tab bar
    active_tab = nil,   -- 1-based index of the initially-selected tab
    on_tab_close = nil, -- optional fn(active_tab_index) fired once on dismiss
    width      = nil,
    height     = nil,
    -- tabs entries may be HTML ({ label, html, id }) or native ({ label, id,
    -- widget_builder = function(avail_w, avail_h, show_parent) -> widget }).
    -- A widget tab's body (e.g. the scrollable tag pills) is mounted only while
    -- that tab is active, so its scroller never coexists with the HTML scroller.
    -- Optional function(avail_w) -> widget, shown at the top in place of a title
    -- bar (the book-detail cover + metadata header). Rebuilt on each re-layout.
    header_builder = nil,
    on_refresh = nil,   -- optional callback fired by the Refresh button
    on_open    = nil,   -- optional; wires an "Open" footer button (opens the book)
    book       = nil,   -- optional; the book the header shows (its opening flex)
    open_text  = nil,   -- optional; that button's label ("Open" when nil)
    extra_buttons = nil, -- optional { { text, callback }, ... }: a row above
                        -- the footer's (a source's record: Download and open,
                        -- Download in the background). Each closes the popup,
                        -- then acts.
    on_close   = nil,   -- optional callback fired once when the modal is
                        -- genuinely dismissed (NOT on Refresh, which reopens).
                        -- Used to return to the caller (e.g. the book menu)
                        -- when opened from there; left nil for the hero
                        -- "N reviews" tap, which just closes.
    bw         = nil,   -- owning BookshelfWidget; used to reach its footer
                        -- corner buttons (start menu, micro-modules grid)
                        -- while this popup is the topmost widget.
}

function ReviewsModal:init()
    local _perf_init_t0 = _gettime()
    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    -- Near-fullscreen with the standard screen-edge inset (matches TextViewer).
    self.width  = self.width  or (screen_w - Space.px(30))
    self.height = self.height or (screen_h - Space.px(30))
    -- The header band: with a cover header (the book menu), the header and
    -- the tabs sit on a light grey, a shade darker than the strips some tabs
    -- open with (STRIP_BG, 0xEE), so the two read apart (maintainer).
    self._band = self.header_builder and Blitbuffer.COLOR_GRAY_D or nil

    -- Source tabs (e.g. File vs Hardcover description). Only meaningful with 2+.
    self._tabs = (type(self.tabs) == "table" and #self.tabs > 0) and self.tabs or nil
    self._active_tab = self.active_tab or 1
    if self._tabs and (self._active_tab < 1 or self._active_tab > #self._tabs) then
        self._active_tab = 1
    end

    -- Persisted, reader-adjustable body font size for the now-active tab.
    -- Must run after self._tabs/_active_tab are set (_fontSizeKey needs them).
    self.font_size = self:_readFontSize()

    -- A tab may carry multiple HTML "sources" (e.g. Embedded vs Hardcover
    -- description), toggled by a chip bar above the body rather than a top-level
    -- tab each. Track the selected source per tab.
    if self._tabs then
        for _i, t in ipairs(self._tabs) do
            if type(t.sources) == "table" and #t.sources > 0 then
                t._active_source = t.active_source or 1
                if t._active_source < 1 or t._active_source > #t.sources then
                    t._active_source = 1
                end
            end
        end
    end

    -- Horizontal content inset, shared by the HTML body's CSS padding, the tab
    -- strip's left inset, the tag tab's pill inset, and the header's L/R + top
    -- padding -- so tabs, bodies and header all line up.
    self._side_pad = Space.px(28)

    -- ADD to key_events, don't replace it: FocusManager:_init already populated
    -- it with the focus-move (arrow) + Press bindings we rely on for dpad nav.
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    if Device:isTouchDevice() then
        local full = Geom:new{ x = 0, y = 0, w = screen_w, h = screen_h }
        self.ges_events = {
            TapClose = {
                GestureRange:new{ ges = "tap", range = full },
            },
            -- #171: any multiswipe closes the window, matching KOReader's
            -- fullscreen widgets (TextViewer etc.) -- consistent with the
            -- native Show-info description window the reporter referenced.
            MultiSwipe = {
                GestureRange:new{ ges = "multiswipe", range = full },
            },
            -- Horizontal swipe switches tabs (west = next, east = prev), like
            -- the main shelf's page swipes. The body scrollers handle the event
            -- first (they're children), so vertical scrolling is unaffected and
            -- only swipes they ignore (horizontal) reach this handler.
            Swipe = {
                GestureRange:new{ ges = "swipe", range = full },
            },
        }
    end

    -- Book-detail header (cover + title/author/metadata) sits where a title bar
    -- would, built by the caller (header_builder). No title bar: the header
    -- already shows the title, and the footer has a Close button. The header's
    -- cover bb is one-shot (freed after paint), so it's rebuilt fresh on every
    -- _assemble (mirrors the long-press menu's _reinitDialog); here we build one
    -- only to measure its height for the body budget.
    local header_h = 0
    local _perf_header_t0 = _gettime()
    if self.header_builder then
        local probe = self:_buildHeader()
        header_h = probe and probe:getSize().h or 0
    end
    local _perf_header_ms = (_gettime() - _perf_header_t0) * 1000

    -- Footer row: (Open) | (Refresh) | zoom - | zoom + | Close.
    --
    -- CLOSE HOLDS THE BOTTOM-RIGHT CORNER (issue 338 #2), a straight swap of
    -- the original Close-left/Open-right row. The reporter's case, verified
    -- against KOReader source: ImageViewer, the book-cover viewer and the
    -- description viewer all put Close at the bottom-RIGHT, and a reader
    -- trained by those kept opening the book when they meant to close this
    -- popup. Open takes the slot Close vacated -- the corner belongs to
    -- Close whether or not a caller wires Open at all.
    local button_row = {}
    -- Open the book. Only when a caller wired on_open. The popup stays ON
    -- SCREEN through the document load - closing it first exposed the shelf
    -- for the whole load gap (a visible flash). Feedback is painted straight
    -- to the framebuffer (the load blocks the UI loop): the Open button
    -- inverts and the header cover flexes open. onClose runs AFTER the open
    -- kicks off; by then ShowingReader has armed the shelf's transition
    -- paint suppression, so the close repaints nothing and the framebuffer
    -- keeps showing the popup until the reader's first paint replaces it.
    if self.on_open then
        button_row[#button_row + 1] = {
            text = self.open_text or _("Open"),
            id   = "open",
            callback = function()
                local cb = self.on_open
                if not cb then return end
                pcall(function() self:_paintOpenFeedback() end)
                -- The spine tap that opened this popup is still recorded as
                -- SpineWidget.last_tapped for the SAME book - the shelf-side
                -- opening effect would capture POPUP pixels at the covered
                -- spine's rect and paint corruption. Clear the rendezvous.
                pcall(function()
                    require("lib/bookshelf_spine_widget").last_tapped = nil
                end)
                cb()
                self:onClose()
            end,
        }
    end
    -- Refresh only when a caller supplied on_refresh (unused by the book-detail
    -- popup; reviews load cache-first). Kept for any other caller.
    if self.on_refresh then
        button_row[#button_row + 1] = {
            text = _("Refresh"),
            callback = function()
                local cb = self.on_refresh
                self._suppress_close_cb = true
                self:onClose()
                if cb then cb() end
            end,
        }
    end
    -- Font size controls (description text was reported as too small and not
    -- adjustable, issue #116). Step down / up within the clamp; the change
    -- re-renders the HTML in place and persists.
    -- Long-press either zoom button to reset to the default size (a quick way
    -- to find the baseline; not meant to be especially discoverable).
    local function resetFontSize()
        self:_changeFontSize(DESC_FONT_DEFAULT - (self.font_size or DESC_FONT_DEFAULT))
    end
    button_row[#button_row + 1] = {
        text = ZOOM_OUT_GLYPH,
        font_face = "symbols",
        font_bold = false,
        callback = function() self:_changeFontSize(-DESC_FONT_STEP) end,
        hold_callback = resetFontSize,
    }
    button_row[#button_row + 1] = {
        text = ZOOM_IN_GLYPH,
        font_face = "symbols",
        font_bold = false,
        callback = function() self:_changeFontSize(DESC_FONT_STEP) end,
        hold_callback = resetFontSize,
    }
    button_row[#button_row + 1] = {
        text = _("Close"),
        callback = function() self:onClose() end,
    }
    -- Keep the row spec; the footer ButtonTable is rebuilt FRESH each _assemble
    -- (merging its layout into the modal's nils it, so a reused one would lose
    -- its focus layout after the first tab switch).
    self._button_row = button_row

    -- Source/section tab bar. Built only when there are 2+ tabs.
    self._tab_row = self:_buildTabRow()
    local tabs_h = self._tab_row and self._tab_row:getSize().h or 0

    local buttons_h  = self:_buildButtons():getSize().h
    local html_h     = self.height - header_h - buttons_h - tabs_h
    if html_h < Screen:scaleBySize(80) then
        html_h = Screen:scaleBySize(80)
    end
    -- Body height, shared by the HTML scroller and any native (widget) tab.
    self._body_h = html_h

    -- Embed the Nerd Font symbols face via @font-face so the star rows use the
    -- exact same glyphs (F005/F123/F006) as the ratings UI. MuPDF's HTML engine
    -- doesn't fall back to that font for Private-Use-Area codepoints, but it
    -- DOES honour an @font-face that points at the file directly (same path the
    -- rest of KOReader loads it from). If the font can't be resolved we just
    -- skip the rule and the glyphs fall back to blank -- no crash.
    local css = REVIEW_CSS
    local symbols_path = ffiutil.realpath(FontList.fontdir .. "/nerdfonts/symbols.ttf")
    if symbols_path then
        css = string.format(
            '@font-face { font-family: "nerdstars"; src: url("%s"); }\n%s',
            symbols_path, REVIEW_CSS)
    end
    -- Content padding via CSS body padding in PIXELS. With @page margin zeroed
    -- (above), MuPDF doesn't scale CSS pixels, so px padding stays fixed as the
    -- A+/A- font size changes. Padding (not a layout inset) keeps the scroll
    -- widget full-width, so its scrollbar sits at the frame edge rather than
    -- floating inward. Top/bottom padding too, so text doesn't hug the title
    -- bar / footer line.
    local h_pad = self._side_pad
    local v_pad = Space.px(28)
    css = css .. string.format("\nbody { padding: %dpx %dpx; }", v_pad, h_pad)
    -- The UI font, so the description reads in the same typeface as the
    -- rest of the modal and the shelf (issue 284). Skipped, leaving MuPDF's
    -- sans-serif, when the font cannot be found on disk.
    local ok_f, Fonts = pcall(require, "lib/bookshelf_fonts")
    local ui_css = ok_f and Fonts.uiFontCss and Fonts.uiFontCss("bsui") or ""
    if ui_css ~= "" then
        css = ui_css .. css .. '\nbody { font-family: "bsui", sans-serif; }'
    end
    -- Kept so _changeFontSize can re-render via htmlbox_widget:setContent
    -- without rebuilding the @font-face rule.
    self._css = css

    -- Deferred, NOT built here. Constructing the scroll widget runs
    -- HtmlBoxWidget:setContent, i.e. a full MuPDF parse + layout of the
    -- description -- measured at 70ms on a PW5. A long press opens the Edit
    -- tab, which never shows it, and a book with both an embedded and a
    -- Hardcover description uses per-source bodies instead, so the widget was
    -- built, held and freed without ever being painted.
    --
    -- _activeBody builds it on first use. Every other reader is already
    -- nil-guarded (_renderHtml, _isRetainedBody, onCloseWidget), and
    -- _switchTab's _renderHtml call runs BEFORE _activeBody, so on the first
    -- switch to an HTML tab it simply no-ops and _activeBody then creates the
    -- widget with that tab's content.
    self._scroller_opts = {
        html_body         = self:_activeHtml(),
        css               = css,
        default_font_size = Screen:scaleBySize(self.font_size),
        -- Full width, the bar at its right edge against the frame's border.
        -- The bar is a rail (see _scroller) with no right edge of its own, so
        -- the old +1px trick that overlapped a boxed bar's border with the
        -- frame's is gone.
        width             = self.width,
        scroll_bar_width  = require("lib/bookshelf_snug_scroll").scroll_bar_width,
        height            = html_h,
        dialog            = self,
    }

    -- Separator line between the scrollable reviews and the button row, so
    -- the buttons read as a distinct footer (the title bar already has its
    -- own bottom line).
    local button_separator = LineWidget:new{
        background = Blitbuffer.COLOR_DARK_GRAY,
        dimen = Geom:new{
            w = self.width,
            h = Size.line.medium,
        },
    }

    -- Stash the chrome pieces _assemble reuses, plus the screen size for the
    -- centring container.
    self._button_separator = button_separator
    self._screen_w         = screen_w
    self._screen_h         = screen_h
    self:_assemble()
    -- init is where the long-press wait actually lives, and it was
    -- uninstrumented: _assemble's own line reports buildHeader~0 because the
    -- header was already built and cached by the height probe above, and the
    -- scroller is built between the two. So _assemble TOTAL is a floor, not
    -- the wait.
    logger.dbg(string.format(
        "[bookshelf perf] ReviewsModal:init: header=%.0fms TOTAL=%.0fms tab=%s",
        _perf_header_ms or 0,
        (_gettime() - _perf_init_t0) * 1000, tostring(self._active_tab)))
end

-- Same root cause as BookshelfWidget's own handleEvent: UIManager:sendEvent
-- only delivers to the topmost widget, so while this popup is up, FM's
-- registered modules never see non-gesture Dispatcher-action events
-- (IncreaseFlIntensity from a brightness gesture, ToggleNightMode, etc.).
-- Gesture events need no special handling here -- InputContainer's normal
-- dispatch already reaches onTapClose/onSwipe, which check _tryPassthrough
-- themselves at the point they'd otherwise swallow/act. (onMultiSwipe
-- deliberately skips the passthrough and always closes -- see #171.)
--
-- Deliberately no Device.screen_saver_lock guard here (unlike
-- BookshelfWidget:handleEvent's #84 fix): that guard exists so the home
-- surface doesn't steal a pending gesture-unlock screensaver's wake gesture.
-- This popup is a transient, user-opened modal -- it can't be the topmost
-- widget while a wake-gesture-lock is pending the way the home surface can
-- -- and even if it somehow were, _tryPassthrough (where the FM-zone walk
-- actually happens) is only reached via this popup's own gesture handlers,
-- not inline here, so the #84 shape doesn't reproduce.
function ReviewsModal:handleEvent(event)
    if event.handler == "onGesture" then
        return InputContainer.handleEvent(self, event)
    end
    if InputContainer.handleEvent(self, event) then return true end
    if GestureZones.takePageKey(event, self) then return true end
    return GestureZones.forwardToLive(event, self)
end

-- Build a FRESH footer ButtonTable (zoom -/+, Close, optional Refresh) from the
-- stored row spec. Fresh each assemble so its focus layout survives merging.
function ReviewsModal:_buildButtons()
    local rows = { self._button_row }
    if type(self.extra_buttons) == "table" and #self.extra_buttons > 0 then
        local extra = {}
        for i, b in ipairs(self.extra_buttons) do
            local cb = b.callback
            extra[i] = { text = b.text, enabled = b.enabled, callback = function()
                self:onClose()
                if cb then cb() end
            end }
        end
        rows = { extra, self._button_row }
    end
    local bt = ButtonTable:new{
        width       = self.width,
        buttons     = require("lib/bookshelf_popup_kit").uiFontButtons(rows),
        show_parent = self,
    }
    -- Keep a handle on the live table so the Open flow can find the Open
    -- button's painted rect for its pressed-state fill.
    self._footer_buttons = bt
    -- The keys' focus as the kit's ring, not the button inverted (which
    -- reads as "on").
    local Kit = require("lib/bookshelf_popup_kit")
    Kit.ringFocusTable(bt, { Space.px(10), Space.px(4) }, Kit.RADIUS)
    return bt
end

-- Build a FRESH book-detail header (cover + metadata) inset by the header pads,
-- or nil if no header_builder. Fresh each call because the cover bb is one-shot
-- (freed after paint); a reused header would paint garbage on the next layout.
function ReviewsModal:_buildHeader()
    if not self.header_builder then return nil end
    -- Cache the header for the modal's lifetime. The cover/title/metadata don't
    -- change while the popup is open (cover-changing actions reopen it), so
    -- _assemble (every tab switch / chip toggle / rating tap) can reuse the same
    -- widget instead of re-decoding the cover each time -- the main per-assemble
    -- allocation. The header keeps its cover bb alive (header_builder returns it
    -- as _owned_cover_bb); we free it once in onCloseWidget.
    if self._header_widget then return self._header_widget end
    local pad = self._side_pad  -- L/R + top match the tabs / body inset
    local inner = self.header_builder(self.width - 2 * pad, self._band)
    if not inner then return nil end
    self._owned_cover_bb = inner._owned_cover_bb
    -- The header's cover frame (stamps its painted dimen): the Open button
    -- flexes it open as feedback while the document loads.
    self._header_cover = inner._cover_thumb
    self._key_cover = inner._key_cover   -- a stop for the keys (_assemble)
    local frame = FrameContainer:new{
        bordersize     = 0,
        margin         = 0,
        padding_left   = pad,
        padding_right  = pad,
        padding_top    = pad,
        padding_bottom = Space.px(8),  -- tight to the tab bar below
        inner,
    }
    -- Top-right close icon. The old title bar that carried one was removed in
    -- favour of this cover/metadata header. Opaque white so it sits cleanly
    -- over a long title behind it; a tap closes the popup. Uses KOReader's
    -- own stock "close" icon (resources/icons/mdlight/close.svg, the same
    -- light-stroke X TitleBar uses everywhere else) instead of a Nerd Font
    -- glyph -- the filled glyph read visibly heavier/bolder than the rest of
    -- the app's close affordances. Sized to match TitleBar's own right_icon
    -- exactly (ui/widget/titlebar.lua: right_icon_size_ratio=0.6 applied to
    -- DGENERIC_ICON_SIZE=40, i.e. the same icon the reading calendar and
    -- every other stock TitleBar-based dialog use for their close button).
    local DGENERIC_ICON_SIZE = G_defaults:readSetting("DGENERIC_ICON_SIZE")
    local icon_size = Screen:scaleBySize(DGENERIC_ICON_SIZE * 0.6)
    local side_m = Space.px(8)
    local top_m  = Space.px(6)
    local x_box = FrameContainer:new{
        background = self._band or Blitbuffer.COLOR_WHITE, bordersize = 0, margin = 0,
        padding = Screen:scaleBySize(4),  -- small tap target around the icon
        IconWidget:new{ icon = "close", width = icon_size, height = icon_size,
            alpha = self._band and true or false },   -- on the band, not a white square (no == nil: cdata)
    }
    local x_btn = InputContainer:new{
        dimen = Geom:new{ w = x_box:getSize().w, h = x_box:getSize().h }, x_box }
    x_btn.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = x_btn.dimen } } }
    x_btn.onTap = function() self:onClose(); return true end
    local hsize = frame:getSize()
    x_btn.overlap_offset = { hsize.w - x_btn:getSize().w - side_m, top_m }
    self._header_widget = OverlapGroup:new{
        dimen = Geom:new{ w = hsize.w, h = hsize.h },
        frame,
        x_btn,
    }
    -- The header band (maintainer: it separates the header and tabs from the
    -- tab's page): its ground under the header, the window's top corners
    -- rounded as the window's are inside its border.
    if self._band then
        local band, hw = self._band, self._header_widget
        local r = math.max(0, Space.radius.window - Size.border.window)
        local paint = hw.paintTo
        hw.paintTo = function(w, bb, x, y)
            local sz = w:getSize()
            if r > 0 then
                bb:paintRoundedRect(x, y, sz.w, math.min(sz.h, 2 * r), band, r)
                bb:paintRect(x, y + r, sz.w, sz.h - r, band)
            else
                bb:paintRect(x, y, sz.w, sz.h, band)
            end
            return paint(w, bb, x, y)
        end
    end
    return self._header_widget
end

-- Active tab's body widget. Returns (widget, is_native, focus_widget). Built
-- FRESH each call (no cache) so its focus layout is intact when merged into the
-- modal's (merging nils it). focus_widget is the body's focusable element(s):
-- a single object with a `.layout` (the builder attaches it as `.focus_table`,
-- e.g. one ButtonTable) or an ARRAY of such objects in visual top-to-bottom
-- order (`.focus_tables`, e.g. the Edit tab's several ButtonTables plus its
-- one-off star/button rows) -- or nil for HTML / pills with no dpad support.
-- HTML tabs reuse the single scroll_html.
--- Build the shared HTML scroll widget, on first use. See init for why this
--- is not done there: it is a MuPDF parse + layout that the Edit tab never
--- shows. Refreshes html_body at build time so it picks up the tab that is
--- actually being shown, not whatever was active during init.
function ReviewsModal:_makeScrollHtml()
    local o = self._scroller_opts
    if not o then return nil end
    o.html_body = self:_activeHtml()
    -- ...and the size to render it AT. _scroller_opts was captured in init,
    -- when the size belonged to whichever tab opened first -- which on the
    -- long-press route into this popup is the EDIT tab, not the description
    -- (issue #363). Refreshing only html_body built the description's scroller
    -- at the Edit tab's size: the store held the right number, _switchTab had
    -- already loaded it into self.font_size, and the text still came out at the
    -- other tab's size, because nothing had told the scroller. Invisible
    -- whenever the two sizes happen to match, which is why it took a reporter
    -- with edit=18 and description=26 to surface it.
    o.default_font_size = Screen:scaleBySize(self.font_size)
    local _t = _gettime()
    local w = self:_scroller(o)
    logger.dbg(string.format("[bookshelf perf] ReviewsModal: scroller built lazily in %.0fms",
        (_gettime() - _t) * 1000))
    return w
end

function ReviewsModal:_activeBody()
    local tab = self._tabs and self._tabs[self._active_tab]
    if tab and tab.widget_builder then
        local w = tab.widget_builder(self.width, self._body_h, self)
        local focus = (type(w) == "table") and (w.focus_tables or w.focus_table) or nil
        return w, true, focus
    end
    if tab and tab.sources and (#tab.sources > 1 or tab.header_buttons) then
        -- Multi-source body (or one source with buttons of its own): a chip bar above its own HTML scroller (built fresh
        -- here so a chip switch / font change rebuilds it). Treated like an HTML
        -- tab for cropping (the scroller manages its own painting).
        local body = self:_buildSourcedBody(tab, self.width, self._body_h)
        -- The strip's controls as the body's focus row: a fresh table
        -- each time, as merging takes a child's layout away and the body is
        -- kept between switches.
        -- (mergeLayoutInVertical calls disableFocusManagement on it.)
        local focus = body.strip_keys and { layout = { body.strip_keys },
            disableFocusManagement = function() end } or nil
        return body, false, focus
    end
    self.scroll_html = self.scroll_html or self:_makeScrollHtml()
    return self.scroll_html, false, nil
end

-- An "Embedded | Hardcover" segmented control toggling a tab's active HTML
-- source: the popup's rounded control (lib/bookshelf_popup_kit), the selected
-- source filled black. Built fresh each assemble; tapping an inactive source
-- switches it and reassembles. Left-inset to align with the body text.
function ReviewsModal:_buildSourceChips(tab)
    local PopupKit = require("lib/bookshelf_popup_kit")
    -- tab.header_buttons(modal, tab) -> the tab's own actions at the strip's
    -- right end (the Description tab's Search online, issue 623). Called on
    -- every build, so they follow the active source.
    local buttons = tab.header_buttons and tab.header_buttons(self, tab) or nil
    if #tab.sources < 2 then
        -- One source: nothing to switch, the buttons alone.
        local strip = PopupKit.headerRow{ width = self.width, inset = self._side_pad, buttons = buttons }
        strip.keys = ReviewsModal._stripKeys(nil, buttons)
        return strip
    end
    local items = {}
    for i, src in ipairs(tab.sources) do
        items[i] = { key = i, label = src.label or tostring(i) }
    end
    local seg, seg_rows = PopupKit.segmented{
        items = items, active = tab._active_source,
        face  = PopupKit.sourceFace(self.font_size),
        pad_v = PopupKit.SOURCE_PAD_V,
        on_pick = function(i)
            tab._active_source = i
            -- The keys' cursor stays on the cell picked, not back to the first.
            local sel = Device:hasDPad() and self.selected and { x = self.selected.x, y = self.selected.y }
            self:_assemble()
            self:_refocus(sel)
            UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
        end,
    }
    -- On the tab's controls strip; .seg lets a tab with its own button (My
    -- review's Edit, Hardcover's Refresh) build one strip holding both.
    local strip = PopupKit.headerRow{ width = self.width, inset = self._side_pad, left = seg,
        buttons = buttons }
    strip.seg = seg
    -- Its cells, for the keys (the body's focus row): left out, Embedded /
    -- Hardcover could not be reached by key (maintainer, desktop).
    strip.seg_rows = seg_rows
    strip.keys = ReviewsModal._stripKeys(seg_rows[1], buttons)
    return strip
end

-- _stripKeys(cells, buttons) -> what the keys can reach on a controls strip,
-- left to right: the source switch's cells, then the buttons that can act
-- (Search online was no stop at all, and its results could not be stepped
-- through). nil with nothing to reach.
function ReviewsModal._stripKeys(cells, buttons)
    local out = {}
    for _i, c in ipairs(cells or {}) do out[#out + 1] = c end
    for _i, b in ipairs(buttons or {}) do
        if b.enabled ~= false then out[#out + 1] = b end
    end
    return #out > 0 and out or nil
end

-- _refocus(sel): the keys' cursor back at sel after a rebuild, or on the
-- nearest stop to its left where the row is shorter now.
function ReviewsModal:_refocus(sel)
    local row = sel and self.layout[sel.y]
    if not (row and #row > 0) then return end
    self:moveFocusTo(math.min(sel.x, #row), sel.y, FocusManager.FORCED_FOCUS)
end

-- refreshSources(): a sourced tab's sources (or its buttons) changed -- the
-- Description tab's online results came in or stepped on: drop the rendered
-- bodies and rebuild the active tab.
function ReviewsModal:refreshSources()
    if self._dismissed then return end
    -- The body on show is one of the cached ones: freed with them here, so
    -- _assemble must not free it again.
    local cur = self._tab_body
    local cached = cur and cur ~= self.scroll_html and self:_isRetainedBody(cur)
    self:_freeSourcedCache()
    if cached then self._tab_body = nil end
    local sel = Device:hasDPad() and self.selected and { x = self.selected.x, y = self.selected.y }
    self:_assemble()
    self:_refocus(sel)
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
end

-- Free every cached sourced-description body (their MuPDF docs + bbs).
function ReviewsModal:_freeSourcedCache()
    if self._sourced_cache then
        for _i, body in pairs(self._sourced_cache) do
            body:handleEvent(Event:new("CloseWidget"))
        end
    end
    self._sourced_cache = {}
end

-- True when a body must NOT be freed on an _assemble swap because it's retained
-- for reuse: the shared scroll_html, or a cached sourced-description body.
function ReviewsModal:_isRetainedBody(w)
    if not w then return false end
    if w == self.scroll_html then return true end
    if self._sourced_cache then
        for _i, body in pairs(self._sourced_cache) do
            if body == w then return true end
        end
    end
    return false
end

-- Shelf menu + an HTML scroller sized to the remaining body height. CACHED per
-- source (Embedded / Hardcover): switching the chip or tabbing back reuses the
-- already-rendered body instead of allocating a fresh MuPDF render each time.
-- The cache is keyed by source index and invalidated when the font size changes
-- (the render depends on it); the retained bodies are freed at close (or on
-- font change) -- see _freeSourcedCache.
function ReviewsModal:_buildSourcedBody(tab, w, h)
    local idx = tab._active_source or 1
    if self._sourced_cache_font ~= self.font_size then
        self:_freeSourcedCache()
        self._sourced_cache_font = self.font_size
    end
    self._sourced_cache = self._sourced_cache or {}
    if self._sourced_cache[idx] then return self._sourced_cache[idx] end

    -- No rule under the chips: the popup draws lines only in its frame.
    local chips  = self:_buildSourceChips(tab)
    local chip_h = chips:getSize().h
    local src    = tab.sources[idx] or tab.sources[1]
    -- Shrink (not drop) the body's top padding to a small residual: the chip
    -- bar's own bottom padding already supplies most of the gap -- same value
    -- as the Reviews tab's own header gap (lib/bookshelf_widget.lua's
    -- _headedHtmlBody).
    -- (A later rule overrides just padding-top from the shared `body { padding }`.)
    local css = self._css .. string.format("\nbody { padding-top: %dpx; }", Space.px(8))
    local scroller = self:_scroller{
        html_body         = (src and src.html) or "<p></p>",
        css               = css,
        default_font_size = Screen:scaleBySize(self.font_size),
        -- As self.scroll_html above: full width, a rail against the border.
        width             = w,
        scroll_bar_width  = require("lib/bookshelf_snug_scroll").scroll_bar_width,
        height            = math.max(Screen:scaleBySize(80), h - chip_h),
        dialog            = self,
    }
    local body = VerticalGroup:new{ align = "left", chips, scroller }
    body.strip_keys = chips.keys
    self._sourced_cache[idx] = body
    return body
end

-- (Re)build the vgroup + frame from the current active tab's body, and the dpad
-- focus layout (tab cells row > body focusables > footer). Called at init and on
-- every tab switch / state change. Body + footer are rebuilt fresh each time
-- (mergeLayoutInVertical nils a merged child's layout).
function ReviewsModal:_assemble()
    -- Perf instrumentation (issue: slow Embedded/Hardcover genre-chip switch
    -- on the Tags tab) -- times each step so a slow _assemble can be narrowed
    -- down to a specific stage instead of guessing. _activeBody() is the
    -- prime suspect for widget tabs (Edit/Tags): it re-invokes the tab's
    -- ENTIRE widget_builder closure from scratch on every call.
    local _t0 = _gettime()
    -- Free the PREVIOUS tab body's native resources before replacing it.
    -- _assemble runs on every tab/chip switch, font change and rebuildTab (e.g.
    -- every star tap), so the orphaned body would otherwise never receive
    -- onCloseWidget -- leaking its MuPDF html doc + the scroll container's
    -- screen-sized blitbuffer (HtmlBoxWidget's own comment says free() MUST be
    -- called when a widget is replaced). The shared scroll_html is reused across
    -- HTML tabs, so it's exempt here (freed in onCloseWidget instead).
    if self._tab_body and not self:_isRetainedBody(self._tab_body) then
        self._tab_body:handleEvent(Event:new("CloseWidget"))
    end
    local _t1 = _gettime()
    local body, is_native, body_focus = self:_activeBody()
    local _t2 = _gettime()
    self._tab_body = body
    -- Crop inner self-repaints (pill tap-feedback inverts) to the native scroll
    -- body when it's active; HTML tabs manage their own painting. KOReader
    -- repaints the crop at its dimen, and a tab body that is a bare
    -- VerticalGroup (the Cover tab) never gets one: a page chevron's tap
    -- highlight crashed on it (issue 585). A borderless frame around the
    -- body records its dimen when painted, whatever the tab builds. A body
    -- that is a scroll container already is the crop, as KOReader expects;
    -- the frame also answers getCropRegion, which an icon button's tap flash
    -- (UIManager:widgetInvert) asks for.
    local crop
    if is_native and not body.getCropRegion then
        crop = FrameContainer:new{
            bordersize = 0, margin = 0, padding = 0, body,
            getCropRegion = function(f) return f.dimen end,
        }
    end
    self.cropping_widget = is_native and (crop or body) or nil
    local buttons = self:_buildButtons()
    local _t3 = _gettime()
    local vg = VerticalGroup:new{ align = "left" }
    local header = self:_buildHeader()
    local _t4 = _gettime()
    if header then vg[#vg + 1] = header end
    if self._tab_row then
        vg[#vg + 1] = self._tab_row
        self._tabrow_pos = #vg
    end
    vg[#vg + 1] = crop or body
    vg[#vg + 1] = self._button_separator
    vg[#vg + 1] = buttons
    self._vgroup = vg
    self.frame = FrameContainer:new{
        background  = Blitbuffer.COLOR_WHITE,
        radius      = Space.radius.window,
        bordersize  = Size.border.window,
        padding     = 0,
        vg,
    }
    -- Fixed, centred -- no MovableContainer, so it can't be dragged around.
    self[1] = CenterContainer:new{
        dimen = Geom:new{ w = self._screen_w, h = self._screen_h },
        self.frame,
    }

    -- Focus layout: row of tab cells (if a tab bar), then the body's focusables,
    -- then the footer buttons. Up/Down crosses all three.
    self.layout = {}
    local cover = self._key_cover
    if cover then
        -- The header outlives the rest, so its ring is put out here.
        cover:handleEvent(Event:new("Unfocus"))
        self.layout[1] = { cover }
    end
    if self._tab_row and self._tab_row.focus_cells and #self._tab_row.focus_cells > 0 then
        table.insert(self.layout, self._tab_row.focus_cells)
    end
    local body_start = #self.layout + 1
    if body_focus then
        if body_focus.layout then
            self:mergeLayoutInVertical(body_focus)
        else
            -- An array of focus tables (e.g. the Edit tab's several
            -- ButtonTables plus its one-off star/button rows) -- merge each
            -- in the order given, so the combined layout reads top-to-bottom
            -- exactly like the visual body, not just the first one.
            for _i, ft in ipairs(body_focus) do
                if ft.layout then self:mergeLayoutInVertical(ft) end
            end
        end
    end
    local had_body = #self.layout >= body_start
    -- The body's rows, for bringing a focused one into view in its scroll.
    self._body_rows = had_body and { from = body_start, to = #self.layout } or nil
    self._focus_scroll = type(body) == "table" and body.focus_scroll or nil
    self:mergeLayoutInVertical(buttons)
    -- Default focus into the body when it has buttons (e.g. the Edit tab opens
    -- ready to act); otherwise the first row (tabs if present, else footer).
    local fy = had_body and body_start or 1
    self.selected = { x = 1, y = fy }
    -- Paint the initial focus highlight only on dpad/key devices. On touch-only
    -- devices (no dpad) there's no focus cursor, so showing the inverted block
    -- would be spurious -- FocusManager itself enables focus nav only when
    -- Device:hasDPad(), so match that.
    if Device:hasDPad() then
        local row = self.layout[fy]
        if row and row[1] then row[1]:handleEvent(Event:new("Focus")) end
    end
    local _t5 = _gettime()
    logger.dbg(string.format(
        "[bookshelf perf] ReviewsModal:_assemble: freePrevBody=%.0fms activeBody=%.0fms"
        .. " buildButtons=%.0fms buildHeader=%.0fms layout=%.0fms TOTAL=%.0fms",
        (_t1 - _t0) * 1000, (_t2 - _t1) * 1000, (_t3 - _t2) * 1000,
        (_t4 - _t3) * 1000, (_t5 - _t4) * 1000, (_t5 - _t0) * 1000))
end

-- onFocusMove: FocusManager's, then the focused row brought into view in
-- the body's scroll: the keys reached rows below the fold with no way to see
-- them (maintainer, desktop).
function ReviewsModal:onFocusMove(args)
    local r = require("lib/bookshelf_popup_kit").sideMove(self, args)
        or FocusManager.onFocusMove(self, args)
    self:_scrollFocusIntoView()
    return r
end

-- _scrollFocusIntoView(): scroll the body so the focused row shows whole
-- (Kit.scrollIntoView); the tabs and the footer are not in it.
function ReviewsModal:_scrollFocusIntoView()
    local scroll, rows = self._focus_scroll, self._body_rows
    if not (scroll and rows and scroll._is_scrollable and scroll.dimen and scroll.dimen.y) then return end
    local sel = self.selected
    if not (sel and sel.y >= rows.from and sel.y <= rows.to) then return end
    local item = self.layout[sel.y] and self.layout[sel.y][sel.x]
    require("lib/bookshelf_popup_kit").scrollIntoView(scroll, item)
end

-- onPageKey(dir): a page button turns the tab's pages where it has them, the
-- Cover tab's grid (GestureZones.takePageKey). A body that scrolls has
-- answered it already.
function ReviewsModal:onPageKey(dir)
    local pager = self._tab_body and self._tab_body._pager
    local to = pager and pager.goto_page and pager.page + dir
    if to and to >= 1 and to <= pager.total_pages then pager.goto_page(to) end
end

-- _fontSizeKey(): the Store key for the currently active tab's font size.
-- Falls back to DESC_FONT_KEY for the rare caller with no tabs (single-body
-- modal) or a tab missing an id.
function ReviewsModal:_fontSizeKey()
    local tab = self._tabs and self._tabs[self._active_tab]
    local id = tab and tab.id
    return (id and TAB_FONT_KEYS[id]) or DESC_FONT_KEY
end

-- _readFontSize(): clamped font size for the active tab. A tab that has never
-- been zoomed independently falls back to the current DESC_FONT_KEY value
-- (not a hardcoded default), so upgraders see no size change until they zoom
-- a tab for the first time.
function ReviewsModal:_readFontSize()
    local legacy = tonumber(Store.read(DESC_FONT_KEY, DESC_FONT_DEFAULT)) or DESC_FONT_DEFAULT
    local saved = tonumber(Store.read(self:_fontSizeKey(), legacy)) or legacy
    if saved < DESC_FONT_MIN then saved = DESC_FONT_MIN end
    if saved > DESC_FONT_MAX then saved = DESC_FONT_MAX end
    return saved
end

-- _changeFontSize(delta): step the active tab's body font size, persist it
-- under that tab's own key, and re-render the HTML in place (no modal reopen,
-- so the buttons stay put). Clamped to [DESC_FONT_MIN, DESC_FONT_MAX]; a
-- no-op at the clamp edges.
function ReviewsModal:_changeFontSize(delta)
    local new = (self.font_size or DESC_FONT_DEFAULT) + delta
    if new < DESC_FONT_MIN then new = DESC_FONT_MIN end
    if new > DESC_FONT_MAX then new = DESC_FONT_MAX end
    if new == self.font_size then return end
    self.font_size = new
    -- Deferred: users tap A-/A+ repeatedly hunting for a comfortable
    -- size, and each sync save cost a full settings-file write between
    -- re-renders. Flushed once at onCloseWidget.
    Store.saveDeferred(self:_fontSizeKey(), new)
    self._font_size_dirty = true
    -- Re-render the HTML scroller at the new size, then reassemble. _assemble
    -- rebuilds the active body fresh, so native tabs (pills sized from
    -- self.font_size) pick up the new size too.
    self:_renderHtml(self:_activeHtml())
    self:_assemble()
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
end

-- _activeHtml(): the HTML body to display -- the active tab's, or the single
-- html_body when there are no tabs. When the active tab is a native (widget)
-- tab it has no html, so fall back to the first HTML tab (the scroll widget
-- needs valid content even while it's offscreen), else an empty paragraph.
function ReviewsModal:_activeHtml()
    if self._tabs then
        local t = self._tabs[self._active_tab]
        if t and t.sources and t._active_source then
            local s = t.sources[t._active_source]
            if s and s.html then return s.html end
        end
        if t and t.html then return t.html end
        for _i, tt in ipairs(self._tabs) do
            if tt.html then return tt.html end
        end
        return "<p></p>"
    end
    return self.html_body or "<p></p>"
end

-- _renderHtml(html): re-render the scroll widget in place at the current font
-- size. setContent re-layouts but leaves the previously rendered page bitmap
-- cached (HtmlBoxWidget:_render short-circuits while self.bb is non-nil, so
-- paintTo would re-blit the OLD render); freeBb drops it so the next paint
-- re-renders. resetScroll returns to the top so the scrollbar stays consistent.
function ReviewsModal:_renderHtml(html)
    if self.scroll_html and self.scroll_html.htmlbox_widget then
        local hb = self.scroll_html.htmlbox_widget
        hb:setContent(html or "", self._css, Screen:scaleBySize(self.font_size), false)
        hb:freeBb()
        self.scroll_html:resetScroll()
    end
end

-- _buildTabRow(): the source tab strip, or nil when fewer than 2 sources.
function ReviewsModal:_buildTabRow()
    if not self._tabs or #self._tabs < 2 then return nil end
    local labels = {}
    for i, t in ipairs(self._tabs) do labels[i] = t.label or tostring(i) end
    local active = self._tabs[self._active_tab]
    local label_scale = tonumber(Store.read(TAB_LABEL_FONT_KEY, 100)) or 100
    return TabBar:new{
        tabs        = labels,
        active      = self._active_tab,
        active_dark = active and active.dark_body or false,
        width       = self.width,
        left_inset  = self._side_pad,
        font_size   = TAB_LABEL_FONT_BASE * label_scale / 100,
        on_select   = function(i) self:_switchTab(i) end,
        band        = self._band,
    }
end

-- rebuildTab(): reassemble in place (rebuilds the active body fresh). Used by
-- the Edit tab after an immediate action so its buttons re-read live state
-- (status tick, rating stars, favourite +/-). No-ops safely after dismiss.
-- dropHeader(): the kept header goes (its own cover freed), so the next
-- assemble builds it again: what it says changed (the reading line after a
-- status change).
function ReviewsModal:dropHeader()
    if self._owned_cover_bb and self._owned_cover_bb.free then
        pcall(function() self._owned_cover_bb:free() end)
    end
    self._owned_cover_bb = nil
    self._header_widget = nil
end

function ReviewsModal:rebuildTab()
    if self._dismissed then return end
    self:_assemble()
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
end

-- _switchTab(i): show tab i's body and move the active highlight. HTML tabs
-- re-render the shared scroll widget in place; switching to/from a native
-- (widget) tab swaps which body is mounted, so the frame is reassembled.
function ReviewsModal:_switchTab(i)
    if not self._tabs or i == self._active_tab
            or i < 1 or i > #self._tabs then return end
    self._active_tab = i
    -- Each tab remembers its own zoom level (see TAB_FONT_KEYS); reload
    -- before anything reads self.font_size below.
    self.font_size = self:_readFontSize()
    local tab = self._tabs[i]
    if self._tab_row then
        self._tab_row.active = i
        self._tab_row.active_dark = tab and tab.dark_body or false
    end
    if not tab.widget_builder then
        -- HTML tab: load its content into the shared scroll widget first.
        self:_renderHtml(self:_activeHtml())
    end
    self:_assemble()
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
end

function ReviewsModal:onShow()
    -- Track the visible popup so the Settings "Modal tabs" font-scale picker
    -- can preview a label-size change live (see refreshTabBar). Cleared in
    -- onCloseWidget. Idempotent across repeated onShow (e.g. a sub-dialog
    -- closing over us).
    ReviewsModal._live = self
    UIManager:setDirty(self, function()
        return "ui", self.frame.dimen
    end)
    return true
end

-- refreshTabBar(): re-read the tab-label font scale and rebuild the tab strip
-- in place, then reassemble. Called live from the Settings "Modal tabs"
-- font-scale picker so the change previews without a close/reopen. Only the
-- strip's own height changes here; the body keeps its current size (a full
-- re-layout, which rebalances the body budget, happens on the next open), so
-- the fixed, centred frame just grows or shrinks a little around it.
function ReviewsModal:refreshTabBar()
    if self._dismissed then return end
    self._tab_row = self:_buildTabRow()
    self:_assemble()
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
end

function ReviewsModal:onCloseWidget()
    -- Drop the live-popup reference (see onShow) so the Settings picker stops
    -- targeting a torn-down widget. Guarded in case another popup opened after
    -- us and already reclaimed it.
    if ReviewsModal._live == self then ReviewsModal._live = nil end
    -- Settle the deferred font-size write (see _changeFontSize) now the
    -- tap burst is definitely over.
    if self._font_size_dirty then
        self._font_size_dirty = nil
        if Store.flush then Store.flush() end
    end
    -- Free the shared HTML scroller's native resources (MuPDF doc + bb). When a
    -- native tab (Edit/Tags) is active at close, scroll_html isn't in the live
    -- widget tree, so the normal CloseWidget cascade never reaches it -- free it
    -- explicitly. HtmlBoxWidget:free is idempotent, so a double-free (when it IS
    -- the active body) is harmless.
    if self.scroll_html then
        self.scroll_html:handleEvent(Event:new("CloseWidget"))
    end
    if self._tab_body and not self:_isRetainedBody(self._tab_body) then
        self._tab_body:handleEvent(Event:new("CloseWidget"))
    end
    -- Free the retained per-source description bodies (their MuPDF docs).
    self:_freeSourcedCache()
    -- The cached header kept its cover bb alive across repaints (non-disposable);
    -- free it now that the popup is gone.
    if self._owned_cover_bb and self._owned_cover_bb.free then
        pcall(function() self._owned_cover_bb:free() end)
        self._owned_cover_bb = nil
    end
    -- Reclaim the popup's churned Lua garbage: modal close is an infrequent,
    -- natural boundary, and the book-detail popup allocates a fair amount per
    -- tab/chip/rating interaction. Native resources are already freed above.
    -- In slices once the reader stops (BookshelfWidget.collectSoon), not a
    -- full collect a second later: that walked the whole heap at once
    -- (~0.5 s on a PW5), in the way of whatever the reader tapped next.
    UIManager:scheduleIn(1, function()
        local ok, BW = pcall(require, "lib/bookshelf_widget")
        if ok and BW and BW.collectSoon then BW.collectSoon() end
    end)
    -- Ghostbusters (Anti-ghosting): a flash of just where it was.
    require("lib/bookshelf_anti_ghost").dirty(nil, "ui", self.frame.dimen, UIManager)
end

-- _tryPassthrough(ev) -> boolean
-- Checked before the popup's own outside-frame swallow / tab-switch / close
-- behaviour claims a tap or swipe that lands outside our own widgets.
-- Two tiers: bookshelf's own footer corner buttons (start menu,
-- micro-modules grid -- plain child Buttons of BookshelfWidget, not FM
-- zones, so hit-tested against their already-stored dimens directly), then
-- any system zone on the live host (brightness, KOReader menu, third-party
-- corner gestures, user-configured Gestures-plugin bindings): FileManager,
-- or the parked reader while a closed book is still parked.
-- See docs/superpowers/specs/2026-07-02-book-detail-gesture-passthrough-design.md.
function ReviewsModal:_tryPassthrough(ev)
    if self.bw and ev and ev.pos then
        if self.bw._burger_dimen and ev.pos:intersectWith(self.bw._burger_dimen) then
            self.bw:_openStartMenu()
            return true
        end
        if self.bw._micromod_dimen and ev.pos:intersectWith(self.bw._micromod_dimen) then
            self.bw:_openMicroModulesFullscreen()
            return true
        end
    end
    return GestureZones.tryLiveZones(ev)
end

-- #171: any multiswipe closes, mirroring KOReader's fullscreen widgets where
-- a plain swipe-south can't close (it may scroll), so any multiswipe does.
-- Close unconditionally -- do NOT run the FM-zone passthrough here. That tier
-- includes the user's global Gestures-plugin bindings, and a configured global
-- multiswipe would otherwise fire its action instead of closing (issue #171
-- regression). KOReader's own fullscreen widgets close on any multiswipe
-- regardless of gesture config; match that.
-- _scroller(opts) -> a ScrollHtmlWidget that YIELDS an unusable swipe-down.
--
-- The stock widget's onScrollText claims every south swipe, even on page 1
-- where scrollText(-1) does nothing -- so a swipe-down over the body was
-- swallowed whether or not there was anything to scroll, and the modal never
-- saw it. Overridden per instance rather than subclassed: it is one branch,
-- and the modal is the only caller that wants it.
--
-- Only SOUTH, and only AT THE TOP. Mid-document, a swipe-down scrolls back up
-- exactly as before -- "I'd need to detect if the area has any vertical
-- scroll available first before passing to a close action". North swipes are
-- untouched: an at-the-end no-op close would fire while someone is reading
-- the last page, which is the wrong surprise.
function ReviewsModal:_scroller(opts)
    local w = ScrollHtmlWidget:new(opts)
    -- The same rail as every other scrollbar here (lib/bookshelf_snug_scroll):
    -- a left rule the text area's full height and a grey thumb to the frame's
    -- border, instead of the stock black box with a top and bottom of its own.
    local ok_s, Snug = pcall(require, "lib/bookshelf_snug_scroll")
    if ok_s and Snug and Snug._railPaint and w.v_scroll_bar then
        w.v_scroll_bar.paintTo = Snug._railPaint
    end
    local orig = w.onScrollText
    w.onScrollText = function(w_self, arg, ges)
        if ges and ges.direction == "south"
                and w_self.htmlbox_widget.page_number <= 1 then
            return false   -- nothing above: let the modal's swipe-down close
        end
        return orig(w_self, arg, ges)
    end
    return w
end

function ReviewsModal:onMultiSwipe(_arg, _ges)
    self:onClose()
    return true
end

-- Horizontal swipe cycles tabs: west (left) advances to the next tab, east
-- (right) goes back, wrapping at the ends. Only horizontal swipes are claimed;
-- vertical ones fall through to _tryPassthrough (a reserved-zone swipe, e.g.
-- a right-edge brightness swipe) and then return false (the body scrollers
-- keep whatever's left -- they're children, so they saw it first anyway).
function ReviewsModal:onSwipe(_arg, ges)
    local dir = ges and ges.direction
    if dir == "west" or dir == "east" then
        -- If the active body has its own horizontal pagination (the Cover
        -- grid), page within it first; only spill over to tab-cycling once
        -- you're already at that end. This makes swipe behave like every other
        -- paginated surface in the app while keeping tab-swipe reachable.
        local pager = self._tab_body and self._tab_body._pager
        if pager and pager.goto_page then
            if dir == "west" and pager.page < pager.total_pages then
                pager.goto_page(pager.page + 1); return true
            elseif dir == "east" and pager.page > 1 then
                pager.goto_page(pager.page - 1); return true
            end
            -- at an end: fall through to tab cycling
        end
        if self._tabs and #self._tabs > 1 then
            local n = #self._tabs
            if dir == "west" then
                self:_switchTab(self._active_tab % n + 1); return true
            else
                self:_switchTab((self._active_tab - 2) % n + 1); return true
            end
        end
    end
    -- A reserved-zone swipe (e.g. right-edge brightness) keeps its job first.
    if self:_tryPassthrough(ges) then return true end
    -- Swipe-down dismisses, matching every stock KOReader popup (issue 338
    -- #1). A south swipe only reaches here when no child claimed it: over the
    -- header, the tab chips or the footer always, and over the body exactly
    -- when the scroller had nothing above the fold to scroll back to -- see
    -- _scroller. Mid-document, the body consumes it as a scroll, so a reader
    -- paging back up never falls out of the popup.
    if dir == "south" then
        self:onClose()
        return true
    end
    return false
end

-- A book opening underneath us (e.g. the Edit tab's "Open Incognito" plugin
-- button, or any action that enters the reader) broadcasts ShowingReader as the
-- reader takes over -- close so we don't linger on top of the opening book.
-- Mirrors the old long-press menu's onShowingReader handler.
function ReviewsModal:onShowingReader()
    self:onClose()
end

-- Pressed feedback for the Open flow, painted straight to the framebuffer:
-- invert the Open button and flex the header cover open (shared painter
-- from bookshelf_widget). Widget-level repaints would never land - the
-- document load that follows blocks the UI loop.
function ReviewsModal:_paintOpenFeedback()
    local Screen = require("device").screen
    local bb = Screen and Screen.bb
    if not bb then return end
    local btn = self._footer_buttons
        and self._footer_buttons.getButtonById
        and self._footer_buttons:getButtonById("open")
    local d = btn and ((btn.dimen and btn.dimen.x and btn.dimen)
        or (btn[1] and btn[1].dimen))
    if d and d.w and d.w > 0 then
        bb:invertRect(d.x, d.y, d.w, d.h)
        pcall(function() Screen:refreshUI(d.x, d.y, d.w, d.h) end)
    end
    -- The cover flex is the same cosmetic "opening effect" the shelf uses;
    -- honour its opt-out (default on). The Open-button invert above stays as
    -- plain press feedback regardless.
    local cover = self._header_cover
    local r = cover and cover.dimen
    if r and r.x and r.w and r.w > 8 and Store.nilOrTrue("open_cover_effect") then
        pcall(function()
            require("lib/bookshelf_widget").flexCoverOpen(r,
                { rtl = require("lib/bookshelf_manga").rtl(self.book) })
        end)
    end
end

function ReviewsModal:onClose()
    self._dismissed = true  -- a live preview (the modal-tab font scale) checks it
    UIManager:close(self)
    -- Report the tab being viewed at dismiss time (once), so the caller can
    -- adopt that source. Independent of the Refresh-suppress flag.
    if self.on_tab_close and not self._tab_close_fired then
        self._tab_close_fired = true
        self.on_tab_close(self._active_tab)
    end
    -- Persist any multi-source tab's chosen source (e.g. the description chip:
    -- Embedded vs Hardcover). Fires once, on dismiss -- and the Open button
    -- routes through onClose, so the choice is saved before the book opens.
    if self._tabs and not self._source_close_fired then
        self._source_close_fired = true
        for _i, t in ipairs(self._tabs) do
            if t.sources and t.on_source_close and t._active_source then
                t.on_source_close(t._active_source)
            end
        end
    end
    -- Fire the optional return-to-caller callback exactly once, and never
    -- when Refresh is reopening the modal.
    if self.on_close and not self._on_close_fired and not self._suppress_close_cb then
        self._on_close_fired = true
        self.on_close()
    end
    self._suppress_close_cb = nil
    return true
end

-- Tapping outside the frame does NOT close the modal -- it's too easy to
-- dismiss accidentally by clipping the screen edge. Only the bottom "Close"
-- button and the title bar's X (close_callback) close it. Outside taps are
-- swallowed (return true) so they don't fall through to the home screen
-- underneath; taps inside fall through (return false) so the ScrollHtmlWidget
-- can still handle tap-to-scroll.
--
-- Before swallowing, check _tryPassthrough: a tap on bookshelf's own footer
-- corner buttons or an FM-registered system zone should fire that action
-- instead of doing nothing. Either way the tap is still consumed here (the
-- return value doesn't change) -- this only changes what an outside-frame
-- tap DOES, not whether it dismisses the popup.
function ReviewsModal:onTapClose(_arg, ges)
    if ges and ges.pos and self.frame and self.frame.dimen
            and not ges.pos:intersectWith(self.frame.dimen) then
        self:_tryPassthrough(ges)
        return true
    end
    return false
end

return ReviewsModal
