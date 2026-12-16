-- bookshelf_spine_widget.lua
-- One book's cover. Cover render path when book.cover_bb is present;
-- otherwise paper-tone fallback.
--
-- Both render paths produce a "card with shadow" composition: the actual
-- card occupies the bottom-left of the slot, and a darker rounded
-- rectangle is painted at top-right offset behind it, giving the
-- impression of light from below-left. The slot's outer (w × h)
-- footprint is preserved so adjacent shelf cells don't overlap.

local ffi             = require("ffi")
local BD              = require("ui/bidi")
local Blitbuffer      = require("ffi/blitbuffer")
local BookshelfSettings = require("lib/bookshelf_settings_store")
local ScaledCoverCache = require("lib/bookshelf_scaled_cover_cache")
-- The cheaper scaler for each cover (MuPDF or the Lua loop): bookshelf_scale.
local _scaleCover = require("lib/bookshelf_scale").cover
-- Nearest neighbour (Blitbuffer:scale's bytes) on the C blitter.
local _scaleNearest = require("lib/bookshelf_scale").nearest
-- A pause point for work run in steps (bookshelf_slice): before a decode.
local _sliceCheck = require("lib/bookshelf_slice").check
local HeroTier         = require("lib/bookshelf_hero_tier")
local BFont           = require("lib/bookshelf_fonts")
local FrameContainer  = require("ui/widget/container/framecontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local RightContainer  = require("ui/widget/container/rightcontainer")
local OverlapGroup    = require("ui/widget/overlapgroup")
local ImageWidget     = require("ui/widget/imagewidget")
local Widget          = require("ui/widget/widget")
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local Size            = require("ui/size")
local InputContainer  = require("ui/widget/container/inputcontainer")
local Device          = require("device")
local Screen          = Device.screen
local Space           = require("lib/bookshelf_space")
local CoverProgress   = require("lib/bookshelf_cover_progress")
local Marks = require("lib/bookshelf_cover_marks")
-- Image contrast's boost for a cover drawn without the cover cache (the
-- cache boosts in put()); once per buffer.
local function _boostCover(bb)
    local ok, ImageContrast = pcall(require, "lib/bookshelf_image_contrast")
    if ok and ImageContrast then ImageContrast.boostImage(bb) end
end
-- _derived(src, copy) -> copy, marked boosted when src was (a copy of a
-- boosted cover must be neither boosted again nor stored to disk as raw).
local function _derived(src, copy)
    local ok, ImageContrast = pcall(require, "lib/bookshelf_image_contrast")
    if ok and ImageContrast then ImageContrast.derive(src, copy) end
    return copy
end
local TextFit         = require("lib/bookshelf_text_fit")
local T               = require("ffi/util").template
local _               = require("lib/bookshelf_i18n").gettext

-- Blitbuffer's plain paintBorder flattens its color argument to luminance
-- via getColor8() before painting (paintRect's fast path always does this
-- internally), so a ColorRGB32 border on a color screen would go down as
-- its grey luminance. paintBorderRGB32 preserves true color instead --
-- same dispatch-by-type pattern as bookshelf_cover_progress.lua's
-- _paintBorder, applied here too so the card border can finally show a
-- real color, not just luminance.
local ColorRGB32_t = ffi.typeof("ColorRGB32")

-- The wallpaper module, or nil when it will not load. Declared here, above
-- every caller: Lua binds the upvalue that exists when a body is compiled,
-- and a helper put in below its first use reads nil at paint time.
local _wpm, _wpm_looked = nil, false
local function _wallpaperModule()
    -- Looked up once. RoundedCornerCard wraps every cover tile and asks on
    -- every paint; a pcall(require) per tile per frame was the cost.
    if not _wpm_looked then
        _wpm_looked = true
        local ok, W = pcall(require, "lib/bookshelf_wallpaper")
        _wpm = ok and W or nil
    end
    return _wpm
end
-- The flat page ground, when one is set and there is no picture. nil on a
-- plain paper shelf, which keeps every historical path.
local function _wallpaperGround()
    local W = _wallpaperModule()
    if not (W and W.ground) then return nil end
    local ok, g = pcall(W.ground)
    if not ok or type(g) == "nil" then return nil end
    return g
end

-- #217: bb:paintBorder's rounded-corner arc only takes its fast, invert-safe
-- Color8 path -- a ColorRGB32 border (any color screen, e.g. Android) falls
-- back to a Lua pixel loop that applies its own night-mode invert. On
-- Android that stacks with the single invert the whole frame gets at blit
-- time, landing back on the raw, un-inverted color (the white corners from
-- #217). Suppress that redundant invert for the duration of just this call
-- instead of flattening the color away -- paintRectRGB32's straight edges
-- already paint raw and rely solely on the end-of-frame invert on Android,
-- same as the plain Color8 path, so this only needs to cover the corner
-- arc's Lua fallback. Shared by RoundedCornerCard and ColorSafeFrame below
-- -- every place in this file that paints a rounded border in the user's
-- "Border color" setting needs the same treatment.
local function _paintColorSafeBorder(bb, x, y, w, h, border_size, color, radius, anti_alias)
    if not color or not border_size or border_size <= 0 then return end
    local is_rgb32 = ffi.istype(ColorRGB32_t, color)
    local Color = require("lib/bookshelf_color")
    local raw = is_rgb32 and Color.rawInvertBegin(bb)
    if is_rgb32 then
        bb:paintBorderRGB32(x, y, w, h, border_size, color, radius, anti_alias)
    else
        bb:paintBorder(x, y, w, h, border_size, color, radius, anti_alias)
    end
    Color.rawInvertEnd(bb, raw)
end

-- Thin FrameContainer subclass that routes its border paint through
-- _paintColorSafeBorder instead of calling bb:paintBorder directly.
-- Upstream FrameContainer:paintTo already dispatches correctly for its
-- *background* fill (paintRoundedRect vs paintRoundedRectRGB32), but never
-- does so for the border -- so any FrameContainer painting the shared
-- "Border color" setting on a color screen has the same #217 bug as
-- RoundedCornerCard did: the border shows as grayscale, and on Android
-- night mode a rounded one gets the white-corner artifact too. Deliberately
-- narrower than upstream paintTo: drops stripe/invert/dim/inner_bordersize
-- and the focus-border swap, since nothing in this file uses them on a
-- ColorSafeFrame; add them here first if a future call site needs one.
local ColorSafeFrame = FrameContainer:extend{}

function ColorSafeFrame:paintTo(bb, x, y)
    local my_size = self:getSize()
    if not self.dimen then
        self.dimen = Geom:new{ x = x, y = y, w = my_size.w, h = my_size.h }
    else
        self.dimen.x = x
        self.dimen.y = y
    end
    local container_width  = self.width or my_size.w
    local container_height = self.height or my_size.h

    local shift_x = 0
    if BD.mirroredUILayout() and self.allow_mirroring then
        shift_x = container_width - my_size.w
    end

    if self.background then
        local radius = (self.radius and self.bordersize) and self.radius + self.bordersize or self.radius
        CoverProgress.paintRoundedRect(bb, x, y, container_width, container_height,
                                       self.background, radius)
    end
    if self.bordersize > 0 then
        local anti_alias = G_reader_settings:nilOrTrue("anti_alias_ui")
        _paintColorSafeBorder(bb, x + self.margin, y + self.margin,
            container_width - self.margin * 2, container_height - self.margin * 2,
            self.bordersize, self.color, self.radius, anti_alias)
    end
    if self[1] then
        self[1]:paintTo(bb,
            x + self.margin + self.bordersize + self._padding_left + shift_x,
            y + self.margin + self.bordersize + self._padding_top)
    end
end

-- Lazy reference to bookshelf_book_repository for the lazy-cover-decode
-- path (Repo.getCoverBB). Lazy to keep the module load order flexible —
-- same pattern bookshelf_cover_progress uses for its own Repo lookup.
local _Repo
local function _getRepo()
    if not _Repo then _Repo = require("lib/bookshelf_book_repository") end
    return _Repo
end

-- Shadow geometry shared by both render paths.
-- Space, not scaleBySize: a drop shadow is depth, not text, and should not
-- grow with a DPI override (maintainer).
-- SELECTED_BORDER equals it (below), so the selection ring follows.
local SHADOW_OFFSET   = Space.px(4)                 -- shadow offset in dp
local CARD_RADIUS     = Space.px(4)                 -- rounded corner radius (shape: no DPI growth)
local CARD_BORDER     = Screen:scaleBySize(1)       -- 1dp border on the card

-- How see-through a faded book's cover is: the share of what is behind it
-- that shows (see lib/bookshelf_see_through). It was a white wash, which is
-- the same picture on a white page and a pale tint on anything else.
local ON_HOLD_FADE = CoverProgress.FADE_STRENGTH
local SeeThrough = require("lib/bookshelf_see_through")
-- Selected-state border thickness: matches SHADOW_OFFSET so the border's
-- outer perimeter sits exactly where the unselected-state drop shadow's
-- outer edge sits. The selected→unselected transition is then just a
-- color swap (black border → grey shadow) in the same pixel band, with
-- no change in the slot's outer footprint.
local SELECTED_BORDER = SHADOW_OFFSET
-- Drop-shadow grey, mode-aware. KOReader inverts the framebuffer at refresh
-- in night mode, so a fixed mid-grey (gray(0.5) = 0x80) inverts to ~0x7F and
-- reads as a bright halo against the dark night background. Beware gray()'s
-- direction: its arg is *darkness* (gray(level) = 0xFF - level*0xFF), so a
-- LOW level paints a near-white pixel. For a dark shadow ON SCREEN in night
-- mode we must paint near-white (low level) and let the inversion flip it to
-- dark: gray(0.15) = 0xD9 painted → 0x26 displayed. Day stays mid-grey (no
-- inversion). No user control — purely a function of the active mode.
local SHADOW_GRAY_DAY   = Blitbuffer.gray(0.5)
local SHADOW_GRAY_NIGHT = Blitbuffer.gray(0.15)
-- The card's drop shadow. User-settable since issue #199; the constants below
-- stay as the floor, so a resolver that has not loaded yet (or a colour that
-- fails to parse) paints exactly what it always did rather than nothing.
local function _shadowGray()
    local ok, colors = pcall(CoverProgress.resolvedColors)
    if ok and colors and colors.card_shadow then return colors.card_shadow end
    if require("lib/bookshelf_night_mode_sync").active() then
        return SHADOW_GRAY_NIGHT
    end
    return SHADOW_GRAY_DAY
end

-- The ring a selected / current-book cover sits on. Same fallback reasoning.
local function _selectionColor()
    local ok, colors = pcall(CoverProgress.resolvedColors)
    if ok and colors and colors.selection then return colors.selection end
    return Blitbuffer.COLOR_BLACK
end

-- Placeholder (no-image) cover backgrounds. In day these are near-white
-- paper tones; pure white collapses to pure BLACK under night-mode
-- framebuffer inversion, so the placeholder vanishes against the black
-- page. In night we paint a light grey (low gray() level) so the
-- inversion lands on a *slightly grey* card that stays distinct from the
-- background. Inner stays brighter than outer in both modes (preserving
-- the day relationship): inner ~0x28 / outer ~0x1E displayed in night.
local FALLBACK_OUTER_BG_DAY   = Blitbuffer.gray(0.08)
local FALLBACK_INNER_BG_DAY   = Blitbuffer.COLOR_WHITE
local FALLBACK_OUTER_BG_NIGHT = Blitbuffer.gray(0.12)
local FALLBACK_INNER_BG_NIGHT = Blitbuffer.gray(0.16)
local function _fallbackBgs()
    if require("lib/bookshelf_night_mode_sync").active() then
        return FALLBACK_OUTER_BG_NIGHT, FALLBACK_INNER_BG_NIGHT
    end
    return FALLBACK_OUTER_BG_DAY, FALLBACK_INNER_BG_DAY
end

-- Glyph sizing for the in-progress / finished badge on covers.
-- Scaled with cover width but floored so tiny columns don't render
-- a glyph too small to read. 80% of the original sizing so the glyph
-- doesn't crowd the title text in expanded (title-view) mode.
-- Returns the BASE (100%-scale) status-glyph height. Call sites wrap this
-- in _badgeSize() to apply the user's Cover badge size, and pin overhang to
-- the base via _baseGlyphRenderedH so growth goes inward (issue #92).
-- _markWidth(card_w, card_h, ref_h) -> the width a cover's marks are sized
-- from: a standard 2:3 cover's, whatever this cover's own shape, so the
-- marks are one size along a shelf (maintainer, PW5: a banner-wide cover's
-- grew; then, shorter than its neighbours, they shrank). ref_h: the height a
-- standard cover stands at here (a spine shelf's face-out passes it, its
-- cover being fitted to its own shape). Without it the cover's slot is the
-- standard shape (the covers grid, a list thumbnail): the wider of the
-- cover's width and two thirds of its height. Every mark sized from a
-- cover goes through it.
local MARK_ASPECT = 2 / 3
local function _markWidth(card_w, card_h, ref_h)
    if ref_h and ref_h > 0 then return math.floor(ref_h * MARK_ASPECT) end
    if card_h and card_h > 0 then return math.max(card_w, math.floor(card_h * MARK_ASPECT)) end
    return card_w
end

local function _glyphSize(mark_w)
    local px = math.max(Screen:scaleBySize(9), math.floor(mark_w * 0.132))
    return px
end

-- Vertical placement of the in-progress glyph relative to the card.
-- The glyph's top sits at (card_h - widget_h * GLYPH_TOP_LIFT_*),
-- where widget_h is the TextWidget's MEASURED height (accounts for
-- font ascent/descent + line-height overhead, ~1.3-1.4 × face size).
--   * < 1.0 -> glyph dangles below the card (1 - lift fraction of widget_h)
--   * = 1.0 -> glyph bottom touches card bottom
--   * > 1.0 -> glyph fully inside card, (lift-1) fraction above bottom
--
-- Both regular and expanded (3-row) modes share the same 0.50 lift:
-- the progress bar paints on top of the glyph, hiding the in-card
-- portion, so visibility relies entirely on the dangle. 50% of the
-- widget below card_h gives a recognisable bookmark shape (V-cut tip
-- + a slab of the rectangular body) at every DPI, in every mode.
local GLYPH_TOP_LIFT_REGULAR  = 0.50
local GLYPH_TOP_LIFT_EXPANDED = 0.50
local function _glyphTopLift(show_titles)
    if show_titles then return GLYPH_TOP_LIFT_EXPANDED end
    return GLYPH_TOP_LIFT_REGULAR
end

--- How far a status badge hangs below the COVER on a list thumbnail, as a
--- fraction of the badge's own height.
---
--- Not zero, and the first attempt at this was. Tucking the badges fully
--- inside read as wrong -- the overhang is what makes them look like marks
--- ON the book rather than part of its artwork -- and it also HID the
--- in-progress bookmark outright, because that glyph paints UNDER the cover
--- image (see _renderShadowedCard) and the grid only ever shows you the part
--- hanging past the edge.
---
--- Small, and clamped by the slack that actually exists: a list card is a
--- fixed box and its bottom edge lines up with the row divider, so the only
--- room to hang into is whatever the artwork left empty (nine pixels for a
--- 1.50 cover on a PW5, and NONE at all for one at the aspect cap, which
--- fills its card). Clamping rather than picking a pixel count is what keeps
--- a cap-filling cover from putting its badge on the divider.
local LIST_BADGE_DANGLE = 0.15

-- When the Cover badge size enlarges a bottom-anchored bookmark glyph,
-- this fraction of the EXTRA height extends the visible dangle downward;
-- the remainder grows inward (up, under the cover/progress bar). The
-- in-progress bookmark's in-cover portion is hidden by the progress bar,
-- so a pinned dangle (share = 0) would make the glyph appear to vanish
-- upward as it grows. 1.0 = full proportional dangle (overhangs as much
-- as a naively scaled glyph); 0.5 splits the difference — the dangle
-- visibly grows at half the overhang of full proportional (issue #92).
local GLYPH_DANGLE_GROWTH_SHARE = 0.5

-- Horizontal inset of the glyph from the card's left edge.
local function _glyphLeftInset()
    return Space.padding.small + Space.px(2)
end

-- Cover-badge font scale alias: delegates to CoverProgress.badgeSize so
-- the page-count badge, series-number badge, count badge, tickbox glyph
-- AND the status glyphs (in-progress bookmark, finished bookmark,
-- favourite heart/star) share one source of truth for the user's
-- cover_badge_font_scale setting (the "Cover badge size" dialog). Keep
-- the short local alias so the call sites below stay terse.
local _badgeSize = CoverProgress.badgeSize

-- Rendered (measured) height of a glyph at its UNSCALED base size. Status
-- glyphs anchor their overhang to this so enlarging the Cover badge size
-- grows them toward the cover centre rather than further off the edge
-- (issue #92): the off-cover dangle stays pinned to the 100%-scale
-- footprint while the inner edge extends inward. When the user scale is
-- 100% (glyph_h == base_h) the already-measured scaled height is reused;
-- otherwise a throwaway probe at the base size measures it.
local function _baseGlyphRenderedH(glyph_char, base_h, glyph_h, scaled_widget_h, face_name)
    if base_h == glyph_h then return scaled_widget_h end
    return CoverProgress.glyphRenderedH(glyph_char, base_h, face_name)
end

-- Memoized natural height of the page-count pill's reference text
-- ("p" + hair space + digit, smallinfofont bold). Rendered height
-- depends only on the face spec, so one probe per point size suffices;
-- the user's Cover badge size setting feeds into the size argument via
-- _badgeSize, which makes the key self-invalidating on scale changes.
local _page_pill_h_memo = {}
local function _pagePillRefH(size)
    local h = _page_pill_h_memo[size]
    if not h then
        local TextWidget = require("lib/bookshelf_colour_text")
        local ref_face, ref_bold = BFont:getFace("smallinfofont", size, { bold = true })
        local ref = TextWidget:new{
            -- Match the page-count pill's actual text (hair space
            -- between "p" and the digits) so any future width-aware
            -- measurement here stays in sync. Only the height is
            -- consumed today, but the parity guards against drift.
            text = "p\xe2\x80\x8a1",
            face = ref_face,
            bold = ref_bold,
        }
        h = ref:getSize().h
        ref:free()
        _page_pill_h_memo[size] = h
    end
    return h
end

-- Pixel thickness of the progress bar (rounded pill on top of cover).
-- Bookends-style rounded look needs more vertical room than a stripe.
local function _barHeight()
    return Screen:scaleBySize(8)
end

-- Padding between the bar's bottom edge and the card's inside-border.
-- Matches the horizontal side margin so the bar reads as evenly inset
-- from all three nearby cover edges (left, right, bottom).
local function _barBottomPadding()
    return Space.px(3)
end

-- Horizontal margin between the bar and the card sides (inset from the
-- card's inside-border so the rounded bar doesn't kiss the cover edges).
local function _barSideMargin()
    return Space.px(3)
end

-- _coverFillBB(bb, img_w, img_h) — produce the slot-sized (img_w × img_h)
-- cover bitmap for the cover_fill path. Portrait sources (the norm) are
-- stretched to the slot exactly as before -- a near-2:3 cover stretches
-- imperceptibly. But a SQUARE or LANDSCAPE source (w >= h, e.g. "The Complete
-- Peanuts") would be squashed into a thin portrait, so instead scale it to
-- FILL the slot height (aspect preserved) and centre-crop the horizontal
-- overflow. The grid stays uniform 2:3; off-aspect covers lose a little off
-- the left/right rather than distorting (issue 97).
local function _coverFillBB(bb, img_w, img_h)
    local sw, sh = bb:getWidth(), bb:getHeight()
    if sw < sh then
        return _scaleCover(bb, img_w, img_h)
    end
    local scaled_w = math.max(img_w, math.floor(sw * img_h / sh))
    local filled   = _scaleCover(bb, scaled_w, img_h)
    if scaled_w <= img_w then
        return filled
    end
    local out   = Blitbuffer.new(img_w, img_h, filled:getType())
    local x_off = math.floor((scaled_w - img_w) / 2)
    out:blitFrom(filled, 0, 0, x_off, 0, img_w, img_h)
    filled:free()
    return out
end

-- A simple Widget subclass that paints a rounded rectangle in a fixed grey.
-- Used as the shadow layer behind every cover. Has its own dimen so
-- OverlapGroup positioning containers can size it correctly.
-- The card's drop shadow. Its corners have to match the CARD's, not a
-- constant: the shadow sits directly under the card and offset down-right, so
-- a rounded shadow under a square cover pulls away at every corner and leaves
-- a light notch exactly where the two outlines should coincide. Defaults to
-- the rounded radius for callers that do not care.
local ShadowRect = Widget:extend{
    width  = nil,
    height = nil,
    radius = nil,
    -- The card's offset from this shadow (SHADOW_OFFSET). Over a picture the
    -- card, painted after, hides all of the shadow but an L-shaped margin
    -- this wide, so only that margin is blended. nil: the whole rect.
    exposed = nil,
}
function ShadowRect:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
end
-- _shadowShade() -> 0..1, how hard to darken what is behind the shadow.
--
-- Derived from the shadow COLOUR, so the reader's setting still means what it
-- meant: the figure is the darkness that colour would have shown on a plain
-- page. Night is read from the painted value's other side, because a night
-- shadow is painted LIGHT so it displays dark.
-- Resolved once and remembered: ShadowRect:paintTo runs for EVERY cover on
-- screen, on every paint, and both of these were being redone each time -- a
-- pcall + require and a palette walk per card, twenty-odd times a frame.
--
-- require() on a loaded module is only a table lookup, but the pcall wrapper
-- around it allocates a closure, and that is per cover per paint.
local _wp_mod, _wp_looked = nil, false
local function _wallpaperMod()
    if not _wp_looked then
        _wp_looked = true
        local ok, m = pcall(require, "lib/bookshelf_wallpaper")
        _wp_mod = ok and m or nil
    end
    return _wp_mod
end

-- Memoised on the settings generation and the mode, which is exactly what the
-- answer depends on -- the same two keys resolvedColors caches itself on.
local _shade_v, _shade_gen, _shade_night = nil, nil, nil
local function _shadowShade(night)
    local gen = BookshelfSettings.generation and BookshelfSettings.generation() or 0
    if _shade_v and _shade_gen == gen and _shade_night == night then
        return _shade_v
    end
    local ok, c = pcall(function() return _shadowGray():getColor8().a end)
    if not ok or type(c) ~= "number" then c = night and 0x26 or 0x80 end
    local displayed = night and (255 - c) or c
    _shade_v, _shade_gen, _shade_night = 1 - (displayed / 255), gen, night
    return _shade_v
end

function ShadowRect:paintTo(bb, x, y)
    local radius = self.radius or CARD_RADIUS
    -- Over a wallpaper the shadow DARKENS the picture instead of painting a
    -- colour on top of it.
    --
    -- A fixed grey is a shadow on white paper and a HIGHLIGHT over a dark
    -- wallpaper -- it is lighter than the thing it is supposed to be a shadow
    -- on. Blending toward black (toward white at night, which displays as
    -- black) is relative to whatever is behind, so it darkens anything.
    --
    -- KNOWN GAP: the rounded card's BR corner mask (below) still paints the
    -- shadow grey opaquely where it overlaps this. On a plain page the two
    -- agree; over a wallpaper that corner can read slightly flatter than the
    -- rest of the shadow. Converting it means blending inside the per-pixel
    -- corner loop -- see issue #93 for why that mask resolves its colour live.
    local Wallpaper = _wallpaperMod()
    if Wallpaper and Wallpaper.isShowing and Wallpaper.isShowing() then
        local night = Screen.night_mode and true or false
        local off = tonumber(self.exposed) or 0
        local ok
        if off > 0 and Wallpaper.shadeClipped then
            -- The margin the card leaves showing: a strip down the right, a
            -- strip along the bottom, and the squares behind the card's own
            -- rounded corners where the picture would otherwise show through
            -- unshaded. Disjoint by construction.
            local w, h, r = self.width, self.height, radius
            local clips = {
                { x = x + w - off,     y = y,             w = off, h = h - off },
                { x = x,               y = y + h - off,   w = w,   h = off },
                { x = x + w - off - r, y = y + h - off - r, w = r, h = r },
            }
            if r > off then
                clips[#clips + 1] = { x = x + w - off - r, y = y, w = r, h = r - off }
                clips[#clips + 1] = { x = x, y = y + h - off - r, w = r - off, h = r }
            end
            ok = Wallpaper.shadeClipped(bb, x, y, w, h, _shadowShade(night), night,
                                        radius, clips)
        else
            ok = Wallpaper.shade(bb, x, y, self.width, self.height,
                                 _shadowShade(night), night, radius)
        end
        if ok then
            return
        end
    end
    CoverProgress.paintRoundedRect(bb, x, y, self.width, self.height,
                                   _shadowGray(), radius)
end

-- Paints a shorter-than-box image top-anchored within a fixed
-- (width, height) footprint, background-filling the remainder first so
-- nothing painted earlier (the shadow, in practice) bleeds through. Used
-- by the folder/series stack cover path (SpineWidget.cover_align_top):
-- the footprint matches the card's own (unshrunk) interior, and the
-- filled remainder is always hidden under the folder cardboard as long as
-- min_cover_h holds (see bookshelf_folder_card.lua's cover_floor).
local TopAlignedCoverBox = Widget:extend{
    width  = nil,
    height = nil,
    image  = nil,    -- ImageWidget, sized (width, <= height)
}
function TopAlignedCoverBox:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
end
function TopAlignedCoverBox:paintTo(bb, x, y)
    bb:paintRect(x, y, self.width, self.height, Blitbuffer.COLOR_WHITE)
    self.image:paintTo(bb, x, y)
end
function TopAlignedCoverBox:free(...)
    if self.image and self.image.free then self.image:free(...) end
end

-- Solid rounded-rect "backdrop" used as the selected-state cue. Sits
-- BEHIND the cover in an OverlapGroup; paints a filled rounded black
-- rectangle that extends `thickness` pixels in every direction outside
-- the cover's bounds. The cover then paints on top with its normal
-- (untouched) rendering — image, rounded corners, thin border. The
-- visible "thick border ring" is whatever pixels of this backdrop
-- aren't overpainted by the cover, framed by the cover's own
-- consistently-rasterised rounded outer edge. Dual-rasterisation
-- artefacts (paintBorder's Bresenham inner arc vs the corner mask's
-- distance test) are avoided because the inner edge of the visible
-- ring is defined SOLELY by the cover's render path.
local BorderOverlay = Widget:extend{
    width     = nil,
    height    = nil,
    thickness = nil,
    radius    = 0,
    color     = nil,    -- defaults to COLOR_BLACK
    -- ring_only: the ring itself, not a fill for a card to cover: around
    -- something with no card (a bare shelf module), the fill showed.
    ring_only = nil,
}
function BorderOverlay:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
end
function BorderOverlay:paintTo(bb, x, y)
    local t = self.thickness
    if self.ring_only then
        -- Colour-safe, as the ring below: the selection colour is a pick.
        _paintColorSafeBorder(bb, x - t, y - t, self.width + 2 * t, self.height + 2 * t, t,
                       self.color or _selectionColor(), (self.radius or 0) + t)
        return
    end
    CoverProgress.paintRoundedRect(bb, x - t, y - t,
                        self.width + 2 * t, self.height + 2 * t,
                        self.color or _selectionColor(),
                        (self.radius or 0) + t)
end

-- A card that paints its inner widget (typically an ImageWidget for the
-- cover) and CLIPS the four corners to a rounded shape, then paints a
-- rounded border on top. KOReader's FrameContainer paints children as
-- rectangles with no clipping, so a cover image inside a rounded
-- FrameContainer would visibly jut past the rounded corners. This widget
-- masks the overflow with white pixels so the image visually conforms to
-- the rounded shape.
--
-- Algorithm: paint the inner widget, then for each of the four corner
-- squares (radius × radius), paint white pixels where they fall outside
-- the inscribed quarter-disc. Finally paint the rounded border on top so
-- the arc reads cleanly. Per-pixel cost is 4 × radius² operations per
-- card paint — negligible at the radii we use.
-- ── CornerKeep ───────────────────────────────────────────────────────────
-- What was behind a card's rounded corners, kept so the cut can put it back.
--
-- RoundedCornerCard paints the cover as a square and then cuts the corners by
-- painting over them, and what it painted was a GUESS at the background: the
-- wallpaper's pixels, else the page ground colour, else white. Inside the dark
-- top panel the right answer is the panel (a scrim over the page, not the
-- page); under a stack's front cover it is the pile's layer; on a dark theme
-- with a white background the guess came out as bright corners on both
-- (maintainer). Guessing is the wrong shape: the pixels that were there are
-- the answer, so they are copied out before the cover paints and copied back
-- for exactly the rows the cut removes. Right over a panel, a pile, the page
-- or a picture, and in the page-wipe's offscreen buffer, which already holds
-- its own page.
--
-- Four r x r squares in the target's own type; a corner is ~10px, so this is
-- a few hundred bytes and four small blits per cover.
local CornerKeep = {}
CornerKeep.__index = CornerKeep

-- take(bb, x, y, w, h, r) -> keep | nil (nothing to keep, or a target that
-- cannot be read from). x, y, w, h is the card's rect on bb, r its radius.
function CornerKeep.take(bb, x, y, w, h, r)
    if not (bb and bb.blitFrom and bb.getType) then return nil end
    if not (r and w and h) or r <= 0 or w < r or h < r then return nil end
    local ok, squares = pcall(function()
        local typ = bb:getType()
        local at  = { { x, y }, { x + w - r, y }, { x, y + h - r }, { x + w - r, y + h - r } }
        local sq  = {}
        for i = 1, 4 do
            local s = Blitbuffer.new(r, r, typ)
            s:blitFrom(require("lib/bookshelf_clip_bb").real(bb), 0, 0, at[i][1], at[i][2], r, r)
            sq[i] = { bb = s, x = at[i][1], y = at[i][2] }
        end
        return sq
    end)
    if not ok or type(squares) ~= "table" then return nil end
    return setmetatable({ squares = squares, r = r }, CornerKeep)
end

-- putRow(bb, cx, cy, cw) -> true when one kept square held the row and it was
-- painted back; false lets the caller fall back to its old guess.
function CornerKeep:putRow(bb, cx, cy, cw)
    if not cw or cw <= 0 then return false end
    local r = self.r
    for i = 1, 4 do
        local s = self.squares[i]
        if s and cx >= s.x and cx + cw <= s.x + r and cy >= s.y and cy < s.y + r then
            local ok = pcall(bb.blitFrom, bb, s.bb, cx, cy, cx - s.x, cy - s.y, cw, 1)
            return ok and true or false
        end
    end
    return false
end

function CornerKeep:free()
    for i = 1, 4 do
        local s = self.squares[i]
        if s and s.bb and s.bb.free then pcall(s.bb.free, s.bb) end
    end
    self.squares = {}
end

local RoundedCornerCard = Widget:extend{
    inner        = nil,                       -- widget to paint inside (image)
    width        = nil,
    height       = nil,
    radius       = 0,
    border_size  = 0,
    border_color = nil,                       -- defaults to COLOR_BLACK
    bg_color     = nil,                       -- page bg (default COLOR_WHITE)
    fade_by      = nil,                        -- 0..1 white-blend over the inner
                                               -- cover (on-hold de-emphasis); nil = none
    -- Shadow restoration: when the card sits over a drop-shadow, mask pixels
    -- in the card's corner overflow that fall inside the shadow's rounded
    -- shape need to be painted shadow-grey (not bg) so the shadow stays
    -- visible at the rounded corners. Set these to the enclosing shadow's
    -- offset (relative to this card's top-left) and color/radius.
    shadow_color    = nil,
    shadow_offset_x = 0,
    shadow_offset_y = 0,
    shadow_radius   = 0,
}

function RoundedCornerCard:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
end

function RoundedCornerCard:getSize() return self.dimen end

function RoundedCornerCard:free(...)
    if self.inner and self.inner.free then self.inner:free(...) end
end

-- Returns true if the card-local pixel (px, py) falls inside the enclosing
-- shadow's painted area (i.e., the shadow color was drawn there before the
-- card overpainted it). Used so the corner mask restores shadow grey
-- instead of stamping bg-white over visible shadow.
function RoundedCornerCard:_pixelInShadow(px, py)
    if not self.shadow_color then return false end
    local sox, soy = self.shadow_offset_x, self.shadow_offset_y
    local sw, sh   = self.width, self.height           -- shadow same size as card
    if px < sox or py < soy
       or px >= sox + sw or py >= soy + sh then
        return false
    end
    local sr = self.shadow_radius or 0
    if sr <= 0 then return true end
    local sx, sy   = px - sox, py - soy
    local cx, cy
    if sx < sr and sy < sr then
        cx, cy = sr, sr                                -- shadow TL corner area
    elseif sx >= sw - sr and sy < sr then
        cx, cy = sw - sr, sr                           -- shadow TR
    elseif sx < sr and sy >= sh - sr then
        cx, cy = sr, sh - sr                           -- shadow BL
    elseif sx >= sw - sr and sy >= sh - sr then
        cx, cy = sw - sr, sh - sr                      -- shadow BR
    end
    if not cx then return true end                     -- straight-edge area
    local ddx, ddy = sx - cx, sy - cy
    return ddx * ddx + ddy * ddy <= sr * sr
end

function RoundedCornerCard:paintTo(bb, x, y)
    -- Record the painted screen position so transient framebuffer effects
    -- (the opening-book squeeze in bookshelf_widget) can target the exact
    -- cover card rather than reconstructing layout geometry.
    self.dimen.x, self.dimen.y = x, y
    -- A faded cover is see-through: what is behind the whole card is copied
    -- now and mixed back over it at the end.
    local see = nil
    if self.fade_by and self.fade_by > 0 then
        see = SeeThrough.take(bb, x, y, self.width, self.height)
    end
    -- What is behind the corners, before the cover paints over it (see
    -- CornerKeep). An explicit bg_color -- the selection ring behind a
    -- selected cover -- is meant to show at the corner, so it still wins.
    local keep = nil
    if type(self.bg_color) == "nil" and self.radius and self.radius > 0 then
        keep = CornerKeep.take(bb, x, y, self.width, self.height, self.radius)
    end
    if self.inner then
        self.inner:paintTo(bb, x + self.border_size, y + self.border_size)
    end
    -- The old fade, a white wash over the cover image, kept for a target
    -- whose pixels could not be copied.
    if self.fade_by and self.fade_by > 0 and not see then
        local b  = self.border_size
        local iw = self.width  - 2 * b
        local ih = self.height - 2 * b
        if iw > 0 and ih > 0 then
            bb:lightenRect(x + b, y + b, iw, ih, self.fade_by)
        end
    end
    if self.radius and self.radius > 0 then
        local r       = self.radius
        local w, h    = self.width, self.height
        -- WHAT IS BEHIND THE CORNER, which for a long time could only be the
        -- page and so could only be white. Over a ground it is not: the four
        -- masked corners came out as white teeth on a dark shelf, and over a
        -- picture they punched holes in it (maintainer, on device).
        --
        -- `fill` tries the real thing first -- Wallpaper.restore puts the
        -- picture's own pixels back, and answers false when there is no image
        -- or the target is not the screen -- and otherwise paints a colour:
        -- the caller's bg_color if it set one (the selection ring matches its
        -- own backdrop), else the flat ground, else page white.
        --
        -- One call per corner ROW, not per pixel: the mask already emits a
        -- single strip per row, so this is ~4r calls per card and not 4r².
        local bg = self.bg_color
        if type(bg) == "nil" then bg = _wallpaperGround() end
        if type(bg) == "nil" then bg = Blitbuffer.COLOR_WHITE end
        local _wp = (type(self.bg_color) == "nil") and _wallpaperModule() or nil
        -- type(), never `== nil` or `or`, on anything that may hold a
        -- Blitbuffer colour: they are ffi cdata, and `a or b` on one is not
        -- the guard it looks like. paintRect indexes the colour it is handed,
        -- so a nil reaching it takes the whole shelf down mid-paint -- which
        -- is exactly what it did.
        local function fill(cx, cy, cw, colour)
            if not cw or cw <= 0 then return end
            local restorable = (type(colour) == "nil")
            -- The pixels that were there, when they were kept.
            if keep and restorable and keep:putRow(bb, cx, cy, cw) then return end
            if _wp and restorable and _wp.restore
                    and _wp.restore(bb, cx, cy, cw, 1) then
                return
            end
            local c = colour
            if type(c) == "nil" then c = bg end
            if type(c) == "nil" then c = Blitbuffer.COLOR_WHITE end
            require("lib/bookshelf_color").paintRect(bb, cx, cy, cw, 1, c)
        end
        local r_sq    = r * r
        -- Resolve the shadow grey LIVE here, not from self.shadow_color
        -- (captured at build time). ShadowRect:paintTo also calls _shadowGray()
        -- live, so the enclosing shadow repaints with the current day/night
        -- grey on every paint. The corner mask captured its colour once at
        -- build, so after a day<->night switch (which repaints the card
        -- without rebuilding it) the masked BR corner kept the OLD grey while
        -- the surrounding shadow had the new one -- the mismatched corner
        -- artifact in night mode (issue #93). self.shadow_color stays as the
        -- "is this card shadowed?" flag + geometry gate; only the painted
        -- value is now live.
        local shadow_paint = self.shadow_color and _shadowGray() or nil
        -- For each row dy in [0, r), the arc test is monotonic in dx — there's
        -- exactly one transition from "outside arc" (paint) to "inside arc"
        -- (skip). We binary-search-equivalent it with a forward scan and emit
        -- a single paintRect strip per corner-row instead of r per-pixel
        -- setPixel calls. Cost drops from 4·r² FFI calls to ~4·r.
        --
        -- TL/TR/BL corners are guaranteed to lie outside the enclosing
        -- shadow (their pixels have either px < shadow_offset_x or
        -- py < shadow_offset_y), so they paint pure bg. BR can intersect
        -- the shadow's painted area; it falls back to per-pixel.
        for dy = 0, r - 1 do
            -- Top half (dy small): arc center is at (r, r). cutoff_top is the
            -- smallest dx such that (dx-r)² + (dy-r)² ≤ r² — i.e. inside arc.
            -- Pixels [0, cutoff_top) are outside.
            local cutoff_top = 0
            local dy_top_sq = (dy - r) * (dy - r)
            while cutoff_top < r and (cutoff_top - r) * (cutoff_top - r) + dy_top_sq > r_sq do
                cutoff_top = cutoff_top + 1
            end
            if cutoff_top > 0 then
                fill(x, y + dy, cutoff_top)                  -- TL
                fill(x + w - cutoff_top, y + dy, cutoff_top)  -- TR
            end
            -- Bottom half (dy near h): arc center same, but our local dy
            -- iterator runs 0..r-1 while the actual row is h-r+dy. The arc
            -- test for BL at row (h-r+dy) is (dx-r)² + dy² > r².
            local cutoff_bot = 0
            local dy_bot_sq = dy * dy
            while cutoff_bot < r and (cutoff_bot - r) * (cutoff_bot - r) + dy_bot_sq > r_sq do
                cutoff_bot = cutoff_bot + 1
            end
            if cutoff_bot > 0 then
                fill(x, y + h - r + dy, cutoff_bot)          -- BL
                -- BR may overlap the enclosing shadow, so it isn't a flat
                -- bg strip. #217: bb:setPixel always applies its own
                -- night-mode invert, whereas bb:paintRect (on Android) stays
                -- on the fast path that skips per-pixel inversion and relies
                -- on a single invert of the whole frame at blit time -- a
                -- per-pixel setPixel loop here double-inverts on Android,
                -- landing back on the raw, un-inverted color. Run-length
                -- encode the shadow/bg boundary instead and paint each run
                -- with paintRect so this corner gets the same single-invert
                -- treatment as the other three.
                if self.shadow_color then
                    local py = h - r + dy
                    local run_start, run_in_shadow
                    for dx = 0, cutoff_bot - 1 do
                        local px = w - cutoff_bot + dx
                        local in_shadow = self:_pixelInShadow(px, py)
                        if run_start == nil then
                            run_start, run_in_shadow = dx, in_shadow
                        elseif in_shadow ~= run_in_shadow then
                            fill(x + w - cutoff_bot + run_start, y + py,
                                 dx - run_start,
                                 run_in_shadow and shadow_paint or nil)
                            run_start, run_in_shadow = dx, in_shadow
                        end
                    end
                    if run_start then
                        fill(x + w - cutoff_bot + run_start, y + py,
                             cutoff_bot - run_start,
                             run_in_shadow and shadow_paint or nil)
                    end
                else
                    fill(x + w - cutoff_bot, y + h - r + dy, cutoff_bot)   -- BR
                end
            end
        end
    end
    if keep then keep:free() end
    if self.border_size and self.border_size > 0 then
        -- Honour the user's "Border color" setting when the SpineWidget
        -- doesn't set border_color explicitly. resolvedColors().border
        -- defaults to black + adapts to night mode + color panels per
        -- the day/night color split.
        local border_color = self.border_color
        if not border_color then
            local ok_cp, c = pcall(CoverProgress.resolvedColors)
            if ok_cp and c then border_color = c.border end
        end
        border_color = border_color or Blitbuffer.COLOR_BLACK
        _paintColorSafeBorder(bb, x, y, self.width, self.height,
                              self.border_size, border_color, self.radius, true)
    end
    -- Last, so the corners and the frame fade with the picture.
    if see then SeeThrough.put(see, bb, self.fade_by) end
end

-- _renderCornerFlag helper widget: paints the top-left bulk-select
-- corner flag (black isoceles triangle) with a concentric badge
-- (white ring, black dot). Returns a widget the caller can append to
-- the SpineWidget's overlap group.
--
-- Geometry: the triangle's legs are min(scaleBySize(28), 0.18*card_w)
-- so the flag scales sanely on PW5 grid covers (~110px wide → ~20px
-- leg) and never dominates a small thumbnail.
local CornerFlag = Widget:extend{
    width  = nil,   -- card width
    height = nil,   -- card height
    -- Extra room between the circle and the card's top/left edges. The cover
    -- grid needs none (its frame around the cover keeps the circle off the
    -- edge); a face-out on the spine shelf has no frame, so it asks for some.
    inset  = 0,
}

function CornerFlag:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function CornerFlag:paintTo(bb, x, y)
    -- Flag scaled so the black "glass corner" reads from across the room
    -- on e-ink. Cap raised to 64dp; the 0.28 ratio scales down sanely on
    -- small thumbnails.
    local inset = self.inset or 0
    local leg = math.min(Screen:scaleBySize(64), math.floor(self.width * 0.28)) + inset
    -- Fill the triangle by rasterising one horizontal line per row,
    -- shrinking the line width as we move down. Row i (0..leg-1) fills
    -- pixels from x..x+(leg-1-i) at y+i.
    for i = 0, leg - 1 do
        bb:paintRect(x, y + i, leg - i, 1, Blitbuffer.COLOR_BLACK)
    end
    -- Badge: concentric white outer / black inner discs along the
    -- right-angle bisector (y=x). r_max is the largest disc that fits
    -- exactly inscribed in the triangle (tangent to all three sides
    -- with a 1px margin):
    --   r_max = (leg - 2) / (2 + sqrt(2))
    -- We render at ~80% of r_max so there's a visible black "glass
    -- corner" between the white ring and the triangle's edges.
    --
    -- Center positioned so the white ring has a 1px margin from the
    -- cover's left/top edges — closer to the corner than the geometric
    -- incentre (which sits too far inside the triangle visually) but
    -- not so close that the circle bleeds out into the cover's frame.
    local r_max = math.max(2, math.floor((leg - 2 - inset) / 3.41421))
    local r_out = math.max(2, math.floor(r_max * 0.80))
    local cx    = x + inset + r_out + 1
    local cy    = y + inset + r_out + 1
    local r_in  = math.max(1, math.floor(r_out * 0.5))
    bb:paintCircle(cx, cy, r_out, Blitbuffer.COLOR_WHITE)
    bb:paintCircle(cx, cy, r_in,  Blitbuffer.COLOR_BLACK)
end

local SpineWidget = InputContainer:extend{
    -- flat_card: draw the placeholder as a BUTTON rather than a book - no
    -- inner frame, no drop shadow. Used by the Text group style, whose tile is
    -- a label you press, not a cover you look at; the double frame and shadow
    -- are what make the standard placeholder read as a book, and on a folder
    -- tile they say the wrong thing.
    flat_card = false,
    -- force_shadow: keep the card's shadow AND its reservation even when the
    -- reader has turned drop shadows off globally. Set by the stack folder
    -- styles (#362): inside a pile the grey is not a shadow cast on the page,
    -- it is what separates the front book from the ones behind it, and without
    -- it the tile reads as a stack of blank sheets with a chipped corner.
    force_shadow = false,
    book        = nil,
    width       = nil,
    height      = nil,
    on_tap      = nil,
    on_hold     = nil,
    -- Fired on a genuine double_tap gesture (only emitted when the user has
    -- KOReader's global double tap enabled). Routed straight to opening the
    -- book: a double tap is an unambiguous "open this" intent, independent of
    -- the "Open with a double tap" / single-tap-previews settings. Without
    -- this the double_tap matched no zone, was dropped, and (once a book was
    -- live beneath the shelf) leaked to the parked reader as a 10-page skip
    -- (issue #271).
    on_double_tap = nil,
    -- When true, the card paints WITHOUT its drop shadow and gains a
    -- thick black border at the cover perimeter. The cover image's
    -- pixel position and size are identical to the unselected state —
    -- only the perimeter pixels change — so the e-ink controller
    -- doesn't redraw the cover bitmap on (de)selection. Set by
    -- ShelfRow when the spine's filepath matches the BookshelfWidget's
    -- preview filepath.
    is_selected = false,
    -- When true, the card additionally paints a black diagonal
    -- corner flag in the top-left with a concentric white/black
    -- target badge. The flag distinguishes "this is in the bulk
    -- selection" from "this is the currently-open document" --
    -- both share the thick black border via is_selected, but only
    -- bulk-selected carries the flag. See spec §2.
    is_bulk_selected = false,
    -- Cover rendering mode. Mutually exclusive:
    --   cover_fill   = true (default)  → stretch to fill (object-fit: fill)
    --   cover_native = true            → render bb at its native size,
    --                                   center in the slot (no scaling).
    --                                   Used as a safety fallback when bb
    --                                   is smaller than the slot — keeps
    --                                   us out of the upscale path that
    --                                   corrupts on Kindle.
    --   neither                        → aspect-preserving fit
    --                                   (object-fit: contain, scale_factor=0)
    cover_fill   = true,
    cover_native = false,
    -- Optional bb override. When set, takes precedence over book.cover_bb.
    -- Lifetime defaults to caller-owned: the bb is reused across renders
    -- and must NOT be freed by ImageWidget. When the caller owns a one-shot
    -- copy (e.g. series_stack making per-layer copies for a single-book
    -- series), it sets cover_bb_disposable=true so ImageWidget can free
    -- the copy via scaleBlitBuffer / on widget free — without this flag
    -- the copies leak across chip rebuilds.
    cover_bb            = nil,
    cover_bb_disposable = false,
    -- Folder/series stack cover mode: the card's own footprint (shadow,
    -- border, rounded corners) stays whatever width/height the caller
    -- passed in -- it does NOT shrink to the book's aspect. Only the cover
    -- IMAGE inside renders at its own aspect (capped, floored at
    -- min_cover_h), top-anchored, with the remainder left as page
    -- background. This is what lets the card's shadow/corners keep lining
    -- up with the folder cardboard's own (unchanged) geometry -- shrinking
    -- the whole card was tried first and broke that alignment (the shadow
    -- stopped short of the folder, and the card's own rounded corner
    -- showed a shadow wedge past the folder's sharp one).
    cover_align_top = false,
    -- min_cover_h: widget-local floor (same coordinate space as
    -- self.height) the cover image must reach, so the "peeking above the
    -- folder" zone never shows more blank background than the cardboard
    -- already covers. See bookshelf_folder_card.lua's cover_floor.
    min_cover_h = nil,
    -- Cover-level progress indicators (top-edge bar + bottom-left
    -- bookmark glyph) are a grid-cell affordance only. Hero card,
    -- folder stacks, and series stacks reuse SpineWidget for the
    -- underlying cover but should NOT show indicators -- they'd
    -- appear above/around overlay graphics. Opt-in from ShelfRow.
    show_progress       = false,
    -- The list view's thumbnails want the READ-STATUS cues -- pause badge,
    -- recessed fade, completed bookmark / tickbox -- without the rest of the
    -- grid's chrome (issue #365). Splitting them off rather than reusing
    -- show_progress is the whole point: that flag is one switch over five
    -- things, and the top-edge bar, the page-count pill, the series-number
    -- pill and the OPDS downloaded mark are all unreadable at the ~30x45 a
    -- list row gives a cover -- and the row's own token lines already say
    -- what the bar and the page count would. show_progress implies this.
    show_status         = false,
    -- With show_status: the caller leaves room below the cover for the
    -- overhang (Recently read pads for it), so the bookmarks keep their full
    -- dangle instead of the list rows' lift (_listBadgeClearance).
    room_below          = false,
    -- ShelfRow's expanded mode renders book titles BELOW each cover.
    -- The bookmark glyph at the bottom-left would clash with the title
    -- if it dangled; lift it fully inside the cover when titles are
    -- visible. Regular grid: glyph can dangle for character.
    show_titles         = false,
    -- Drop the two CORNER PILLS -- the "#N" series number and the "<n>p"
    -- page count -- while keeping everything else the cover shows. The
    -- spine shelf's face-out books are the caller: a face-out stands in a
    -- row of spines that already carry their series number on the foot and
    -- state their length by how wide they are, so the pills repeat what the
    -- shelf says and break the skeuomorphism the same way the favourite
    -- heart did (user ruling, and the same one that gave us
    -- suppress_favorite_badge).
    --
    -- Deliberately NOT show_progress=false: that switch also takes the
    -- top-edge progress bar and the read-status glyphs, which a face-out
    -- does want -- it is the only cover on the shelf big enough to read
    -- them.
    suppress_number_badges = false,
    -- "spines" on a spine shelf's face-out cover: its marks follow the "Show
    -- on spine shelves" switches (lib/bookshelf_cover_marks, issue 597). nil
    -- everywhere else, which is covers. With it set the page pill is that
    -- switch's to decide, and suppress_number_badges only holds the series
    -- pill back.
    marks_surface = nil,
    -- "spines" when the series pill on this face-out follows the spine shelf
    -- switch (the reader asked for it there, issue 653); nil reads covers.
    series_num_surface = nil,
    -- True when this cover renders inside a single-series view (drilled
    -- into a series stack OR a chip whose source.kind = "single_series").
    -- Consumed by _showSeriesNum's "in_series" three-state choice so the
    -- "#N" badge can be scoped to series folders. ShelfRow passes the
    -- flag through from BookshelfWidget's row_opts.
    in_series           = false,
    -- Draft regrid: when true, cover rendering NEVER decodes a fresh cover (the
    -- slow BIM read). Grid/hero covers reuse any ScaledCoverCache bb rescaled to
    -- the slot (possibly soft), else a placeholder; align-top (folder/series)
    -- covers reuse an in-hand cover_bb or placeholder. Full-quality decode
    -- happens on the settle rebuild. Usually inherited from the module draft
    -- flag (see below) rather than set per-instance.
    draft               = nil,
    -- Ask for the no-cover placeholder WITHOUT its title/author text: just the
    -- card. Opt-in from callers that draw this widget as a thumbnail and carry
    -- the book's name themselves -- list view's cover column is the one today
    -- (bookshelf_list_row.lua). The caller knows its own intent, so it says so
    -- rather than leaving _renderFallback to infer "too small for text" from a
    -- size, which is a judgement about the caller the renderer can only get
    -- wrong: the grid's own smallest coverless tile (6 columns, stack folder
    -- style) needs its label MORE than a roomy one, not less.
    bare_placeholder    = false,
    -- Draw the cover FLAT: square corners, no drop shadow, and -- the part
    -- that is easy to miss -- no shadow reservation in the layout either.
    -- _cardDimensions normally hands the card (width - SHADOW_OFFSET,
    -- height - SHADOW_OFFSET) so the shadow has an L of pixels to paint into,
    -- which means "remove the shadow" and "give the cover those pixels back"
    -- are the same request. A flat thumbnail fills the box it was given.
    --
    -- Opt-in for the same reason bare_placeholder is: intent belongs to the
    -- caller. List view's cover column is a spreadsheet cell -- a table has no
    -- room for chrome and nothing in it is meant to look raised off the page --
    -- while the grid and the hero are card surfaces whose shadow and radius are
    -- the whole look. Inferring flatness from a size instead would be the
    -- renderer guessing at the caller, which cost the grid its coverless folder
    -- labels the last time it was tried (see bare_placeholder).
    --
    -- Distinct from flat_card, which is the Text folder style's "this tile is a
    -- BUTTON, not a book": that one restyles the no-cover placeholder (drops
    -- the ornate inner frame, flattens the two fills together) and keeps the
    -- shadow's reserved pixels precisely so the tile stays aligned with the
    -- folder cardboard drawn around it. Opposite requirement, so a separate
    -- flag rather than one overloaded one.
    flat_thumb          = false,
}

-- Module-level draft flag: BookshelfWidget:_rebuild{draft=true} raises it for
-- the (synchronous) duration of a draft rebuild, so every grid/hero SpineWidget
-- built in that window captures draft=true in :init -- no need to thread the
-- flag through ShelfRow / HeroCard. Deferred builders (in-place page swap,
-- book-menu preview) run outside that window and correctly see false.
local _draft_mode = false

-- Draft quality tally, reset whenever draft mode is raised.
--
-- A draft render has three outcomes: a placeholder (no cached bitmap), a Lua
-- nearest-neighbour upscale (visibly soft), or -- when the cached bitmap is
-- already at least the slot size -- an ImageWidget built with byte-identical
-- arguments to the normal cache-first path, which is not a downgrade at all.
-- When EVERY cover took that third route the settle rebuild would repaint
-- identical pixels, so it can be skipped along with its full-screen refresh.
--
-- Counted as "full out of total" rather than as a downgrade blacklist, so any
-- render path added later is missing from _draft_full and therefore counts as
-- a downgrade. The safe direction is to run the settle unnecessarily.
local _draft_total, _draft_full = 0, 0
function SpineWidget.setDraftMode(on)
    _draft_mode = on and true or false
    if _draft_mode then _draft_total, _draft_full = 0, 0 end
end

--- Did the draft just rendered come out pixel-identical to a full rebuild?
--- False when nothing was drafted, so a caller can never mistake "no covers
--- involved" for "nothing to upgrade".
function SpineWidget.draftWasLossless()
    return _draft_total > 0 and _draft_full == _draft_total
end

-- Gate the "#N" series-number badge. Three-state setting:
--   "always" / true / nil  -> show on every cover with a series_num
--   "in_series"            -> only when caller is inside a single series
--                             (drilled into a series stack, or a chip
--                             with source.kind = "single_series"). Other
--                             shelf views suppress the badge because the
--                             surrounding books are mixed and the number
--                             reads as noise.
--   "never" / false        -> suppress everywhere
-- Unset reads as "always" (the original boolean-true behaviour); fresh
-- installs are seeded with "in_series" (BFont.maybeSeedFreshInstall).
-- surface: "spines" for a face-out beside spines whose reader asked for the
-- pill there (issue 653); nil, covers, everywhere else.
local function _showSeriesNum(in_series, surface)
    if not Marks.shown("series_num", surface or "covers") then return false end
    local v = BookshelfSettings.read("show_series_num")
    if v == nil or v == true or v == "always" then return true end
    if v == "in_series"                       then return in_series == true end
    return false
end

-- Downscaled copies of cached covers, for slots smaller than the cached
-- bitmap: a list row's thumbnail, a small cover grid. ImageWidget redid that
-- MuPDF scale every time a page was built -- 11-14% of a list or genre page
-- turn on a PW5 (measured with jit.p) -- for the same book at the same size.
-- The copy is exactly what ImageWidget would make (the same scaleBlitBuffer
-- to the same width and height), so nothing changes on screen.
--
-- Kept as sized entries of the cover cache (getSized), by book and size:
-- dropped with the book's cover (drop) or a change of Image contrast
-- (dropMemory), counted against its budget, and found BEFORE the cover they
-- are made from (see the cache-first block of _renderCover). Kept 96 at
-- most and valid only while their exact source bitmap stayed cached, a
-- Decades list page's ~90 were made again on nearly every visit, pulling
-- each source cover in from disk and pushing other shelves' covers out
-- (0.7 s of a 1.4 s shelf switch on a PW5).
-- _sameShape(bb, w, h) -> whether a cached copy can stand in for a w x h
-- slot: its shape (h/w) within SAME_SHAPE_TOL of the slot's. The cover cache
-- keeps one copy per book, made for whichever slot asked first, and a fill
-- copy is cropped or stretched to that slot's shape: a cover-grid cell's
-- copy of a landscape strip collection is a portrait crop of it. Reused for
-- a slot of another shape (a spine shelf's face-out of that book) it was
-- stretched across. The tolerance keeps ordinary covers sharing as before:
-- a face-out box follows its own cover's shape, 1.46 beside 1.50.
local SAME_SHAPE_TOL = 0.04
local function _sameShape(bb, w, h)
    local bw, bh = bb:getWidth(), bb:getHeight()
    if not (bw and bh and bw > 0 and w > 0 and h > 0) then return false end
    local a, b = bh / bw, h / w
    return math.abs(a - b) <= SAME_SHAPE_TOL * b
end
SpineWidget._sameShape = _sameShape

local function _thumbFor(fp, src, w, h)
    local kept = ScaledCoverCache:getSized(fp, w, h)
    if kept then return kept end
    local ok, scaled = pcall(function()
        return require("ui/renderimage"):scaleBlitBuffer(src, w, h, false)
    end)
    if not (ok and scaled) then return nil end
    -- Marked as boosted when the source was, or put() would boost it again.
    return ScaledCoverCache:putSized(fp, w, h, _derived(src, scaled))
end
SpineWidget._thumbFor = _thumbFor

-- A face-out's cover slot is its card less this border (the warm-up sizes by it).
SpineWidget.CARD_BORDER = CARD_BORDER

-- SpineWidget.externalCover(path, img_w, img_h, cover_fill) -> bb, fit, cached
-- A cover from an image file (Hardcover's, or one the reader picked) for a
-- slot of img_w x img_h. bb: what to paint, owned by the cache when it could
-- be keyed; fit: true when it is not the slot's own size and has to be fitted
-- (painted through width/height); cached: it came from the cache. nil when
-- nothing could be loaded. The tile (_renderCover) and the warm-up of the
-- covers ahead (warmFaceOut) both load through here, so a warmed one is the
-- one the tile takes.
--
-- Cached keyed on the SOURCE FILE's identity rather than the book's path.
-- Without this the image was decoded from disk on every single render:
-- measured on a PW5, the hero cover of a book with a picked cover cost 361ms
-- of a 496ms hero build, paid again on every rebuild, chip switch and book
-- close. Why path+mtime+size instead of the book's filepath, which is what the
-- rest of the cache is keyed on: an external cover can be REPLACED at any time
-- (the cover picker, a Hardcover download), and nothing drops the cover cache
-- when that happens. Keying on the file's identity means a replacement simply
-- misses, instead of every writer having to remember to invalidate and one
-- that forgets showing the old cover forever now that the cache is on disk.
-- Costs one stat against a full decode.
function SpineWidget.externalCover(path, img_w, img_h, cover_fill)
    local ck = SpineWidget.externalCoverKey(path)
    -- Same contract as the embedded cache-first path: usable only when the
    -- cached bb covers the slot in both axes, and painted through
    -- width/height so ImageWidget downscales (Kindle-safe direction).
    if ck then
        local cached = ScaledCoverCache:get(ck)
        if cached
                and cached:getWidth()  >= img_w
                and cached:getHeight() >= img_h then
            return cached, true, true
        end
    end
    local ok_img, ImageSource = pcall(require, "lib/bookshelf_image_source")
    local external_bb
    if ok_img then
        -- How big the file actually is, read from its header rather than
        -- from a decode (ImageSource.probeSize). When it holds fewer
        -- pixels than the slot wants, asking the renderer for slot-sized
        -- output is an UPSCALE through MuPDF -- the direction that
        -- corrupts on Kindle, which is why the embedded-cover path
        -- uses bb:scale instead -- and it invents no detail either way.
        -- Load it at its own size and grow it the safe way.
        local nat_w, nat_h = ImageSource.probeSize(path)
        if nat_w and nat_h and (nat_w < img_w or nat_h < img_h) then
            local native = ImageSource.loadImageNative(path)
            if native then
                -- Owned by ImageSource's cache: copy it, never free it.
                local ok_g, grown = pcall(function()
                    if cover_fill then
                        return _coverFillBB(native, img_w, img_h)
                    end
                    local sw, sh = native:getWidth(), native:getHeight()
                    local f = math.min(img_w / sw, img_h / sh)
                    return _scaleNearest(native, math.max(1, math.floor(sw * f)),
                                         math.max(1, math.floor(sh * f)))
                end)
                if ok_g then external_bb = grown end
            end
        end
        -- The file is big enough (or the header could not be read): the
        -- renderer downscales, which is the safe direction.
        if not external_bb then
            external_bb = ImageSource.loadImage(path, img_w, img_h)
        end
    end
    if not external_bb then return nil end
    local paint_bb = external_bb
    -- put() boosts after writing the raw disk copy; with no key to
    -- cache under, boost it here.
    if ck then
        paint_bb = ScaledCoverCache:put(ck, external_bb)
    else
        _boostCover(external_bb)
    end
    return paint_bb, paint_bb ~= external_bb, false
end

-- SpineWidget.warmFaceOut(job) -> "already" | "decoded" | "failed".
-- A Spines shelf's background warm-up (BookshelfWidget:_spineFaceOutJobs):
-- the face-out tile's cover, made ahead at the size it draws at and by the
-- same rules (_renderCover), so the turn finds it kept. "already" when the
-- tile would take what the cache holds; otherwise one decode, filled to the
-- slot and kept (and so written to disk: paid once per book, not per visit).
-- job: { fp, w, h, ext }: the book, its cover slot (px, inside the card's
-- border) and its own cover image if it has one, which is what the tile shows.
function SpineWidget.warmFaceOut(job)
    local fp, w, h = job.fp, job.w, job.h
    if job.ext then
        local bb, _fit, cached = SpineWidget.externalCover(job.ext, w, h, true)
        if bb then return cached and "already" or "decoded" end
        -- Nothing loaded from it (gone, unreadable): the tile falls through
        -- to the book's own cover, so that is the one to warm.
    end
    if ScaledCoverCache:getSized(fp, w, h) then return "already" end
    local cached = ScaledCoverCache:get(fp)
    if cached and _sameShape(cached, w, h)
            and cached:getWidth() >= w and cached:getHeight() >= h then
        return "already"
    end
    local bb = _getRepo().getCoverBB(fp)
    if not bb then return "failed" end
    local scaled = _derived(bb, _coverFillBB(bb, w, h))
    bb:free()
    local effective = ScaledCoverCache:put(fp, scaled)
    if effective ~= scaled then
        -- put() kept a larger copy it holds: this one is kept on its own
        -- if that copy is another shape, else it is not needed.
        if _sameShape(effective, w, h) then scaled:free()
        else ScaledCoverCache:putSized(fp, w, h, scaled) end
    end
    return "decoded"
end

function SpineWidget:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    if self.draft == nil then self.draft = _draft_mode end
    -- Render-cover conditions:
    --   * book.has_cover (BIM says a cover exists)
    --   * AND either we already hold a bb (eager path: self.cover_bb
    --     override, or book.cover_bb populated by buildBookMeta with the
    --     default want_cover=true) OR we have a filepath to drive the
    --     lazy path (ScaledCoverCache hit or Repo.getCoverBB on miss).
    --   * OR book.cover_image_path is a cached external enrichment cover
    --     (currently Hardcover) for a book whose EPUB has no embedded cover.
    local effective_bb = self.cover_bb or (self.book and self.book.cover_bb)
    local can_lazy     = self.book and self.book.filepath
    local external_cover = self.book and self.book.cover_image_path
    if self.book
            and ((self.book.has_cover and (effective_bb or can_lazy)) or external_cover) then
        self[1] = self:_renderCover(effective_bb)
    else
        -- Placeholder card (no cover). Flagged so callers can suppress a
        -- redundant title/author label below it -- the fallback already shows
        -- both, larger and centred, on the card itself.
        self[1] = self:_renderFallback()
        -- A patch's placeholder carries no title, so its label stays.
        self.is_fallback = not self._custom_placeholder
    end
    self.ges_events = {
        Tap  = { GestureRange:new{ ges = "tap",  range = self.dimen } },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
        -- Inert unless the user enabled KOReader's global double tap; the
        -- handler no-ops when on_double_tap wasn't wired (#271).
        DoubleTap = { GestureRange:new{ ges = "double_tap", range = self.dimen } },
    }
end

-- Wraps an inner card widget in a "card with shadow" composition. The inner
-- widget paints at the slot's top-left (0,0); a ShadowRect of the same size
-- is wrapped in a FrameContainer with top+left padding equal to
-- SHADOW_OFFSET so it ends up at (offset, offset). The cover then paints on
-- top, leaving the shadow visible as an L-shape on the right and bottom edges.
--
-- Why this approach instead of nested Top/Bottom/Left/RightContainer:
--   * BottomContainer aligns its child to the bottom only when the child's
--     getSize().h < dimen.h. We had been wrapping a full-slot RightContainer
--     inside it, so the bottom-shift collapsed to zero — only horizontal
--     offset was visible.
--   * FrameContainer's padding directly shifts the inner widget's paint
--     position by exactly the padding amount — straightforward, no centering
--     surprises.
-- What read-status chrome this surface is entitled to.
--
--   show_progress -- the full grid treatment (bar, page-count pill, badges,
--                    fade). The series-number pill and the OPDS downloaded
--                    mark have their own show_progress gates elsewhere.
--   show_status   -- badges and fade only (list-view thumbnails, #365).
--   neither       -- the hero card, folder stacks and series stacks, which
--                    paint their own overlays and must stay clean.
--
-- decide() is asked once and the unwanted fields are zeroed, rather than
-- calling it twice with different arguments: it is the single source of
-- truth for how a status maps to chrome, and a second entry point would be
-- a second place for the on-hold cue rules (issue #121) to drift.
-- How far a list badge is pulled UP from where the grid would put it, so its
-- bottom edge clears the row.
--
-- The grid hangs its badges off the card and lets them overhang: the card has
-- room below it and the overhang is what makes a badge read as a mark ON the
-- book. A list card's bottom edge is the row's, so the same placement puts the
-- badge's last pixels on the divider -- on a PW5 the completed tickbox lost
-- its entire bottom border that way, which is what issue #365's follow-up
-- reported.
--
-- Taken off the BADGE'S OWN HEIGHT rather than off the cover. The obvious fix
-- is to anchor to where the artwork ends instead of where the card does, and
-- it does not work: the only cheap source for that is bookAspect's
-- cover_sizetag, which disagrees with what the renderer actually draws.
-- Measured on a PW5, Katabasis reports ~1.38 and renders at ~1.50, so an
-- artwork-derived anchor put the badge 19px too high and it stopped hanging
-- below the cover at all. The badge's height is a number we already have and
-- can trust, it scales with the Cover badge size dialog and with DPI, and the
-- overhang survives.
--
-- Deliberately SMALL. The grid's placement was very nearly right already --
-- the badge hung a few pixels past the cover and only its last row or two
-- were lost -- so this takes back just enough for the bottom border and its
-- halo, and leaves the rest of the overhang alone. Floored at 3px so it never
-- rounds down to less than the border plus halo it exists to rescue.
local LIST_BADGE_CLEARANCE = 0.12
function SpineWidget:_listBadgeClearance(badge_h)
    return math.max(3, math.floor((badge_h or 0) * LIST_BADGE_CLEARANCE + 0.5))
end

function SpineWidget:_statusIndicators()
    if not (self.show_progress or self.show_status) then
        return { bar = false, bar_pct = 0, glyph = nil }
    end
    local ind = CoverProgress.decide(self.book, self.marks_surface)
    if self.show_progress then
        -- The page-count pill is a NUMBER BADGE, so it leaves with the series
        -- one; the bar and the glyphs stay. Decided here rather than at the
        -- paint site so every "which surface shows which chrome" rule lives
        -- in one function -- which is also the only way the split is
        -- testable (see tests/_test_spine_status_gate.lua).
        if self.suppress_number_badges and ind.page_count
                and not self.marks_surface then
            local copy = {}
            for k, v in pairs(ind) do copy[k] = v end
            copy.page_count = false
            return copy
        end
        return ind
    end
    return {
        bar          = false,
        bar_pct      = 0,
        glyph        = ind.glyph,
        on_hold      = ind.on_hold,
        on_hold_fade = ind.on_hold_fade,
        page_count   = false,
    }
end

function SpineWidget:_renderShadowedCard(inner)
    local card_w, card_h = self:_cardDimensions()
    -- What every mark here is sized from (_markWidth).
    local mark_w = _markWidth(card_w, card_h, self.mark_ref_h)
    local indicators     = self:_statusIndicators()
    local list_badges    = self.show_status and not self.show_progress

    local children = {}

    -- A patch's placeholder drawn with no card owns its whole look: none of
    -- the status glyphs, badges, progress or page count go over it. The
    -- selection border and the bulk-select flag stay, because they say what
    -- an action will act on.
    if self._unframed_placeholder then
        local layers = { inner }
        if self.is_selected then
            table.insert(layers, 1, BorderOverlay:new{
                width = card_w, height = card_h, thickness = SELECTED_BORDER, radius = 0 })
        end
        if self.is_bulk_selected then
            layers[#layers + 1] = CornerFlag:new{
                width = card_w, height = card_h, inset = self.bulk_flag_inset or 0 }
        end
        return OverlapGroup:new{
            dimen = Geom:new{ w = self.width, h = self.height },
            unpack(layers),
        }, card_w, card_h
    end

    -- 1. Shadow OR selection-border backdrop (z-order: bottom). FADED
    --    on-hold covers (borderless — see _wrapCoverInCard) also drop the
    --    shadow so they sit flat against the page; same gate as the fade.
    --    Badge-only on-hold covers (on_hold_display = "pause") keep their
    --    border and shadow like any other book (issue #121).
    if self.is_selected then
        children[#children + 1] = BorderOverlay:new{
            width     = card_w,
            height    = card_h,
            thickness = SELECTED_BORDER,
            radius    = self:_squareCorners() and 0 or CARD_RADIUS,
        }
    elseif self.flat_thumb then
        -- No shadow, and _cardDimensions already gave the reserved pixels back
        -- to the card.
    elseif self.flat_card then
        -- A button does not cast a shadow. Suppressed here rather than by
        -- skipping the wrapper, so selection borders, badges and glyphs all
        -- still work on a flat tile.
    elseif self.book and self.book.skeleton then
        -- A stand-in while a source loads: flat on the page, no shadow.
    elseif self:_noShadow() and not self.force_shadow then
        -- #353: the reader asked for a flat grid. Checked after flat_card so
        -- that tile keeps its own reservation (see _cardDimensions).
        -- force_shadow opts a stack's front cover back in (#362).
    elseif not (indicators.on_hold_fade and not self.is_bulk_selected) then
        children[#children + 1] = FrameContainer:new{
            bordersize   = 0,
            padding      = 0,
            padding_top  = SHADOW_OFFSET,
            padding_left = SHADOW_OFFSET,
            ShadowRect:new{
                width   = card_w,
                height  = card_h,
                radius  = self:_squareCorners() and 0 or CARD_RADIUS,
                exposed = SHADOW_OFFSET,
            },
        }
    end

    -- glyphs_top_left (spine shelf face-outs): both status glyphs move to
    -- the top-left corner the favourite heart vacated there. On the shelf
    -- the bottom edge meets the plank, so the usual below-card dangle
    -- disappeared behind the lift shadow / plank bands (user report); at
    -- the top edge the bookmark drapes over the book's pages instead --
    -- the same overhang share the favourite star uses. The relocated
    -- glyph must paint IN FRONT of the artwork (its on-card body carries
    -- the message now, not a dangle), so the in-progress branch defers
    -- its insertion until after `inner`.
    local glyph_top_left = self.glyphs_top_left
    local deferred_glyph

    -- 2. In-progress glyph (IN FRONT of inner): anchored so its top is
    --    GLYPH_TOP_LIFT * glyph_h above the card bottom (i.e. the entire
    --    glyph sits inside the cover, bottom at card_h - 0.35*glyph_h).
    if indicators.glyph == "in_progress" then
        local colors = CoverProgress.resolvedColors()
        local base_h  = _glyphSize(mark_w)
        local glyph_h = _badgeSize(base_h)
        local glyph_w = self:_glyphWidth(glyph_h)
        if glyph_w <= card_w * 0.4 then
            local halo_w = 1
            -- Measure the TRUE rendered height (memoized probe) -
            -- Font:getFace("symbols", N) paints at ~N*1.3-1.4 once
            -- ascent / descent / line-height padding are accounted for.
            local widget_h = CoverProgress.glyphRenderedH(
                CoverProgress.GLYPH_BOOKMARK, glyph_h)
            -- White centre on a dark halo, no drop shadow. The
            -- in-progress bookmark sits INSIDE the cover (no overhang),
            -- so it doesn't need the "raised above the surface" cue a
            -- shadow gives the favourite star / completed bookmark
            -- (both of which dangle off the cover edge). Halo alone is
            -- enough to keep it legible against any cover artwork.
            local outlined = CoverProgress.buildOutlinedGlyphWidget(
                CoverProgress.GLYPH_BOOKMARK, glyph_h, halo_w,
                colors.border,      -- halo (shared "Border color")
                colors.bookmark)    -- centre fill (user-tunable bookmark color)
            -- So a night-mode flip re-colours it in place instead of waiting
            -- for the shelf rebuild; see CoverProgress.registerRecolour.
            CoverProgress.registerRecolour(outlined, function(c)
                return { halo = c.border, centre = c.bookmark }
            end)
            local lift = _glyphTopLift(self.show_titles)
            -- Pin the below-card dangle to the UNSCALED footprint so a
            -- larger Cover badge size lifts the top inward and the bottom
            -- overhang stays put (issue #92), rather than dangling further.
            local base_widget_h = _baseGlyphRenderedH(
                CoverProgress.GLYPH_BOOKMARK, base_h, glyph_h, widget_h)
            -- Dangle grows partly downward (visible) and partly inward so
            -- the bookmark gets visibly larger without burying itself
            -- behind the cover (issue #92).
            local dangle_h = base_widget_h
                + GLYPH_DANGLE_GROWTH_SHARE * (widget_h - base_widget_h)
            local y_offset = card_h
                + math.floor(dangle_h * (1 - lift) + 0.5) - widget_h
            if list_badges and not self.room_below then
                y_offset = y_offset - self:_listBadgeClearance(widget_h)
            end
            local glyph_frame
            if glyph_top_left then
                -- Top-left corner, star anchoring: 35% of the unscaled
                -- footprint above the top edge, the rest draped onto the
                -- artwork. Deferred so it paints over `inner`.
                glyph_frame = FrameContainer:new{
                    bordersize = 0,
                    padding    = 0,
                    outlined,
                }
                glyph_frame.overlap_offset = {
                    _glyphLeftInset() - halo_w,
                    -math.floor(base_widget_h * 0.35 + 0.5) - halo_w,
                }
                deferred_glyph = glyph_frame
            else
                glyph_frame = FrameContainer:new{
                    bordersize   = 0,
                    padding      = 0,
                    padding_top  = y_offset - halo_w,
                    padding_left = _glyphLeftInset() - halo_w,
                    outlined,
                }
                children[#children + 1] = glyph_frame
            end
            -- Overhangs the card edge: the opening effect repaints it on
            -- top of the ring erase + flex (frame stamps its painted rect).
            self._overhang_glyph_widgets = self._overhang_glyph_widgets or {}
            table.insert(self._overhang_glyph_widgets, glyph_frame)
        end
    end

    -- 3. Inner card (image or fallback) at (0,0)
    children[#children + 1] = inner
    if deferred_glyph then
        children[#children + 1] = deferred_glyph
    end

    -- 3b. On-hold badge (IN FRONT of inner): a centred pause "button" drawn
    --     as a filled circle + two solid bars, sharing the page-count badge's
    --     colours (badge_bg fill, badge_fg border + bars). Shown when decide()
    --     flags the book on-hold; decide() also nulls the corner in-progress
    --     glyph in that case, so the cover carries one clear "on hold" cue.
    --     Drawn (not the nf pause-circle glyph) so it centres exactly, keeps
    --     opaque bars, and matches the other badges -- see buildPauseBadgeWidget.
    if indicators.on_hold and not self.is_bulk_selected then
        local diameter = math.floor(mark_w * 0.30)
        if diameter > 0 then
            local colors = CoverProgress.resolvedColors()
            local badge = CoverProgress.buildPauseBadgeWidget(
                diameter,
                colors.badge_bg,   -- circle fill   (matches page-count badge)
                colors.badge_fg,   -- border + bars (matches page-count badge)
                Size.border.thin)
            children[#children + 1] = CenterContainer:new{
                dimen = Geom:new{ w = card_w, h = card_h },
                badge,
            }
        end
    end

    -- 4a. Finished badge, bookmark style (IN FRONT of inner): SAME position
    --     as the in-progress glyph (bottom-left, lifted by GLYPH_TOP_LIFT),
    --     a hollow check-bookmark with a black halo for legibility against
    --     any cover. This is the pre-v2.1 design, restored as an opt-in
    --     after Reddit feedback that the v2.1 tickbox was too heavy.
    if indicators.glyph == "complete_bookmark" then
        local base_h  = _glyphSize(mark_w)
        local glyph_h = _badgeSize(base_h)
        local glyph_w = self:_glyphWidth(glyph_h)
        if glyph_w <= card_w * 0.4 then
            local halo_w   = 1
            local shadow_d = math.max(halo_w + 2,
                                      math.floor(glyph_h * 0.10))
            local colors  = CoverProgress.resolvedColors()
            -- Match the in-progress glyph's positioning exactly. The
            -- in-progress branch (above) bases its lift on
            -- TextWidget:getSize().h (actual rendered height,
            -- ~glyph_h * 1.35 after font line metrics) rather than
            -- glyph_h itself, because Font:getFace("symbols", N) paints
            -- taller than N. The halo+shadow group carries a synthetic
            -- dimen that understates the real paint footprint -- using
            -- outlined:getSize() here under-shoots the lift the same
            -- way glyph_h does. Measure the true height (memoized
            -- probe), then offset by -halo_w so the inner glyph's
            -- centre lands on the in-progress glyph's centre.
            local widget_h = CoverProgress.glyphRenderedH(
                CoverProgress.GLYPH_BOOKMARK_CHECK, glyph_h)
            -- Same halo + drop-shadow treatment as the favourites star
            -- (top-left). Halo keeps the glyph legible against the
            -- cover; the offset shadow gives a hint of depth.
            local outlined = CoverProgress.buildHaloShadowedGlyphWidget(
                CoverProgress.GLYPH_BOOKMARK_CHECK, glyph_h, halo_w,
                shadow_d, shadow_d,  -- down-right
                colors.border,             -- halo (shared "Border color")
                colors.complete_bookmark,  -- centre fill (user-tunable)
                colors.shadow)             -- shadow (always dark on screen)
            CoverProgress.registerRecolour(outlined, function(c)
                return { halo = c.border, centre = c.complete_bookmark,
                         shadow = c.shadow }
            end)
            local lift = _glyphTopLift(self.show_titles)
            -- Same inward-growth anchor as the in-progress glyph: the
            -- below-card dangle is pinned to the unscaled footprint so a
            -- larger Cover badge size grows the check toward the centre,
            -- not further off the bottom edge (issue #92).
            local base_widget_h = _baseGlyphRenderedH(
                CoverProgress.GLYPH_BOOKMARK_CHECK, base_h, glyph_h, widget_h)
            -- Dangle grows partly downward (visible) and partly inward so
            -- the finished bookmark gets visibly larger without burying
            -- itself behind the cover (issue #92).
            local dangle_h = base_widget_h
                + GLYPH_DANGLE_GROWTH_SHARE * (widget_h - base_widget_h)
            local y_offset = card_h
                + math.floor(dangle_h * (1 - lift) + 0.5) - widget_h
            if list_badges and not self.room_below then
                y_offset = y_offset - self:_listBadgeClearance(widget_h)
            end
            local glyph_frame
            if glyph_top_left then
                -- Top-left corner on a shelf face-out (see the
                -- glyphs_top_left note above); already after `inner`.
                glyph_frame = FrameContainer:new{
                    bordersize = 0,
                    padding    = 0,
                    outlined,
                }
                glyph_frame.overlap_offset = {
                    _glyphLeftInset() - halo_w,
                    -math.floor(base_widget_h * 0.35 + 0.5) - halo_w,
                }
            else
                glyph_frame = FrameContainer:new{
                    bordersize   = 0,
                    padding      = 0,
                    padding_top  = y_offset - halo_w,
                    padding_left = _glyphLeftInset() - halo_w,
                    outlined,
                }
            end
            children[#children + 1] = glyph_frame
            -- Same overhang-repaint note as the in-progress glyph above.
            self._overhang_glyph_widgets = self._overhang_glyph_widgets or {}
            table.insert(self._overhang_glyph_widgets, glyph_frame)
        end
    end

    -- 4b. Finished badge, tickbox style (IN FRONT of inner): a flat square
    --     pill at bottom-LEFT containing the nerd-font check glyph
    --     (U+F42E). Sized as ~55% of the page-count pill's natural height
    --     so the badge reads as a small mark rather than a heavy block.
    --     Width forced equal to height for a square; check glyph centred
    --     via CenterContainer plus a small downward VerticalSpan bias to
    --     compensate for the glyph's no-descender bbox skew.
    if indicators.glyph == "complete_tickbox" then
        local TextWidget = require("lib/bookshelf_colour_text")
        local colors    = CoverProgress.resolvedColors()

        -- Natural inner height of the page-count pill (memoized probe
        -- built with identical face spec: smallinfofont 12 bold).
        -- Finished pill is a smaller square sitting alongside the
        -- page-count pill: ~half the outer height for a subtler badge
        -- now that the heavy v2.1 design got Reddit pushback.
        local page_count_h = _pagePillRefH(_badgeSize(12))
        -- 0.65 of the page-count pill: a touch larger than the original
        -- 0.55 so the finished tickbox reads less "tiny" out of the box
        -- (issue #92). Still a subtle bordered pill, well short of the
        -- heavy v2.1 sticker that drew Reddit pushback. Scales further via
        -- the Cover badge size dialog (page_count_h is _badgeSize-derived).
        local inner_h = math.floor(page_count_h * 0.65)

        -- Check glyph at 10pt: a touch larger than the conservative 8pt
        -- so the tick has more presence inside the small square. The
        -- nerd-font check has no descender, so a naked CenterContainer
        -- centres the TextWidget bbox -- which leaves the visible glyph
        -- riding high in the pill. A small VerticalSpan above the glyph
        -- inside a VerticalGroup biases the bbox-centred placement
        -- downward, so the rendered check lands at the pill's visual
        -- centre.
        local check_face, check_bold = BFont:getFace("smallinfofont", _badgeSize(11), { bold = true })
        local check_widget = TextWidget:new{
            text = "\xEF\x90\xAE",   -- U+F42E nerd-font check
            face = check_face,
            bold = check_bold,
            fgcolor = colors.badge_fg,
        }
        local VerticalGroup = require("ui/widget/verticalgroup")
        local VerticalSpan  = require("ui/widget/verticalspan")
        local centred = VerticalGroup:new{
            align = "center",
            VerticalSpan:new{ width = Screen:scaleBySize(1) },
            check_widget,
        }
        local pill = ColorSafeFrame:new{
            bordersize     = Size.border.thin,
            background     = colors.badge_bg,
            color          = colors.border,
            radius         = Space.px(3),
            padding_left   = 0,
            padding_right  = 0,
            padding_top    = 0,
            padding_bottom = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = inner_h, h = inner_h },
                centred,
            },
        }
        local sz       = pill:getSize()
        local pill_h   = sz.h
        local bar_pad  = _barBottomPadding()
        local side     = _barSideMargin()
        local pill_y = card_h - CARD_BORDER - bar_pad - pill_h
        if list_badges then
            pill_y = pill_y - self:_listBadgeClearance(pill_h)
        end
        local pill_x   = CARD_BORDER + side
        if pill_y < CARD_BORDER then pill_y = CARD_BORDER end
        children[#children + 1] = FrameContainer:new{
            bordersize   = 0,
            padding      = 0,
            padding_top  = pill_y,
            padding_left = pill_x,
            pill,
        }
    end

    -- 5. Page count and / or progress bar at the bottom of the cover.
    --    Page count (when enabled) sits bottom-RIGHT as a "p<N>" white
    --    rounded pill (same visual style as the series-number badge so
    --    the two badges read as a family). Bottom-right keeps it clear
    --    of the in-progress / completed glyph that anchors bottom-left.
    --    The progress bar (when enabled) takes the remaining width to
    --    the LEFT of the badge. Either indicator can show alone.
    -- _badge_pages: the printed count when the badge is set to prefer it
    -- (bookshelf_cover_progress.decide); false = none, so the reading count.
    local badge_pages = self.book and (self.book._badge_pages or self.book.page_count)
    -- What the badge says (Page count > Show): the pages, the percentage read
    -- (progress_page_count_percent "only"), or both ("both"). Only a book
    -- being read or on hold has a percentage (decide's badge_pct); the others
    -- show their pages under "both" and no badge under "only".
    local badge_text
    if indicators.page_count then
        local pages_txt = badge_pages and (BookshelfSettings.read("progress_page_count_bare") == true
            and tostring(badge_pages)
            -- Page-count label, translatable (#245). Number-first: a
            -- total-page COUNT ("123 pages"), so the number leads and a
            -- compact unit follows (fr "123 p", de "123 S", hu "123 o",
            -- ja/zh a single glyph). A HAIR SPACE (\xe2\x80\x8a) keeps the
            -- digit and letter apart at smallinfofont(12).
            or T(_("%1\xe2\x80\x8ap"), tostring(badge_pages)))
        local p = tonumber(indicators.badge_pct)
        -- Rounded as the %book_pct token rounds it, so badge and hero agree.
        local pct_txt = p and string.format("%d%%", math.floor(p * 100 + 0.5)) or nil
        local mode = BookshelfSettings.read("progress_page_count_percent")
        if mode == "only" then
            badge_text = pct_txt
        elseif mode == "both" then
            badge_text = (pct_txt and pages_txt)
                and (pct_txt .. "\xe2\x80\x89\xc2\xb7\xe2\x80\x89" .. pages_txt)
                or pct_txt or pages_txt
        else
            badge_text = pages_txt
        end
    end
    local want_page_count = badge_text ~= nil
    if indicators.bar or want_page_count then
        local colors = CoverProgress.resolvedColors()
        local bar_h   = _barHeight()
        local bar_pad = _barBottomPadding()
        local side    = _barSideMargin()
        local bottom_y = card_h - CARD_BORDER - bar_pad - bar_h
        local left_x   = CARD_BORDER + side
        local row_w    = card_w - 2 * CARD_BORDER - 2 * side

        local badge_widget, badge_w, badge_h = nil, 0, 0
        if want_page_count then
            local TextWidget = require("lib/bookshelf_colour_text")
            -- Same face + weight as the "#N" series badge so the two
            -- badges read as a matched pair when both are present on a
            -- cover. Vertical padding is dropped to zero (the border
            -- alone provides breathing room) so the pill height stays
            -- close to the bar height.
            local pc_face, pc_bold = BFont:getFace("smallinfofont", _badgeSize(12), { bold = true })
            badge_widget = ColorSafeFrame:new{
                bordersize     = Size.border.thin,
                background     = colors.badge_bg,
                color          = colors.border,
                radius         = Space.px(3),
                padding_left   = Space.padding.small,
                padding_right  = Space.padding.small,
                padding_top    = 0,
                padding_bottom = 0,
                TextWidget:new{
                    text = badge_text,
                    face = pc_face,
                    bold = pc_bold,
                    fgcolor = colors.badge_fg,
                },
            }
            local sz = badge_widget:getSize()
            badge_w, badge_h = sz.w, sz.h
            -- Bottom-right corner, inset from the cover border. Anchor
            -- the badge BOTTOM to the bar's bottom-edge so it sits
            -- flush inside the cover (no overlap of the inside border)
            -- while still hovering above the cover's lower edge. The
            -- badge top protrudes upward into the cover image since
            -- the pill is taller than the bar -- expected and visually
            -- consistent with the "#N" series badge at top-right.
            local badge_y = bottom_y + bar_h - badge_h
            local badge_x = card_w - CARD_BORDER - side - badge_w
            if badge_y < CARD_BORDER then badge_y = CARD_BORDER end
            if badge_x < CARD_BORDER then badge_x = CARD_BORDER end
            children[#children + 1] = FrameContainer:new{
                bordersize   = 0,
                padding      = 0,
                padding_top  = badge_y,
                padding_left = badge_x,
                badge_widget,
            }
        end

        if indicators.bar then
            local gap = badge_w > 0 and Space.px(4) or 0
            local bar_w = row_w - badge_w - gap
            if bar_w > 0 then
                local bar = CoverProgress.buildBarWidget(
                    bar_w, bar_h,
                    indicators.bar_pct, colors.fill, colors.track, colors.border)
                children[#children + 1] = FrameContainer:new{
                    bordersize   = 0,
                    padding      = 0,
                    padding_top  = bottom_y,
                    padding_left = left_x,
                    bar,
                }
            end
        end
    end

    -- 5a. Downloaded tick (bottom-RIGHT, fully inside the cover). Marks an
    --     OPDS catalog record whose file the user already has on disk. The
    --     flag is set by the book repository from a stat of the opds_downloads
    --     mapping, so it is read-side truth: deleting (or moving) the book
    --     retires the tick with no bookkeeping pass. It is never set on a
    --     local record, so this branch costs one nil test per ordinary cell.
    --
    --     Same halo + drop-shadow treatment and the same builder call as the
    --     favourite heart/star above, so it inherits the Cover badge size
    --     setting and resolvedColors() for free -- no new badge system, no new
    --     painter, and no new setting: one indicator, always on for remote
    --     records.
    --
    --     Bottom-right is the page-count pill's slot, but the pill needs
    --     self.book.page_count, which is always nil on an OPDS record -- the
    --     two can't collide. Guarded anyway rather than argued: the cost is a
    --     boolean and the failure mode would be two badges stacked on one
    --     corner.
    --
    --     Gated on self.show_progress like every other cover badge here: that
    --     flag marks the GRID cell, which is the only surface OPDS records
    --     render on. The hero card, folder cards and series stacks reuse
    --     SpineWidget with it off, and their card_w is the SLOT rather than the
    --     painted cover, so a right-anchored badge would hang off the artwork.
    --
    --     mark_downloaded: a folder or series stack's cover whose group says
    --     something of it is on the device (a MangaDex title with chapters
    --     downloaded) asks for the same tick on its front cover, with no
    --     grid-cell badges of its own around it.
    --
    --     A list row's thumbnail (show_status without show_progress) wears
    --     it too; a book marked downloaded_mark_off (the Downloaded shelf,
    --     where every book is on the device) does not.
    local pill_owns_corner = want_page_count
    if (((self.show_progress or list_badges) and SpineWidget.wantsDownloadedMark(self.book))
            or self.mark_downloaded)
            and not pill_owns_corner
            and not self.is_bulk_selected then
        -- 70% of the status-glyph size, matching the favourite glyph: the
        -- circled check is intrinsically wider than the bookmark at the same
        -- point size, so equal nominal sizes read as unequal weight.
        local base_h  = math.floor(_glyphSize(mark_w) * 0.70)
        local glyph_h = _badgeSize(base_h)
        local glyph_w = self:_glyphWidth(glyph_h)
        if glyph_w <= card_w * 0.4 then
            local halo_w = 1
            local outlined, widget_h = SpineWidget.downloadedTickWidget(glyph_h, halo_w)
            local tick_x, tick_y = SpineWidget.downloadedTickOffset(
                card_w, card_h, glyph_w, widget_h, halo_w)
            -- On a stack the bottom of the cover is under the folder's
            -- cardboard and the top-right holds its count: top-left, at
            -- the same insets.
            if self.mark_downloaded and not self.show_progress then
                tick_x, tick_y = SpineWidget.downloadedTickTopLeft()
            end
            children[#children + 1] = FrameContainer:new{
                bordersize   = 0,
                padding      = 0,
                padding_top  = tick_y,
                padding_left = tick_x,
                outlined,
            }
        end
    end

    -- 6. Series-number badge. White rounded pill with "#N" at top-right,
    --    sitting proud of the cover by SHADOW_OFFSET -- matches the
    --    SeriesStack "xN" count badge style. Shown on any cover whose
    --    book has a series_num (regardless of which chip / drilldown the
    --    user got here from), gated by:
    --      * self.show_progress -- grid-only surface (hero / folder /
    --        series stacks reuse SpineWidget but opt out).
    --      * Setting bookshelf_show_series_num (fresh installs: within a series).
    -- Where the series number's pill starts, when there is one: the star
    -- rating's row must end before it (issue 538).
    local series_left
    if self.show_progress and _showSeriesNum(self.in_series, self.series_num_surface)
            and not self.suppress_number_badges
            and self.book and self.book.series_num then
        local TextWidget     = require("lib/bookshelf_colour_text")
        local colors        = CoverProgress.resolvedColors()
        local sn_face, sn_bold = BFont:getFace("smallinfofont", _badgeSize(12), { bold = true })
        local badge = ColorSafeFrame:new{
            bordersize     = Size.border.thin,
            background     = colors.badge_bg,
            color          = colors.border,
            radius         = Space.px(3),
            padding_left   = Space.padding.default,
            padding_right  = Space.padding.default,
            padding_top    = Space.padding.small,
            padding_bottom = Space.padding.small,
            TextWidget:new{
                -- "#4", or "Vol. 4" / "Ch. 153" for a MangaDex book, with a
                -- HAIR SPACE before the number (lib/bookshelf_series_badge).
                -- The pill is measured below, so the longer text fits.
                text = require("lib/bookshelf_series_badge").text(self.book),
                face = sn_face,
                bold = sn_bold,
                fgcolor = colors.badge_fg,
            },
        }
        local badge_w       = badge:getSize().w
        local cover_right_x = card_w
        local badge_x       = math.max(0, math.min(self.width - badge_w,
                                  cover_right_x - math.floor(badge_w / 2)))
        badge.overlap_offset = { badge_x, -SHADOW_OFFSET }
        children[#children + 1] = badge
        series_left = badge_x
    end

    -- Favourites star (top-left): same halo'd-glyph treatment as the
    -- bookmark-check on the bottom-left, but mirrored to the top edge so
    -- the two indicators (in-progress / finished bookmark below, favourite
    -- star above) don't fight for the same corner. Sized at _glyphSize
    -- to match the bookmark glyph exactly, so a book that's both a
    -- favourite AND in-progress reads as a balanced pair of corner marks
    -- rather than mismatched chrome.
    --
    -- Membership check goes straight to ReadCollection.coll.favorites
    -- because book.in_favorites is only set by Repo.getFavorites -- on
    -- every other fetch path the field is nil and a per-book check is
    -- needed. The table lookup is O(1) (filepath key), so the cost is
    -- negligible per shelf row.
    local fp = self.book and self.book.filepath
    -- `suppress_favorite_badge` lets the hero card opt out — the hero's
    -- size + dedicated ★ button in the long-press menu make the corner
    -- badge feel redundant there.
    if (not self.is_bulk_selected)
            and (not self.suppress_favorite_badge)
            and fp
            and (Marks.shown("favorite", self.marks_surface)
                 or require("lib/bookshelf_downloaded_mark").cloud(self.book)) then
        -- The corner shows a favourite's heart or star, or (issue 538) the
        -- book's star rating, for any book that has one.
        local badge_mode = CoverProgress.badgeMode()
        -- Not on the device (a MangaDex chapter or volume only on the
        -- server): a cloud in the favourite's place and its look - halo,
        -- fill, shadow, size - so it reads with the rest of the cover marks
        -- (maintainer). A book that is not on the device is in no
        -- collection, so the two never meet.
        local DM = require("lib/bookshelf_downloaded_mark")
        -- On a spine shelf's face-out the status mark has the top-left: this
        -- mark starts after it (face_lead), and the stars' room is less by it.
        local face_lead = (self.favorite_top_right and (indicators.glyph or indicators.on_hold))
            and (_badgeSize(_glyphSize(mark_w)) + Screen:scaleBySize(6)) or 0
        local cloud = (self.show_progress or self.show_status) and DM.cloud(self.book)
        local rating = (not cloud) and badge_mode == "rating" and CoverProgress.coverRating(fp, self.book) or nil
        local show_badge
        if cloud then
            show_badge = true
        elseif badge_mode == "rating" then
            show_badge = rating ~= nil
        else
            local rc_ok, rc = pcall(require, "readcollection")
            show_badge = rc_ok and rc and rc.coll
                         and rc.coll.favorites
                         and rc.coll.favorites[fp] ~= nil
        end
        if show_badge then
            -- 70% of bookmark size: the star glyph is intrinsically wider
            -- than the bookmark at the same point size, so the star reads
            -- as bigger when nominal sizes match. 70% brings the optical
            -- weight roughly in line. base_h is the unscaled footprint
            -- (for the inward-growth anchor); glyph_h applies the user's
            -- Cover badge size (issue #92).
            -- The cloud at the bookmark's size: at a face-out's 70% it was
            -- too small beside the chapter label (maintainer, PW5).
            local base_h  = math.floor(_glyphSize(mark_w) * (cloud and 1.0 or 0.70))
            local glyph_h = _badgeSize(base_h)
            local glyph_w = self:_glyphWidth(glyph_h)
            if glyph_w <= card_w * 0.4 then
                local colors  = CoverProgress.resolvedColors()
                -- Heart (default) or star, each with its own tunable colour;
                -- switching the icon also switches the colour that's read.
                -- The rating draws in the star's colour and measures like it.
                local fav_icon  = badge_mode == "rating" and "star" or badge_mode
                local fav_glyph = fav_icon == "star"
                    and CoverProgress.FAV_GLYPH_STAR or CoverProgress.FAV_GLYPH_HEART
                if cloud then fav_glyph = DM.cloudGlyph(self.book) end
                local fav_color = fav_icon == "star"
                    and colors.favorite_star or colors.favorite_heart
                local halo_w   = 1
                -- The cloud's own colours, whatever the theme: white with a
                -- black outline (maintainer), its outline a touch heavier so
                -- it reads as one. Painted inverted in night mode, so it
                -- shows the same once KOReader inverts the screen.
                local halo_c, centre_c = colors.border, fav_color
                if cloud then
                    local Blitbuffer = require("ffi/blitbuffer")
                    local night = require("lib/bookshelf_night_mode_sync").active()
                    halo_c   = night and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
                    centre_c = night and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
                    halo_w   = math.max(1, Screen:scaleBySize(1))
                end
                -- Shadow extent must exceed halo_w to peek out from
                -- behind the outline. ~6% of glyph height keeps it
                -- proportional across DPIs while always landing 1-2 px
                -- beyond the halo.
                local shadow_d = math.max(halo_w + 2,
                                          math.floor(glyph_h * 0.10))
                -- Measure the TRUE rendered height (memoized probe;
                -- Font:getFace at size N renders at ~N*1.3-1.4 once
                -- ascent / descent / line-height padding are accounted for;
                -- the OverlapGroup's synthetic dimen under-reports that).
                local widget_h = CoverProgress.glyphRenderedH(
                    fav_glyph, glyph_h, "symbols")
                local outlined
                if rating then
                    outlined, glyph_w = self:_ratingBadge(rating, card_w, glyph_h,
                                                          halo_w, shadow_d, colors, series_left, face_lead)
                else
                    outlined = CoverProgress.buildHaloShadowedGlyphWidget(
                        fav_glyph,
                        glyph_h,
                        halo_w,
                        shadow_d, shadow_d,  -- down-right
                        halo_c,                 -- halo (shared "Border color"; the cloud's black)
                        centre_c,               -- centre fill (per-icon, user-tunable; the cloud's white)
                        colors.shadow,          -- shadow (always dark on screen)
                        "symbols")
                end
                -- The centre is per-icon, so the pick re-derives it rather
                -- than capturing the colour this build happened to use. The
                -- cloud keeps its own: only a night flip turns it over.
                CoverProgress.registerRecolour(outlined, function(c)
                    if cloud then
                        local Blitbuffer = require("ffi/blitbuffer")
                        local night = require("lib/bookshelf_night_mode_sync").active()
                        return { halo = night and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
                                 shadow = c.shadow,
                                 centre = night and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE }
                    end
                    return { halo = c.border, shadow = c.shadow,
                             centre = fav_icon == "star"
                                 and c.favorite_star or c.favorite_heart }
                end)
                -- 35% of the glyph hangs above the cover; 65% sits on the
                -- artwork. More overhang than the previous 25% so the star
                -- clearly nestles into the top edge rather than sitting on
                -- it, but still lighter than the bookmark's 50% dangle.
                -- Pin the above-cover overhang to the UNSCALED footprint so
                -- a larger Cover badge size grows the glyph DOWN into the
                -- artwork rather than further above the top edge (issue #92).
                local top_lift = 0.35
                local base_widget_h = _baseGlyphRenderedH(
                    fav_glyph, base_h, glyph_h, widget_h, "symbols")
                local y_offset = -math.floor(base_widget_h * top_lift + 0.5) - halo_w
                -- Both star and bookmark anchor on _glyphLeftInset(), but
                -- the star is 70% of the bookmark's nominal height so its
                -- centroid falls noticeably to the left of the bookmark's.
                -- Shift right by half the size difference (at the current
                -- scale, so the columns stay aligned as both grow) so the
                -- two glyphs read as visually aligned in the same column.
                local center_shift =
                    math.floor((_badgeSize(_glyphSize(mark_w)) - glyph_h) / 2)
                local x_offset = _glyphLeftInset() - halo_w + center_shift
                -- favorite_top_right (spine shelf face-outs): mirrored into
                -- the top-right corner, the top-left holding the status glyphs.
                -- A spine shelf's face-out: the heart, the stars or the cloud
                -- keep the top edge's left, clear of the volume label in its
                -- top-right (marks only read well along the top edge,
                -- maintainer, PW5), beside a reading or finished mark when
                -- one is there rather than on it.
                if self.favorite_top_right then
                    x_offset = x_offset + face_lead
                end
                -- Zero-chrome wrapper purely so the painted rect gets
                -- stamped (the halo/shadow group's synthetic dimen carries
                -- no position): the opening effect repaints the glyph on
                -- top of the ring erase + flex.
                local fav_wrap = FrameContainer:new{
                    bordersize = 0,
                    padding    = 0,
                    outlined,
                }
                fav_wrap.overlap_offset = { x_offset, y_offset }
                children[#children + 1] = fav_wrap
                self._overhang_glyph_widgets = self._overhang_glyph_widgets or {}
                table.insert(self._overhang_glyph_widgets, fav_wrap)
            end
        end
    end

    -- Bulk-select corner flag (top-left). Appended last so it paints
    -- ABOVE the cover artwork. The flag's size is fully contained
    -- within the cover's footprint (top-left corner only) and does
    -- not collide with the top-right series badge / bottom-left
    -- bookmark glyph / bottom-right page count.
    if self.is_bulk_selected then
        children[#children + 1] = CornerFlag:new{
            width  = card_w,
            height = card_h,
            inset  = self.bulk_flag_inset or 0,
        }
    end

    return OverlapGroup:new{
        dimen = Geom:new{ w = self.width, h = self.height },
        unpack(children),
    }, card_w, card_h
end

-- Cheap approximation of the rendered width of a single nerd-font glyph at
-- the given height: nerd-font glyphs are roughly square at this face, so
-- glyph_w ≈ glyph_h. Used only to suppress the glyph on very narrow cards.
function SpineWidget:_glyphWidth(glyph_h)
    return glyph_h
end

-- _ratingBadge(rating, card_w, glyph_h, halo_w, shadow_d, colors, series_left)
--   -> widget, width (issue 538)
-- The book's stars across the corner, filled ones only, in the favourite
-- star's colour with the favourite glyph's halo and shadow. As one run where
-- they fit; where they do not (a narrow cover, a series number's pill on the
-- right), each star is drawn on its own and they overlap, closing up until the
-- row fits, then shrinking to no less than 60%. Never a number: a lone star
-- with a digit in it read as a one-star rating beside real ones (maintainer).
-- series_left: that pill's left edge; the row must end before it.
function SpineWidget:_ratingBadge(rating, card_w, glyph_h, halo_w, shadow_d, colors, series_left, lead)
    local function outlined(text, size, w)
        local g = CoverProgress.buildHaloShadowedGlyphWidget(
            text, size, halo_w, shadow_d, shadow_d,
            colors.border, colors.favorite_star, colors.shadow, "symbols", w)
        CoverProgress.registerRecolour(g, function(c)
            return { halo = c.border, shadow = c.shadow, centre = c.favorite_star }
        end)
        return g
    end
    local function textW(text, size)
        local tw = CoverProgress.buildGlyphWidget(text, size, colors.favorite_star, "symbols")
        local w = tw:getSize().w
        if tw.free then tw:free() end
        return w
    end
    local stars = CoverProgress.ratingStars(rating)
    local room  = (series_left and (series_left - Space.px(2)) or (card_w - _glyphLeftInset()))
                  - _glyphLeftInset() - (lead or 0)
    local chrome = 2 * halo_w + shadow_d
    local row_w = textW(stars, glyph_h)
    if row_w + chrome <= room then
        return outlined(stars, glyph_h, row_w), row_w + chrome
    end
    -- Not room for the row: the stars wrap, at their own size, as many to a
    -- row as fit, the rest on the next (maintainer: squeezed or shrunk they
    -- read badly). One widget per star (each glyph is three UTF-8 bytes).
    local glyphs = {}
    for g in stars:gmatch("[\xE0-\xEF][\x80-\xBF][\x80-\xBF]") do glyphs[#glyphs + 1] = g end
    local n = #glyphs
    local gw = textW(CoverProgress.RATING_GLYPH_FULL, glyph_h)
    local per = math.max(1, math.floor((room - chrome) / math.max(1, gw)))
    -- Rank insignia: the rows as even as they go (five as three over two,
    -- not four and a straggler), the longer ones on top, and each row centred
    -- under the one above, so its stars sit in the gaps (maintainer).
    local rows = math.ceil(n / per)
    local counts = {}
    local base, extra = math.floor(n / rows), n % rows
    for r = 1, rows do counts[r] = base + ((r <= extra) and 1 or 0) end
    local top = counts[1]
    -- Rows nest a little into the gaps above them.
    local line_h = math.floor(CoverProgress.glyphRenderedH(CoverProgress.RATING_GLYPH_FULL, glyph_h, "symbols") * 0.72 + 0.5)
    local first = outlined(glyphs[1], glyph_h, gw)
    local width = top * gw + chrome
    local group = OverlapGroup:new{
        dimen = Geom:new{ w = width, h = first:getSize().h + (rows - 1) * line_h },
    }
    local i = 0
    for r = 1, rows do
        local x0 = math.floor((top - counts[r]) * gw / 2 + 0.5)
        for c = 1, counts[r] do
            i = i + 1
            local w = (i == 1) and first or outlined(glyphs[i], glyph_h, gw)
            w.overlap_offset = { x0 + (c - 1) * gw, (r - 1) * line_h }
            group[#group + 1] = w
        end
    end
    return group, width
end

-- Status decoration for a completed series box. Reuse the cover's
-- actual status compositor, without decoding a cover or borrowing its status.
function SpineWidget.finishedDecoration(card_w)
    local proxy = SpineWidget:extend{
        width = card_w, height = card_w,
        book = { status = "finished" },
        show_progress = false, show_status = true, flat_thumb = true,
        suppress_favorite_badge = true, suppress_number_badges = true,
    }
    local indicators = proxy:_statusIndicators()
    -- OverlapGroup measures all children at init, including this blank card.
    -- A bare Widget has no size, even if its parent has an explicit dimen.
    local layer = proxy:_renderShadowedCard(Widget:new{dimen = Geom:new{w = card_w, h = card_w}})
    -- Flat/status-only composition: the empty card, then one glyph frame.
    -- Discard its cover-relative padding; the caller positions the mark.
    local mark = layer[2] and layer[2][1]
    local size
    if mark then
        local measured = mark:getSize()
        size = { w = measured.w, h = measured.h }
        if indicators.glyph == "complete_bookmark" then
            -- Halo groups declare nominal font-size bounds, but their framed
            -- children include the real line height and shadow offsets.
            for _, child in ipairs(mark) do
                local actual = child:getSize()
                size.w, size.h = math.max(size.w, actual.w), math.max(size.h, actual.h)
            end
        elseif indicators.glyph == "complete_tickbox" then
            local check = mark[1][1][2]
            mark._bs_recolour = function(self, roles)
                self.background, self.color, check.fgcolor = roles.bg, roles.border, roles.fg
            end
            CoverProgress.registerRecolour(mark, function(c)
                return { bg = c.badge_bg, border = c.border, fg = c.badge_fg }
            end)
        end
    end
    local fade = indicators.on_hold_fade and ON_HOLD_FADE or nil
    return mark, size, fade
end

-- Computed card dimensions taking the in-progress glyph's dangle into
-- account. Both _renderCover and _renderFallback must use this when
-- sizing their inner card widget so the card doesn't overlap the
-- dangle zone that _renderShadowedCard reserves on the bottom edge.
-- #353. The grid and hero draw covers as cards: rounded corners and a drop
-- shadow. Some readers want a flatter, crisper grid, so the two are settable
-- separately -- square corners with the shadow kept is a coherent look, and so
-- is the reverse. Resolved here rather than passed in because SpineWidget is
-- built from six call sites (shelf rows, hero, folder and series stacks, list
-- group, cover picker) and threading two more flags through all of them would
-- be a lot of wiring for a preference the widget can just read, exactly as it
-- already reads show_series_num and show_fav_badge.
--
-- flat_thumb still forces both: a list view's cover column is a table cell and
-- has no room for chrome, whatever the user prefers elsewhere.
function SpineWidget:_squareCorners()
    if self.flat_thumb then return true end
    return BookshelfSettings.read("cover_square_corners", false) == true
end

function SpineWidget:_noShadow()
    if self.flat_thumb then return true end
    return BookshelfSettings.read("cover_no_shadow", false) == true
end

function SpineWidget:_cardDimensions()
    -- Flat thumbnails cast no shadow, so there is nothing to reserve for and
    -- the card takes the whole slot. The reservation is the layout half of the
    -- shadow -- leaving it in would keep charging a list row for chrome it
    -- asked not to have.
    -- flat_card is excluded on purpose: it suppresses the shadow but KEEPS the
    -- reservation so a Text-style folder tile stays aligned with the cardboard
    -- drawn around it. A global no-shadow preference must not move those.
    if self.flat_thumb
            or (self:_noShadow() and not self.flat_card and not self.force_shadow) then
        return self.width, self.height
    end
    -- Glyph is now fully INSIDE the card (no dangle), so no extra
    -- bottom-margin reservation needed.
    return self.width - SHADOW_OFFSET, self.height - SHADOW_OFFSET
end

function SpineWidget:_renderCover(bb)
    local card_w, card_h = self:_cardDimensions()
    -- The card-perimeter border stays thin in both states so the cover
    -- image's pixel position and size are identical between selected
    -- and unselected. The selection cue is a thicker BorderOverlay
    -- painted on TOP in _renderShadowedCard.
    local border = CARD_BORDER
    local img_w = card_w - 2 * border
    local img_h = card_h - 2 * border
    if self.cover_align_top then
        return self:_renderCoverAlignTop(card_w, card_h, border, img_w, img_h)
    end
    local fp = self.book and self.book.filepath
    -- Use the external (Hardcover) cover whenever it's set: enrichBook only
    -- sets cover_image_path when it should be shown -- either the book has no
    -- embedded cover, or "Use Hardcover image" forces the override. The old
    -- `not has_cover` gate here ignored the override for books that DO have an
    -- embedded cover (so it only updated after a heavy deleteBookInfo). This
    -- matches the external_cover check in init().
    local external_cover = self.book and self.book.cover_image_path

    if external_cover then
        -- Loaded and cached by SpineWidget.externalCover, which the warm-up
        -- of a Spines shelf's covers ahead uses too (warmFaceOut).
        local paint_bb, fit = SpineWidget.externalCover(external_cover, img_w, img_h, self.cover_fill)
        if paint_bb then
            local img_args = {
                image            = paint_bb,
                image_disposable = false,
            }
            if fit then
                -- Not this slot's own size (a cache hit, or put() kept a
                -- bigger entry a hero render seeded): fitted to the slot.
                img_args.width  = img_w
                img_args.height = img_h
                if not self.cover_fill then img_args.scale_factor = 0 end
            else
                -- Ours, loaded at exactly this slot's size.
                img_args.scale_factor = 1
            end
            return self:_wrapCoverInCard(
                ImageWidget:new(img_args), card_w, card_h, border)
        end
    end

    -- Draft regrid: render from a PRIVATE rescale, never decode. Kept separate
    -- from the cache-first/decode paths below so a draft cover NEVER holds a
    -- shared cache bb (which a background prescale or the settle put() could
    -- free/replace under it -- the transient corruption) and never runs the
    -- MuPDF scaler (Kindle-unsafe on upscale). Correct-size covers land on the
    -- settle rebuild.
    if self.draft then
        return self:_renderDraftCover(fp, img_w, img_h, card_w, card_h, border)
    end

    -- Cache-first. ScaledCoverCache is keyed by filepath only (one bb
    -- per book at canonical/max-seen dims). On hit, if the cached bb
    -- is at least as large as our slot in BOTH axes, we can paint from
    -- cache directly and let ImageWidget downscale at paint time
    -- (MuPDF, Kindle-safe in this direction). A cached bb smaller than
    -- our slot would require upscale via ImageWidget (Kindle-unsafe);
    -- fall through to the source-bb path which uses bb:scale (Lua
    -- nearest-neighbour, corruption-free in both directions) and the
    -- result will replace the cache entry per the put policy.
    -- Whatever the cache holds for this book, at any size: the decode
    -- fallback below grows it rather than show a placeholder when BIM has
    -- nothing to decode.
    local cached_any
    -- A thumbnail already made at this size (_thumbFor): no need for the
    -- cover it was made from, which may have to come in from disk.
    local kept = fp and self.cover_fill and ScaledCoverCache:getSized(fp, img_w, img_h)
    if kept then
        if bb and ((self.cover_bb == nil) or self.cover_bb_disposable) then
            bb:free()
        end
        return self:_wrapCoverInCard(ImageWidget:new{
            image            = kept,
            image_disposable = false,    -- cache owns lifetime
            width            = img_w,
            height           = img_h,
        }, card_w, card_h, border)
    end
    if fp then
        local cached = ScaledCoverCache:get(fp)
        -- A copy made for a slot of another shape is no use here, at any
        -- size (_sameShape): this slot is made from the cover itself.
        if cached and self.cover_fill and not _sameShape(cached, img_w, img_h) then
            cached = nil
        end
        cached_any = cached
        if cached
                and cached:getWidth()  >= img_w
                and cached:getHeight() >= img_h then
            -- Source bb isn't needed; release if we owned it.
            if bb and ((self.cover_bb == nil) or self.cover_bb_disposable) then
                bb:free()
            end
            local img_args = {
                image            = cached,
                image_disposable = false,    -- cache owns lifetime
                width            = img_w,
                height           = img_h,
            }
            if not self.cover_fill then
                img_args.scale_factor = 0   -- aspect-preserving downscale
            elseif cached:getWidth() ~= img_w or cached:getHeight() ~= img_h then
                -- The stretch ImageWidget would do, done once (_thumbFor).
                local thumb = _thumbFor(fp, cached, img_w, img_h)
                if thumb then img_args.image = thumb end
            end
            return self:_wrapCoverInCard(
                ImageWidget:new(img_args), card_w, card_h, border)
        end
        -- NEAR-size cache entry: any layout change that grows the slot by a
        -- few pixels (rows count, hero height, a new footer) used to strand
        -- the WHOLE disk cache just under the strict >= test above, and
        -- every cover on every fresh page fell through to a full BIM decode
        -- (~37ms each on a PW5 -- the "covers feel slow vs spine/list"
        -- report: 402 cached covers at 206x299 against a 210x303 slot).
        -- Growing the cached bb by up to ~10% with bb:scale (Lua nearest-
        -- neighbour, Kindle-safe in BOTH directions, unlike MuPDF upscale)
        -- is imperceptible at these ratios and costs a fraction of the
        -- decode. The grown bb replaces the cache entry (prefer-larger put,
        -- with disk write-back), so each book heals once.
        if cached and self.cover_fill
                and cached:getWidth()  >= math.floor(img_w * 0.9)
                and cached:getHeight() >= math.floor(img_h * 0.9) then
            if bb and ((self.cover_bb == nil) or self.cover_bb_disposable) then
                bb:free()
            end
            local grown = _derived(cached, _coverFillBB(cached, img_w, img_h))
            local effective = ScaledCoverCache:put(fp, grown)
            return self:_wrapCoverInCard(
                ImageWidget:new{
                    image            = effective,
                    image_disposable = false,   -- cache owns lifetime
                    width            = img_w,
                    height           = img_h,
                }, card_w, card_h, border)
        end
    end

    -- No usable cached bb. We need a source bb to scale or paint at
    -- native size. Lazy path: caller may have skipped buildBookMeta's
    -- cover decode (want_cover=false) because the upstream check saw
    -- a cache hit; recover by asking Repo for the bb synchronously.
    -- We own the returned bb; mark img_disposable accordingly.
    local img_disposable = (self.cover_bb == nil) or self.cover_bb_disposable
    if not bb then
        -- Hero tier first, for HERO-sized consumers only: a hero-height
        -- copy stashed when the shelf decoded this cover earlier. take()
        -- transfers ownership, so it flows through the scale-and-free path
        -- below like any source. Shelf-sized consumers skip it -- they'd
        -- consume (and waste) the copy the hero is waiting for.
        if fp and HeroTier.target_h
                and img_h >= math.floor(HeroTier.target_h * 0.9) then
            bb = HeroTier:take(fp)
        end
        if not bb then
            -- A decode is a natural pause for a page built in steps
            -- (bookshelf_slice); anywhere else this does nothing.
            _sliceCheck()
            bb = fp and _getRepo().getCoverBB(fp)
        end
        if not bb and cached_any then
            -- BIM has nothing to decode for this book right now (row gone
            -- after a re-sync, re-extraction pending or failed, cover
            -- ignored) while the shelf still paints one from the cache. A
            -- grown copy of that beats a placeholder (device report: covers
            -- on the shelf, none in the hero). Owned by this widget and
            -- never put in the cache: a real decode later must win, and
            -- prefer-larger would otherwise pin the blurry copy for good.
            local grown
            local ok_g = pcall(function()
                if self.cover_fill then
                    grown = _coverFillBB(cached_any, img_w, img_h)
                else
                    local sw, sh = cached_any:getWidth(), cached_any:getHeight()
                    local f = math.min(img_w / sw, img_h / sh)
                    grown = _scaleNearest(cached_any, math.max(1, math.floor(sw * f)),
                                          math.max(1, math.floor(sh * f)))
                end
            end)
            if ok_g and grown then
                return self:_wrapCoverInCard(ImageWidget:new{
                    image            = grown,
                    image_disposable = true,
                    width            = grown:getWidth(),
                    height           = grown:getHeight(),
                    scale_factor     = 1,
                }, card_w, card_h, border)
            end
        end
        if not bb then
            -- BIM has no usable cover row and the cache has nothing either.
            -- Fall back to the no-cover render so the slot doesn't crash on
            -- bb:getWidth() below.
            return self:_renderFallback()
        end
        img_disposable = true
    end
    -- Fresh full-size source in hand: stash a hero-height copy so the
    -- FIRST preview of this book skips its BIM decode (~90ms on a PW5).
    -- One extra bb:scale on top of work that already paid the decode.
    -- Skipped when this consumer is itself hero-sized -- its scaled
    -- result lands in ScaledCoverCache and already serves repeats.
    if fp and img_disposable and HeroTier.target_h
            and img_h < math.floor(HeroTier.target_h * 0.9) then
        HeroTier:noteSource(fp, bb)
    end

    -- ImageWidget's internal MuPDF scaler corrupts on UPSCALE on Kindle
    -- (horizontal stripe static); bb:scale is the Lua-side nearest-
    -- neighbour path in ffi/blitbuffer.lua which sidesteps MuPDF
    -- entirely and is corruption-free in BOTH directions. For
    -- cover_fill=true (the standard shelf/hero path) we scale to exactly
    -- (img_w, img_h) and cache the result keyed by filepath; subsequent
    -- consumers at the same OR smaller dims will hit cache, larger
    -- consumers will re-scale and replace per the prefer-larger put
    -- policy.
    local cover_inner
    if self.cover_fill then
        local scaled_bb = _derived(bb, _coverFillBB(bb, img_w, img_h))
        if img_disposable then bb:free() end
        if self.skip_cover_cache then
            -- Hero path: large render (~5x a shelf cover), shown one at a
            -- time, and OFF the pagination hot path (the hero isn't rebuilt
            -- by _swapShelvesInPlace). Caching it would pin oversized entries
            -- that crowd out shelf covers and inflate RAM on colour panels.
            -- Instead the freshly-scaled bb is owned by this ImageWidget and
            -- freed at widget teardown (ImageWidget:free, not per-paint), so
            -- it survives in-place hero repaints; the next _buildHero
            -- re-fetches a fresh source bb, so there's no shared-bb reuse.
            _boostCover(scaled_bb)
            cover_inner = ImageWidget:new{
                image            = scaled_bb,
                image_disposable = true,
                scale_factor     = 1,
            }
        elseif fp then
            -- put() returns the bb now serving as the cache entry: our
            -- new scaled_bb if it was inserted/upgraded, or the
            -- existing entry if it was at least as large. In the
            -- "existing kept" case scaled_bb is unused; mark it
            -- disposable on the ImageWidget below ONLY when we use it
            -- (we never do — we always use the return value).
            local effective = ScaledCoverCache:put(fp, scaled_bb)
            -- put() keeps a larger copy it already holds, and that one may
            -- be another slot's shape: then this slot's copy is kept on its
            -- own, by size (getSized above finds it next time).
            if effective ~= scaled_bb and not _sameShape(effective, img_w, img_h) then
                effective = ScaledCoverCache:putSized(fp, img_w, img_h, scaled_bb)
            end
            local img_args = {
                image            = effective,
                image_disposable = false,  -- cache owns lifetime
                width            = img_w,
                height           = img_h,
            }
            -- Effective bb might be larger than (img_w, img_h) if put
            -- kept an existing canonical-sized entry; ImageWidget
            -- downscales via MuPDF (safe direction). Effective bb at
            -- exactly (img_w, img_h) renders 1:1, no scaling.
            cover_inner = ImageWidget:new(img_args)
            -- If put kept existing and discarded our scaled_bb, the
            -- local scaled_bb has no cache reference and no widget
            -- reference. LuaJIT's FFI finalizer reclaims it after the
            -- local goes out of scope. Don't free explicitly — the
            -- finalizer handles it once truly unreachable, avoiding
            -- the use-after-free risk that explicit frees historically
            -- caused (the bb might transiently be inspected by
            -- consumers we don't track).
        else
            -- No filepath to key on (rare). Hand ownership to the
            -- ImageWidget so the bb is freed at widget teardown.
            _boostCover(scaled_bb)
            cover_inner = ImageWidget:new{
                image            = scaled_bb,
                image_disposable = true,
                scale_factor     = 1,
            }
        end
    else
        -- Aspect-preserving paths skip the cache: the rendered output
        -- depends on per-slot dimensions in a way the cache contract
        -- (single canonical entry per book) doesn't capture cleanly.
        -- Not used by any current bookshelf code path (cover_fill
        -- defaults true; only direct SpineWidget caller overrides flip
        -- it).
        local bb_w = bb:getWidth()
        local bb_h = bb:getHeight()
        local would_upscale = bb_w < img_w or bb_h < img_h
        if would_upscale then
            cover_inner = CenterContainer:new{
                dimen = Geom:new{ w = img_w, h = img_h },
                ImageWidget:new{
                    image            = bb,
                    image_disposable = img_disposable,
                    scale_factor     = 1,
                },
            }
        else
            cover_inner = ImageWidget:new{
                image            = bb,
                image_disposable = img_disposable,
                width            = img_w,
                height           = img_h,
                scale_factor     = 0,
            }
        end
    end

    return self:_wrapCoverInCard(cover_inner, card_w, card_h, border)
end

-- _renderCoverAlignTop: the folder/series stack cover path
-- (self.cover_align_top). The card's own footprint (shadow, border,
-- rounded corners) is exactly (card_w, card_h) as passed in -- it does NOT
-- shrink to the book's aspect, so it keeps lining up with the folder
-- cardboard's own (unrelated, unchanged) geometry. Only the cover image
-- renders at its own aspect, top-anchored inside via TopAlignedCoverBox;
-- the unfilled remainder is page background, always hidden under the
-- cardboard as long as self.min_cover_h holds.
--
-- Deliberately skips ScaledCoverCache and the external-cover/native-size
-- paths above: the output size here is per-slot (this row's fixed width x
-- this book's own aspect), not the single canonical size the cache
-- assumes, and stacks are a small fraction of a shelf's renders (unlike
-- the main grid, which is the cache's actual hot path). Same trade-off the
-- (otherwise unused) aspect-preserving branch above already accepts.
--
-- BB OWNERSHIP is the subtle part here, and got it wrong twice on-device
-- (both showed as horizontal-stripe corruption that only appeared after a
-- rebuild/swipe-back, never on the first paint -- the classic
-- use-after-free tell):
--   * book.cover_bb (BIM's) is a ONE-SHOT bb -- whichever widget paints it
--     frees it (see feedback_image_disposable_shared_book) -- and the same
--     book can be painted twice per shelf render (a stack's representative
--     cover is also the hero's current book). So this path never reads
--     book.cover_bb; the embedded branch fetches its OWN fresh decode via
--     Repo.getCoverBB (allocates anew each call) and owns/frees that.
--   * ImageSource.loadImage returns a CACHE-OWNED bb ("callers must NOT
--     free it") -- so the external-cover branch must NOT free it and hands
--     it to ImageWidget with image_disposable=false. Freeing it corrupted
--     the ImageSource cache entry, so the NEXT read (swipe-back) got freed
--     memory -- which is why only the two Hardcover-cover books corrupted.
-- The plain cover_fill path above dodges all this only incidentally (its
-- ScaledCoverCache hit-branch serves an independent copy); this path skips
-- that cache (per-slot output size, not the cache's canonical size), so it
-- has to get ownership right by hand.
--
-- nat_h is computed up front so the external image can be loaded straight
-- at (img_w, nat_h) -- one stretch, cache-keyed at that size -- instead of
-- loading at (img_w, img_h) then re-scaling (a second, vertical-only
-- squish).
-- Draft regrid cover render. Uses a PRIVATE bb:scale copy of an in-hand or
-- cached bitmap: never decodes (the slow BIM read), never holds/writes a shared
-- ScaledCoverCache bb (so a concurrent prescale/settle put() can't free it
-- under a live cover), and never runs the MuPDF scaler (bb:scale is Kindle-safe
-- both directions). No usable source -> placeholder. The settle rebuild
-- replaces these with correct-size decodes.
function SpineWidget:_renderDraftCover(fp, img_w, img_h, card_w, card_h, border)
    -- Cache-read-only, ZERO frees. Obeys the cache's contract that bitmaps are
    -- never freed explicitly (GC's FFI finaliser reclaims them once
    -- unreachable). We take a PRIVATE bb:scale copy of the cached bitmap; we
    -- never render from or free a shared bb, and never touch the record's eager
    -- cover_bb -- freeing that under a fetch-skip-reused record was the earlier
    -- segfault. No cached bitmap for this book -> placeholder. Correct-size
    -- covers land on the settle rebuild.
    _draft_total = _draft_total + 1
    local src = fp and ScaledCoverCache:get(fp)
    if not src then return self:_renderFallback() end
    if src:getWidth() >= img_w and src:getHeight() >= img_h then
        -- Identical to the non-draft cache-first path, so not a downgrade.
        _draft_full = _draft_full + 1
        -- Cached bitmap is big enough: let ImageWidget MuPDF-downscale it at
        -- paint (fast C path; downscale is the Kindle-safe direction). The
        -- cache owns the bb and never frees it, and we add no free of our own,
        -- so there is no dangling reference -- this is the common case when
        -- adding columns and a Lua bb:scale downscale here is far too slow.
        local img_args = {
            image            = src,
            image_disposable = false,   -- cache-owned; never freed
            width            = img_w,
            height           = img_h,
        }
        if not self.cover_fill then img_args.scale_factor = 0 end
        return self:_wrapCoverInCard(ImageWidget:new(img_args), card_w, card_h, border)
    end
    -- Cached smaller than the slot: upscale by nearest neighbour (Scale.nearest,
    -- Kindle-safe in both directions; MuPDF upscale corrupts). Private copy,
    -- owned by this widget.
    local scaled = self.cover_fill and _coverFillBB(src, img_w, img_h)
        or _scaleNearest(src, img_w, img_h)
    return self:_wrapCoverInCard(
        ImageWidget:new{
            image            = scaled,
            image_disposable = true,   -- our own private copy; safe to free here
            scale_factor     = 1,
        },
        card_w, card_h, border)
end

function SpineWidget:_renderCoverAlignTop(card_w, card_h, border, img_w, img_h)
    local fp = self.book and self.book.filepath
    -- min_cover_h is widget-local (same space as self.height); the image
    -- paints at (border,border) inside the card, which itself paints at
    -- the widget's own (0,0) -- so subtract border to land in img-local
    -- coordinates.
    local min_img_h = self.min_cover_h and math.max(0, self.min_cover_h - border) or nil
    local nat_h = SpineWidget.alignTopCoverHeight(img_w, self.book, img_h, min_img_h)

    local cover_widget
    local external_cover = self.book and self.book.cover_image_path
    if external_cover then
        local ok_img, ImageSource = pcall(require, "lib/bookshelf_image_source")
        local ext_bb = ok_img and ImageSource.loadImage(external_cover, img_w, nat_h) or nil
        if ext_bb then
            -- Cache-owned: do NOT free, do NOT mark disposable. Boosted in
            -- place, once; a change of strength empties ImageSource's cache.
            _boostCover(ext_bb)
            cover_widget = ImageWidget:new{
                image            = ext_bb,
                image_disposable = false,
                scale_factor     = 1,
            }
        end
    end
    if not cover_widget then
        local bb, owned
        if self.cover_bb then
            -- Explicit override (e.g. a synthetic/custom-image book): honour
            -- the caller's cover_bb_disposable contract, NOT the one-shot
            -- BIM bb.
            bb, owned = self.cover_bb, self.cover_bb_disposable
        elseif self.draft then
            -- Draft regrid: no decode. Align-top (folder/series) covers aren't
            -- in ScaledCoverCache, so with no in-hand cover_bb there's nothing
            -- to rescale -- show a placeholder; the settle rebuild decodes it.
            -- Counted but never full: this one always needs the settle.
            _draft_total = _draft_total + 1
            return self:_renderFallback()
        else
            -- Kept at this size from an earlier paint (getSized): cache-owned,
            -- never freed. Without it every paint decoded and Lua-scaled the
            -- cover again, most of a Series shelf's page turn.
            local kept = fp and ScaledCoverCache:getSized(fp, img_w, nat_h, "top")
            if kept then
                cover_widget = ImageWidget:new{
                    image            = kept,
                    image_disposable = false,
                    scale_factor     = 1,
                }
            else
                _sliceCheck()   -- see the grid decode
                bb, owned = fp and _getRepo().getCoverBB(fp), true
            end
        end
        if not cover_widget then
            if not bb then return self:_renderFallback() end
            local scaled_bb = _derived(bb, _scaleCover(bb, img_w, nat_h))   -- new bb; leaves bb intact
            if owned then bb:free() end
            local disposable = true
            if fp and not self.cover_bb then
                -- BIM's own cover for this book: keep it at this size. put()
                -- boosts it (once) and owns it from here.
                scaled_bb = ScaledCoverCache:putSized(fp, img_w, nat_h, scaled_bb, "top")
                disposable = false
            else
                -- A copy of a boosted picture (a collage) is marked by
                -- _derived and left alone.
                _boostCover(scaled_bb)
            end
            cover_widget = ImageWidget:new{
                image            = scaled_bb,
                image_disposable = disposable,
                scale_factor     = 1,
            }
        end
    end

    return self:_wrapCoverInCard(
        TopAlignedCoverBox:new{
            width  = img_w,
            height = img_h,
            image  = cover_widget,
        },
        card_w, card_h, border)
end

-- Wrap a cover_inner widget (ImageWidget or CenterContainer of one) in
-- the RoundedCornerCard shell with selection / shadow chrome. Extracted
-- from _renderCover so the cache-hit and bb-rendering paths share the
-- same trailing wrap.
-- _frameColor(colors) -> the colour of the cover's own frame. The user's
-- Border color everywhere but a face-out on the spine shelf, which keeps the
-- theme's default: there the cover is the front board of a book drawn with
-- its page block and boards, and a chosen colour (white, on a pastel theme)
-- outlined it as a separate card stood in front of the book (maintainer
-- ruling). Badges and glyph halos keep the setting.
function SpineWidget:_frameColor(colors)
    if self.spine_face_out and colors.border_default then
        return colors.border_default
    end
    return colors.border
end

-- isFaded() -> is this cover drawn faded? The card asks, and so does the
-- page block above a face-out on a spine shelf, which fades with it.
function SpineWidget:isFaded()
    -- A stand-in while a source loads: faded like an on-hold book.
    if self.book and self.book.skeleton then return true end
    return not self.is_selected and not self.is_bulk_selected
        and self:_statusIndicators().on_hold_fade or false
end

function SpineWidget:_wrapCoverInCard(cover_inner, card_w, card_h, border)
    -- Faded on-hold books are fully recessed: faded toward the page
    -- background, no border, and no drop shadow (the shadow is skipped in
    -- the same condition in _renderShadowedCard). Gated on on_hold_fade,
    -- not the pause badge -- on_hold_display = "pause" keeps normal cover
    -- chrome (issue #121). _statusIndicators keeps this to the grid and the
    -- list row (#365) -- the hero / folder / series stacks reuse SpineWidget
    -- but set neither flag, so they stay clean by construction. Excluded
    -- while selected (current-book ring) or bulk-selected, which own their
    -- cover chrome.
    local on_hold_fade = self:isFaded()
    local cover_args = {
        inner       = cover_inner,
        width       = card_w,
        height      = card_h,
        radius      = self:_squareCorners() and 0 or CARD_RADIUS,
        border_size = border,
    }
    if self.spine_face_out then
        local ok_cp, c = pcall(CoverProgress.resolvedColors)
        if ok_cp and c then cover_args.border_color = self:_frameColor(c) end
    end
    if on_hold_fade then
        -- Paint the border in PAGE WHITE rather than removing it. Two
        -- subtleties make this the right move (issue #121 follow-ups):
        --   * Geometry: the cover image is sized and inset for a bordered
        --     card, so zeroing border_size painted it border-width up-left
        --     and 2x border smaller than its shelf neighbours. Keeping
        --     border_size keeps the image's exact position and size.
        --   * Corner rounding: the corner MASK only clears pixels outside
        --     the card-radius arc, which (with the image inset by the
        --     border) never reaches the image -- on normal covers it's the
        --     painted hairline's arc band that actually clips the image
        --     corner round. A white band does that same clipping
        --     invisibly. Night mode inverts the framebuffer, so the white
        --     band reads as the black page there -- mode-correct, same as
        --     the lightenRect fade above it.
        cover_args.border_color = Blitbuffer.COLOR_WHITE
        cover_args.fade_by = ON_HOLD_FADE
        -- No shadow_color: with the drop shadow removed the corner mask must
        -- restore plain page bg, not shadow grey.
    elseif self.is_selected then
        -- The corner mask normally paints bg-white pixels in the
        -- (0..R, 0..R) corner squares for points OUTSIDE the radius-R
        -- arc, to fake rounded corners on top of a rectangular image.
        -- With the BorderOverlay backdrop those bg-white pixels poke
        -- out into the ring as four little white teeth. Match the mask
        -- color to the backdrop so the corner squares merge seamlessly
        -- into it -- which means following the ring's own colour now that
        -- it is user-settable (issue #199), not the black it used to be.
        cover_args.bg_color = _selectionColor()
    elseif self:_squareCorners() or (self:_noShadow() and not self.force_shadow) then
        -- Square corners mean no corner mask runs at all, so there are no
        -- masked pixels for a shadow to show through; no shadow means there is
        -- nothing behind the card to restore. Either alone makes the shadow_*
        -- fields inert, and both are left explicit rather than relying on
        -- radius == 0 making them inert downstream.
        --
        -- force_shadow excepted (#362): a stack's front cover DOES have a
        -- shadow behind it even with the global setting off, so its masked
        -- corner has to restore that grey. Left out here, the mask painted the
        -- corner page-white over the pile behind it -- the chipped corner the
        -- issue reported. This is the branch that actually produced the white
        -- pixels; the reservation and the arc were only what made room.
    else
        -- The card sits at (0, 0) in the OverlapGroup; the shadow paints
        -- at (SHADOW_OFFSET, SHADOW_OFFSET) with the same w/h and same
        -- radius. Pass these so the corner mask can restore shadow grey
        -- where the shadow would otherwise show through.
        cover_args.shadow_color    = _shadowGray()
        cover_args.shadow_offset_x = SHADOW_OFFSET
        cover_args.shadow_offset_y = SHADOW_OFFSET
        cover_args.shadow_radius   = CARD_RADIUS
    end
    local cover = RoundedCornerCard:new(cover_args)
    -- Stash for the opening-book effect: the card's painted dimen is the
    -- precise cover rect (border included, shadow and title excluded).
    self._cover_card = cover
    return (self:_renderShadowedCard(cover))
end

-- fallbackText(book) -> title, subtitle, tint: what a coverless book's made
-- cover prints. The title large and the author below, unless the record
-- carries its own (cover_text: a MangaDex chapter's "Ch. 153" over its name),
-- which may ask for the spine's colour round it (tint).
function SpineWidget.fallbackText(book)
    local ct = type(book) == "table" and type(book.cover_text) == "table" and book.cover_text or nil
    if ct then
        return ct.title or (book.title) or "?", ct.subtitle or "", ct.tint == true
    end
    return (book and book.title) or "?", (book and book.author) or "", false
end

function SpineWidget:_renderFallback()
    local TextBoxWidget   = require("ui/widget/textboxwidget")
    local TextWidget      = require("lib/bookshelf_colour_text")
    local VerticalGroup   = require("ui/widget/verticalgroup")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan  = require("ui/widget/horizontalspan")
    local VerticalSpan    = require("ui/widget/verticalspan")
    local LineWidget      = require("ui/widget/linewidget")

    local card_w, card_h = self:_cardDimensions()
    local border = CARD_BORDER
    local colors = CoverProgress.resolvedColors()
    local outer_bg, inner_bg = _fallbackBgs()

    -- Vintage-cover layout. Outer card paints a paper-tone background +
    -- thin border (matches the cover-render path so adjacent shelves
    -- stay consistent). An INNER frame inset by inset_h × inset_v
    -- adds a second thin border with a near-white fill — that double-
    -- frame is the "ornate" detail on its own. Inside the inner frame:
    -- title + decorative rule (two short lines flanking a centred ❖
    -- glyph) + author. Each text region caps at a fraction of card_h
    -- so a long title doesn't push the author off the bottom at small
    -- slot sizes.
    local inset_h        = math.max(Space.px(6), math.floor(card_w * 0.06))
    local inset_v_top    = math.max(Space.px(8), math.floor(card_h * 0.06))
    -- Bottom inset grows to contain the progress bar (when shown) so the
    -- rounded pill sits within the paper-tone bottom strip with the same
    -- breathing room above the bar as below it (bar_pad on each side).
    local inset_v_bottom = inset_v_top
    if self.show_progress and CoverProgress.decide(self.book, self.marks_surface).bar then
        local needed = CARD_BORDER + 2 * _barBottomPadding() + _barHeight()
        if needed > inset_v_bottom then inset_v_bottom = needed end
    end
    local outer_inset_w = card_w - inset_h * 2
    local outer_inset_h = card_h - inset_v_top - inset_v_bottom
    local content_pad   = math.max(Space.px(4), math.floor(card_w * 0.04))
    local content_w     = outer_inset_w - border * 2 - content_pad * 2

    -- Degenerate slot: the card's frame alone, no text.
    --
    -- Two ways in, and they are deliberately different questions.
    --
    -- 1. The caller ASKED for it (bare_placeholder). A list row draws this
    --    placeholder at a row-height thumbnail and prints the title in its own
    --    column, so text on the card would be a smaller, redundant copy. Intent
    --    is the caller's to declare -- inferring it from a width instead cost
    --    the cover grid its coverless folder labels at 6 columns, where the
    --    stack style's inset leaves a card that is small but perfectly able to
    --    carry a name.
    --
    -- 2. The text physically cannot render. TextBoxWidget re-wraps a line it is
    --    about to ellipsis-truncate against `targeted_width - ellipsis_width`
    --    (frontend/ui/widget/textboxwidget.lua:879) and aborts inside native
    --    code -- no Lua traceback, the whole app goes down -- when that is not
    --    strictly positive. So the floor is exactly the real failure condition,
    --    measured against the face that is about to render, and no grid slot
    --    that can hold a word ever trips it.
    local skeleton = self.book and self.book.skeleton
    local function bareCard()
        -- A stand-in while a source loads: a grey card with no border that
        -- the page shows through (the fade an on-hold cover gets).
        local b = skeleton and 0 or border
        local plain = ColorSafeFrame:new{
            bordersize = b,
            color      = self:_frameColor(colors),
            radius     = self:_squareCorners() and 0 or CARD_RADIUS,
            padding    = 0,
            background = skeleton and Blitbuffer.gray(0.3) or outer_bg,
            Widget:new{ dimen = Geom:new{
                w = math.max(1, card_w - b * 2),
                h = math.max(1, card_h - b * 2),
            } },
        }
        if skeleton then
            local inner = plain
            plain = Widget:new{ dimen = Geom:new{ w = card_w, h = card_h } }
            function plain:getSize() return inner:getSize() end
            function plain:paintTo(bb, x, y)
                self.dimen.x, self.dimen.y = x, y
                local sz = inner:getSize()
                local see = SeeThrough.take(bb, x, y, sz.w, sz.h)
                inner:paintTo(bb, x, y)
                if see then SeeThrough.put(see, bb, CoverProgress.FADE_STRENGTH) end
            end
        end
        self._cover_card = plain
        return (self:_renderShadowedCard(plain))
    end
    if skeleton then return bareCard() end
    -- A patch's own placeholder, drawn inside the same frame (PR 515).
    local Placeholders = require("lib/bookshelf_placeholders")
    if Placeholders.any() then
        local iw = math.max(1, card_w - border * 2)
        local ih = math.max(1, card_h - border * 2)
        local custom, opts = Placeholders.widgetFor(self.book, iw, ih,
            { bare = self.bare_placeholder == true, flat = self.flat_thumb == true,
              panel = self.panel_placeholder == true })
        if custom and opts.frame == false then
            -- The patch's widget alone on the page: no border, background
            -- or shadow, but the same size, so badges and taps still land.
            local bare = CenterContainer:new{
                dimen = Geom:new{ w = card_w, h = card_h }, custom }
            self._cover_card = bare
            self._custom_placeholder = true
            self._unframed_placeholder = true
            -- What it was offered and what it took, so the top panel can
            -- give the text the width the widget left (HeroCard:_renderFull).
            self._placeholder_offer = { w = iw, h = ih }
            local ok_s, size = pcall(custom.getSize, custom)
            if ok_s and size then self._placeholder_size = { w = size.w, h = size.h } end
            return (self:_renderShadowedCard(bare))
        elseif custom then
            local framed = ColorSafeFrame:new{
                bordersize = border,
                color      = self:_frameColor(colors),
                radius     = self:_squareCorners() and 0 or CARD_RADIUS,
                padding    = 0,
                background = outer_bg,
                CenterContainer:new{ dimen = Geom:new{ w = iw, h = ih }, custom },
            }
            self._cover_card = framed
            self._custom_placeholder = true
            return (self:_renderShadowedCard(framed))
        end
    end
    if self.bare_placeholder then return bareCard() end

    -- Title text: cap height so a 4-line title still leaves room for
    -- the rule + author below.
    local title_text, author_text, tint = SpineWidget.fallbackText(self.book)

    -- Fonts grow to fill the slot rather than sitting at a fixed size that
    -- looks tiny on a large or high-DPI cover (the whole point of this
    -- placeholder is that there's no artwork to carry the card). fitFontSize
    -- returns the largest size whose widest word still fits the width and
    -- whose wrapped block still fits the height; at the floor it stops and
    -- TextBoxWidget's ellipsis takes over, so text truncates before it shrinks
    -- past legibility. Sizes are logical pt (BFont scales by DPI) so a title
    -- fills the same FRACTION of the card at any DPI. The caps are kept fairly
    -- tight on purpose: once a card is big enough to reach the cap the size
    -- stops climbing, so the text stays a consistent, readable size across
    -- screen sizes and grid settings instead of ballooning on large tiles (a
    -- lone word filling the full tile width reads as too big). The floor sits
    -- near the old fixed 13 so small covers keep their legibility.
    local title_max_h  = math.max(Screen:scaleBySize(20), math.floor(card_h * 0.40))
    local title_size = TextFit.fitFontSize{
        text = title_text, width = content_w, max_h = title_max_h,
        lo = 12, hi = 22, bold = true,
    }
    local title_face, title_bold = BFont:getFace("infofont", title_size, { bold = true })
    -- The hard floor described above, now that the face is known. The author
    -- below renders at author_size <= title_size and unbolded, so its ellipsis
    -- can never be the wider of the two -- one measurement covers both text
    -- widgets. nil-safe: a stubbed or absent RenderText leaves the width at 0,
    -- which only ever means "don't take this branch", never a crash of its own.
    local ellipsis_w = 0
    do
        local ok_rt, RenderText = pcall(require, "ui/rendertext")
        if ok_rt and RenderText and RenderText.getEllipsisWidth then
            local ok_w, w = pcall(function()
                return RenderText:getEllipsisWidth(title_face, title_bold)
            end)
            if ok_w and type(w) == "number" then ellipsis_w = w end
        end
    end
    if content_w <= ellipsis_w then return bareCard() end
    -- Balance a wrapping title so its last line isn't a lone word (same
    -- treatment as the hero title). Line count is unchanged, so the fitted
    -- height still holds. Skip when it stayed one line.
    local title_render = TextFit.balanceLines(title_text, title_face, content_w, title_bold)
    local title = TextBoxWidget:new{
        text                          = title_render,
        face                          = title_face,
        bold                          = title_bold,
        fgcolor                       = Blitbuffer.COLOR_BLACK,
        -- TextBoxWidget fills its whole bitmap with bgcolor (default white).
        -- Left at white that fill inverts to a solid black box in night mode,
        -- which doesn't match the dark-grey card. Match the inner card fill
        -- so the text sits flush on the card surface in both modes.
        bgcolor                       = inner_bg,
        width                         = content_w,
        alignment                     = "center",
        -- height_adjust: report the fitted title's NATURAL height so the
        -- centred stack stays compact (no dead gap above the rule on a big
        -- card where the title doesn't need the full 40%); the height cap
        -- still ellipsis-truncates at the floor when even 12pt overflows.
        height                        = title_max_h,
        height_adjust                 = true,
        height_overflow_show_ellipsis = true,
    }

    -- Decorative rule: ─ ❖ ─ centred. Two short black lines flanking
    -- a glyph; line width sized so they read as filigree, not a
    -- divider line. ❖ (BLACK DIAMOND MINUS WHITE X, U+2756) renders
    -- in the bundled infofont.
    local rule_line_w = math.max(Screen:scaleBySize(10), math.floor(content_w * 0.20))
    local rule_h      = math.max(1, Size.border.thin)
    local function ruleLine()
        return LineWidget:new{
            background = Blitbuffer.COLOR_BLACK,
            dimen      = Geom:new{ w = rule_line_w, h = rule_h },
        }
    end
    local rule_gap = HorizontalSpan:new{ width = Space.padding.small }
    -- Decorative glyph is a FIXED size so the divider motif reads the same on
    -- every placeholder, rather than growing with the title (which made the
    -- diamond jump between tiles of the same size as titles varied in length).
    local diamond_face, diamond_bold = BFont:getFace("infofont", 13)
    -- Divider motif: books keep the diamond; OPDS nav tiles show the feed's
    -- own category icon when it sent one (Gutenberg's hearts and stars ride
    -- the feed as tiny data: URIs), else a drill chevron; facet tiles a
    -- filter triangle. The motif is the ONLY difference between the
    -- placeholder kinds, so the shelf keeps one visual rhythm.
    local band_h = math.max(Screen:scaleBySize(20), card_h * 0.10)
    local motif
    -- Artwork rather than a glyph, so the band knows to pad itself (below).
    local motif_is_icon = false
    if self.book and self.book.opds_icon then
        -- Feed artwork renders SMOOTHLY scaled to a fixed display height a
        -- little above the glyph band. Two device rounds got here: at glyph
        -- size the detail was illegible, and nearest-neighbour integer
        -- upscaling to 2x the band was big and blocky. Smooth interpolation
        -- to one fixed slot reads cleanly and gives every catalogue's icons
        -- the same footprint. iconFor is asked for the NATIVE buffer (nil
        -- target skips the integer upscale); ImageWidget does the scaling.
        local icon_disp_h = math.floor(band_h * 1.4)
        local ok_i, OpdsIcon = pcall(require, "lib/bookshelf_opds_icon")
        local icon_bb = ok_i and OpdsIcon.iconFor(self.book.opds_icon, nil) or nil
        if icon_bb then
            local ok_w, ImageWidget = pcall(require, "ui/widget/imagewidget")
            if ok_w then
                local iw, ih = icon_bb:getWidth(), icon_bb:getHeight()
                if iw > 0 and ih > 0 then
                    motif_is_icon = true
                    motif = ImageWidget:new{
                        image            = icon_bb,
                        image_disposable = false,  -- cache-owned, never free
                        alpha            = true,
                        width            = math.max(1, math.floor(iw * icon_disp_h / ih)),
                        height           = icon_disp_h,
                    }
                end
            end
        end
    end
    if not motif and self.book and self.book.is_facet then
        -- Facet (filter) tiles: the nerd-font funnel, same face the icon
        -- library renders glyph cells with. Falls through to the diamond
        -- if the symbols face is unavailable.
        -- 18, not the diamond's 13: nerd-font glyphs sit small in their
        -- em-box, so matching point sizes rendered the funnel undersized.
        local ok_f, Font = pcall(require, "ui/font")
        local sym_face = ok_f and Font:getFace("symbols", 18) or nil
        if sym_face then
            motif = TextWidget:new{
                text    = "\xEE\xA4\xB5",            -- U+E935 nf filter-variant
                face    = sym_face,
                fgcolor = Blitbuffer.COLOR_BLACK,
            }
        end
    end
    if not motif then
        local motif_char = "\xE2\x9D\x96"           -- ❖ U+2756 book diamond
        if self.book and (self.book.is_opds_nav or self.book.is_facet) then
            motif_char = "\xE2\x9D\xAF"              -- ❯ U+276F drill chevron
        end
        motif = TextWidget:new{
            text    = motif_char,
            face    = diamond_face,
            bold    = diamond_bold,
            fgcolor = Blitbuffer.COLOR_BLACK,
        }
    end
    -- The band stretches to whatever the motif actually is (a 2x feed icon
    -- is taller than the glyph line); glyph motifs keep the original height.
    --
    -- Artwork also gets breathing room above and below. A glyph carries its own
    -- slack inside the em-box, so it never looked cramped; a bitmap is opaque
    -- to its own edges, and stretching the band to exactly the image height put
    -- it hard against the title above and the rule below. The centerer splits
    -- the extra evenly, so padding the band is all this needs.
    local motif_band_h = band_h
    do
        local ok_sz, sz = pcall(function() return motif:getSize() end)
        if ok_sz and sz and sz.h then
            local wanted = sz.h + (motif_is_icon and 2 * Space.padding.small or 0)
            if wanted > motif_band_h then motif_band_h = wanted end
        end
    end
    local rule_centerer = CenterContainer:new{
        dimen = Geom:new{ w = content_w, h = motif_band_h },
        HorizontalGroup:new{
            align = "center",
            ruleLine(),
            rule_gap,
            motif,
            HorizontalSpan:new{ width = Space.padding.small },
            ruleLine(),
        },
    }

    -- WHAT ACTUALLY FITS. The title, the rule and the author used to be
    -- assembled unconditionally, on the reasoning that each region caps at a
    -- FRACTION of card_h -- which holds until the floors bite. title_max_h is
    -- `max(scaleBySize(20), card_h * 0.40)`, so on a short card the floor wins
    -- and the title alone can claim most of it; the rule and the author are
    -- then stacked on regardless and paint outside the card.
    --
    -- Nothing reached that before: a grid slot is portrait and tall. A LIST
    -- ROW is neither -- a catalogue row draws this card at the full row width
    -- and one line's height -- and there it overflowed into the row beneath,
    -- which is what "it will need to collapse down to just the title (no
    -- icon/subtitle) on smaller rows" is describing.
    --
    -- Measured, not predicted: `title` carries height_adjust, so its getSize
    -- reports the height it actually took rather than its cap, and the same
    -- goes for the author below. So the card drops decoration only when it
    -- genuinely cannot hold it, and a tile that used to fit one is unchanged.
    --
    -- ORDER MATTERS: the rule goes before the author. The rule is decoration
    -- and the author is information, but the author is also the thing that
    -- makes a two-region card look like a card rather than a label -- and
    -- dropping the rule alone recovers a whole band. Losing the motif first is
    -- also what the maintainer asked for in as many words ("no icon/subtitle",
    -- icon first).
    local avail_h = outer_inset_h - border * 2 - content_pad * 2
    local used_h  = title:getSize().h
    local stack_children = { align = "center", title }
    if used_h + band_h <= avail_h then
        stack_children[#stack_children + 1] = rule_centerer
        used_h = used_h + band_h
    end
    if author_text ~= "" then
        local author_max_h = math.max(Screen:scaleBySize(14), math.floor(card_h * 0.20))
        -- Author fits its own band but never outgrows the title (kept
        -- subordinate in the hierarchy), floored a little below the title floor.
        local author_size = TextFit.fitFontSize{
            text = author_text, width = content_w, max_h = author_max_h,
            lo = 10, hi = math.max(10, math.min(title_size, 15)), bold = false,
        }
        local author_face, author_bold = BFont:getFace("infofont", author_size)
        local author = TextBoxWidget:new{
            text                          = author_text,
            face                          = author_face,
            bold                          = author_bold,
            fgcolor                       = Blitbuffer.COLOR_BLACK,
            bgcolor                       = inner_bg,
            width                         = content_w,
            alignment                     = "center",
            height                        = author_max_h,
            height_adjust                 = true,
            height_overflow_show_ellipsis = true,
        }
        if used_h + author:getSize().h <= avail_h then
            stack_children[#stack_children + 1] = author
        else
            -- Built to be measured and not used. TextBoxWidget allocates a
            -- bitmap at construction, so it is freed rather than left to the
            -- collector -- this runs once per coverless tile per render.
            author:free()
        end
    end
    local stack = VerticalGroup:new(stack_children)

    -- Inner frame: thin border around a near-white inner fill. The
    -- second border is what makes it read as "ornate" vs a plain card.
    -- Border color follows the user's "Border color" setting so the
    -- placeholder cover ages with the rest of the chrome.
    -- Flat: one uniform WHITE panel instead of the ornate double frame. The
    -- inner border is dropped and both fills take the inner (brighter) tone -
    -- white in day, the lighter grey in night - so the tile reads as a clean
    -- button rather than the paper-tone card of a book placeholder.
    if self.flat_card then outer_bg = inner_bg end
    -- A made cover that asks for it wears the spine's colour round its
    -- paper panel, so it reads as the same book spine out.
    if tint and not self.flat_card then
        local ok_t, c = pcall(function()
            return require("lib/bookshelf_spine_shelf").placeholderTint(self.book)
        end)
        if ok_t and c then outer_bg = c end
    end
    local inner_frame = ColorSafeFrame:new{
        bordersize = self.flat_card and 0 or Size.border.thin,
        color      = self:_frameColor(colors),
        background = inner_bg,
        padding    = content_pad,
        CenterContainer:new{
            dimen = Geom:new{
                w = content_w,
                h = outer_inset_h - border * 2 - content_pad * 2,
            },
            stack,
        },
    }

    -- Outer card: paper-tone background, rounded corners, thin border.
    -- VerticalGroup composes [top spacer | inner_frame | bottom spacer]
    -- so the inner-frame sits in the upper portion when the bottom inset
    -- is enlarged for the progress bar (asymmetric insets).
    local card = ColorSafeFrame:new{
        bordersize = border,
        color      = self:_frameColor(colors),
        radius     = self:_squareCorners() and 0 or CARD_RADIUS,
        padding    = 0,
        background = outer_bg,
        VerticalGroup:new{
            align = "center",
            VerticalSpan:new{ width = inset_v_top - border },
            CenterContainer:new{
                dimen = Geom:new{ w = card_w - border * 2, h = outer_inset_h },
                inner_frame,
            },
            VerticalSpan:new{ width = inset_v_bottom - border },
        },
    }
    -- Same stash as the cover path: ColorSafeFrame:paintTo records its
    -- painted dimen, so the opening-book effect works on fallback covers.
    self._cover_card = card
    return (self:_renderShadowedCard(card))
end

-- Only consume the gesture when we actually have a callback to invoke.
-- Otherwise let it bubble so an enclosing widget (e.g. HeroCard) can handle it.
function SpineWidget:onTap(_, ges)
    if not self.on_tap then return false end
    -- Let top-strip taps fall through for the KOReader menu zone.
    if ges and ges.pos and ges.pos.y < Screen:scaleBySize(60) then
        return false
    end
    -- Rendezvous for the opening-book effect: record WHICH widget was
    -- tapped (hero cover and a shelf spine can show the same book, so a
    -- filepath search can't disambiguate - issue seen with the badge
    -- painting on the shelf copy when the hero was tapped). Consumers
    -- validate book identity and clear it; a stale value is inert.
    SpineWidget.last_tapped = self
    self.on_tap(self.book)
    return true
end
function SpineWidget:onDoubleTap(_, ges)
    if not self.on_double_tap then return false end
    -- Same top-strip fall-through as onTap: let a double tap in the menu
    -- zone reach the KOReader menu rather than opening the book.
    if ges and ges.pos and ges.pos.y < Screen:scaleBySize(60) then
        return false
    end
    SpineWidget.last_tapped = self
    self.on_double_tap(self.book)
    return true
end
function SpineWidget:onHold()
    if not self.on_hold then return false end
    self.on_hold(self.book)
    return true
end

-- Additive exports so other surfaces (the Cover-picker grid) can draw the
-- exact same selection ring the shelf uses, without duplicating the geometry
-- or re-deriving the scaled constants. BorderOverlay is a file-local Widget
-- (see above); SELECTED_BORDER/CARD_RADIUS are the shared scaled sizes.
SpineWidget.BorderOverlay   = BorderOverlay
SpineWidget.SELECTED_BORDER = SELECTED_BORDER
SpineWidget.CARD_RADIUS     = CARD_RADIUS
-- The card's hairline frame thickness, so the list thumbnail's opening effect
-- can inset past it and leave it alone. A grid cover's frame is part of the
-- object swinging open and squeezes with the artwork; a list thumbnail's frame
-- is the table cell's edge, and deforming it reads as the ROW bending.
SpineWidget.CARD_BORDER     = CARD_BORDER
-- Drop-shadow geometry + colour, so the opening-book effect can restore a
-- selected cover's shadow after erasing its ring (a selected cover swaps its
-- shadow for the ring, #271 follow-up). shadowGray() is a function: night mode
-- picks a different grey.
SpineWidget.SHADOW_OFFSET   = SHADOW_OFFSET
SpineWidget.shadowGray      = _shadowGray
-- Placeholder card backgrounds (outer band, inner face), as a function for the
-- same reason shadowGray is one: night mode picks different greys, and a caller
-- caching the value would invert. Used by the collage tile to fill a cell it
-- has no cover for, so an incomplete collage matches the placeholder card a
-- coverless book would show rather than inventing a third grey.
SpineWidget.fallbackBgs     = _fallbackBgs


-- Per-axis chrome overhead between the widget box (self.width/self.height)
-- and the actual cover IMAGE: the drop-shadow offset plus the 1dp card
-- border on both sides. Exposed so the true-aspect shelf grid can size a
-- cover box whose inner image lands at an exact aspect ratio:
--   img_w = slot_w - COVER_CHROME ;  box_h = round(img_w * aspect) + COVER_CHROME
SpineWidget.COVER_CHROME = SHADOW_OFFSET + 2 * CARD_BORDER

-- True-aspect ceiling. Every cover taller than this clamps here rather than
-- growing the row, so the cap is a straight trade: fidelity for a handful of
-- covers against a whole row of shelf.
--
-- Measured against a real 291-cover library (2026-08-14): median ~1.51, and
--   <= 1.50  33%      <= 1.60  93.5%
--   <= 1.55  79%      <= 1.65  97.9%
-- The tail is thin -- three covers above 1.68 -- but there is a cluster at
-- 1.64-1.66 that the original 1.65 was chosen to clear.
--
-- 1.55 is set from measured DEVICE arithmetic, not taste (issue #329). On a
-- PW5 at 5 columns: 202px slots, 1402px of shelf available, and a row costs
-- slot_w * cap + 37px of padding. Four rows need row_h <= 350, so the cap has
-- to be <= 313/202 = 1.55. At 1.60 the row came to 360 and the fourth row was
-- lost by 38px, leaving 322px of slack spread as the large inter-row gaps
-- that issue reports. The 21% of covers above 1.55 lose at most ~6% of their
-- height -- a few pixels of crop -- to gain a whole row of shelf.
SpineWidget.COVER_ASPECT_CAP = 1.55

-- SpineWidget.coverAspectCap() -- the cap actually in force.
--
-- Settable since issue #330: a reader whose covers are genuinely taller than
-- 1.55 sees them cropped, and the right cap depends on their column count and
-- screen, which is exactly the arithmetic above. The constant stays as the
-- DEFAULT, so it keeps documenting where 1.55 came from.
--
-- Read through here rather than off the field, because every caller has to
-- agree: the row-count maths reserves height at this number and shelf_row
-- sizes slots with it, and the two disagreeing is what made a previous retune
-- shrink the covers without giving back the row it was tightened for.
--
-- Memoised on the settings generation because bookAspect calls this per cover
-- per render. Clamped to a range that still produces a usable shelf: below
-- ~1.2 covers stop looking like books, and above ~2.0 a row eats the screen.
local _cap_cache, _cap_gen
function SpineWidget.coverAspectCap()
    local gen = BookshelfSettings.generation()
    if _cap_cache and _cap_gen == gen then return _cap_cache end
    local v = tonumber(BookshelfSettings.read("cover_aspect_cap"))
    if not v or v < 1.2 or v > 2.0 then v = SpineWidget.COVER_ASPECT_CAP end
    _cap_cache, _cap_gen = v, gen
    return v
end

-- SpineWidget.downloadedTickOffset(card_w, card_h, glyph_w, widget_h, halo_w)
-- -> x, y
--
-- Where the OPDS downloaded tick's halo group is pinned inside the card.
-- Bottom-right, inset from the card's inside-border by the same margins the
-- progress bar and the page-count pill use, so all three sit in one optical
-- gutter; the vertical anchor is literally the pill's
-- (card_h - CARD_BORDER - bar_pad - own_height), so a cover carrying both
-- reads as a matched pair rather than two badges at two heights.
--
-- Pulled out of _renderShadowedCard purely so it can be unit-tested. This is
-- the one corner badge with no pill frame around it, so an overhang reads as a
-- clipping bug rather than as deliberate chrome (the bookmark and favourite
-- glyphs dangle ON PURPOSE and are pinned by their own lift maths) -- worth a
-- test that says so. Offsets become FrameContainer padding, so both are clamped
-- to CARD_BORDER: a negative padding paints outside the parent.
function SpineWidget.downloadedTickOffset(card_w, card_h, glyph_w, widget_h, halo_w)
    local x = card_w - CARD_BORDER - _barSideMargin() - (glyph_w + 2 * halo_w)
    local y = card_h - CARD_BORDER - _barBottomPadding() - widget_h
    if x < CARD_BORDER then x = CARD_BORDER end
    if y < CARD_BORDER then y = CARD_BORDER end
    return x, y
end

-- SpineWidget.wantsDownloadedMark(book): lib/bookshelf_downloaded_mark's
-- rule, here for the stacks that already hold SpineWidget.
function SpineWidget.wantsDownloadedMark(book) return require("lib/bookshelf_downloaded_mark").wanted(book) end

-- SpineWidget.downloadedTickWidget(glyph_h, halo_w) -> widget, rendered height:
-- the downloaded tick, haloed and shadowed like the favourite glyph, for any
-- surface that draws it (a cover's corner, a series box's front).
function SpineWidget.downloadedTickWidget(glyph_h, halo_w, glyph)
    halo_w = halo_w or 1
    glyph = glyph or CoverProgress.GLYPH_DOWNLOADED
    local colors   = CoverProgress.resolvedColors()
    -- Shadow extent must exceed halo_w to peek out from behind the
    -- outline (same derivation as the favourite glyph).
    local shadow_d = math.max(halo_w + 2, math.floor(glyph_h * 0.10))
    -- Centre fill is badge_bg, the shared badge-surface colour: white
    -- in day mode, and black in night mode so KOReader's framebuffer
    -- inversion still displays it white. Reused rather than given its
    -- own setting -- the tick is not a read status and does not earn a
    -- colour row of its own.
    local outlined = CoverProgress.buildHaloShadowedGlyphWidget(
        glyph,
        glyph_h,
        halo_w,
        shadow_d, shadow_d,  -- down-right
        colors.border,          -- halo (shared "Border color")
        colors.badge_bg,        -- centre fill
        colors.shadow,          -- shadow (always dark on screen)
        "symbols")
    CoverProgress.registerRecolour(outlined, function(c)
        return { halo = c.border, centre = c.badge_bg, shadow = c.shadow }
    end)
    -- True rendered height (memoized probe): the halo group's synthetic
    -- dimen under-reports the paint footprint, and Font:getFace at size N
    -- paints at ~N*1.35. Width comes from the glyph's nominal size plus the
    -- halo (the icon is square in the face: 21x21 at 24px in the bundled
    -- symbols.ttf).
    local widget_h = CoverProgress.glyphRenderedH(glyph, glyph_h, "symbols")
    return outlined, widget_h
end

-- SpineWidget.downloadedTickTopLeft() -> x, y: the tick on a folder or series
-- stack's cover (mark_downloaded), inset from the top-left as the grid's is
-- from the bottom-right.
function SpineWidget.downloadedTickTopLeft()
    return CARD_BORDER + _barSideMargin(), CARD_BORDER + _barBottomPadding()
end

-- SpineWidget.externalCoverKey(path) -- ScaledCoverCache key for an external
-- cover FILE (a cover the user picked, or one an enricher downloaded), or nil
-- when there is no such file to key on.
--
-- Deliberately not the book's filepath, which is what every other entry in
-- that cache is keyed on. An external cover can be replaced at any time and
-- nothing drops the cover cache when it is -- which was harmless while this
-- path never cached, and would not be now that the cache reaches disk: one
-- writer forgetting to invalidate would pin the old cover across restarts.
-- Folding the file's mtime and size into the key means a replaced cover
-- MISSES rather than needing anyone to remember. The old entry is left to
-- ordinary LRU eviction and the disk sweep.
function SpineWidget.externalCoverKey(path)
    if type(path) ~= "string" or path == "" then return nil end
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok_lfs and lfs) then return nil end
    local a = lfs.attributes(path)
    if type(a) ~= "table" then return nil end
    return string.format("ext:%s:%s:%s", path,
        tostring(a.modification or 0), tostring(a.size or 0))
end

-- SpineWidget.bookAspect(book) -- height/width ratio from BIM's cover_sizetag
-- ("WxH", the ORIGINAL cover pixel size present on every record at layout
-- time, not the lazy cover_bb). Clamped to the cap, with a sanity floor for
-- degenerate metadata; falls back to 2:3 when the tag is missing/unparseable.
-- Shared by the true-aspect shelf grid and hero so their aspect maths agree.
function SpineWidget.bookAspect(book)
    local tag = book and book.cover_sizetag
    if type(tag) == "string" then
        local w, h = tag:match("^(%d+)x(%d+)")
        w, h = tonumber(w), tonumber(h)
        if w and h and w > 0 and h > 0 then
            local a = h / w
            local cap = SpineWidget.coverAspectCap()
            if a > cap then a = cap end
            if a < 0.5 then a = 0.5 end
            return a
        end
    end
    return 1.5
end

-- SpineWidget.trueAspectBoxHeight(box_w, book, max_h) -- the widget-box HEIGHT
-- (self.height) that makes THIS book's inner cover image land at its own
-- aspect for a given box width, clamped to max_h. Centralises the
-- img_w/COVER_CHROME arithmetic so callers don't re-derive it. Used by the
-- plain shelf grid and the hero, where the WIDGET's own box shrinks to the
-- cover's aspect (nothing masks the difference, so the box must actually
-- be that size). Folder/series stacks do NOT use this -- see
-- alignTopCoverHeight below, which sizes the cover IMAGE inside an
-- unchanged box instead.
function SpineWidget.trueAspectBoxHeight(box_w, book, max_h)
    local iw = box_w - SpineWidget.COVER_CHROME
    local h  = math.floor(iw * SpineWidget.bookAspect(book) + 0.5) + SpineWidget.COVER_CHROME
    if max_h and h > max_h then h = max_h end
    return h
end

-- SpineWidget.trueAspectBoxWidth(box_h, book) -- inverse of the above: the box
-- WIDTH that makes the inner image land at the book's aspect for a target box
-- height. Used by the hero to narrow a too-tall cover so it fits the fixed
-- region height without distortion (rather than shrinking every cover).
function SpineWidget.trueAspectBoxWidth(box_h, book)
    local ih = box_h - SpineWidget.COVER_CHROME
    return math.floor(ih / SpineWidget.bookAspect(book) + 0.5) + SpineWidget.COVER_CHROME
end

-- SpineWidget.alignTopCoverHeight(img_w, book, img_h, min_img_h) -- the cover
-- IMAGE height for the folder/series stack path (self.cover_align_top):
-- the book's own aspect at the given width, capped so it never exceeds the
-- (unchanged) card interior, and floored at min_img_h so the peeking zone
-- above the folder cardboard never shows more blank background than the
-- cardboard already covers (min_img_h is the caller's cover_floor,
-- converted from widget-local to img-local -- see _renderCoverAlignTop).
-- Distinct from trueAspectBoxHeight: that one sizes the WIDGET's own box
-- (chrome-inclusive); this sizes the inner image within a box that stays
-- put.
function SpineWidget.alignTopCoverHeight(img_w, book, img_h, min_img_h)
    local h = math.floor(img_w * SpineWidget.bookAspect(book) + 0.5)
    if h > img_h then h = img_h end
    if min_img_h and h < min_img_h then h = min_img_h end
    if h > img_h then h = img_h end
    if h < 1 then h = 1 end
    return h
end


-- repaintOverhangGlyphs(spine, bb)
-- Paint the cover's overhanging status glyphs (the in-progress ribbon and the
-- finished tick hanging below the card, the favourite mark above it) once
-- more, at the positions they were just painted at. Whatever was painted over
-- them since -- a label plate under the cover, the ring erase and flex of the
-- open-cover effect -- ends up beneath them again. The frames stamp their
-- dimen when painted, so a glyph that has not been painted yet has none and
-- is skipped. Tolerant of a spine that recorded no glyphs.
function SpineWidget.repaintOverhangGlyphs(spine, bb)
    local glyphs = spine and spine._overhang_glyph_widgets
    if type(glyphs) ~= "table" then return end
    for _i, gw in ipairs(glyphs) do
        local gd = gw.dimen
        if gd and gd.x and gd.y and gd.w and gd.w > 0 then
            pcall(gw.paintTo, gw, bb, gd.x, gd.y)
        end
    end
end

-- badgeOverhang(card_w, card_h) -> how far the status glyphs (favourite above, the
-- bookmarks and tick below) can reach past a card of that width, at the
-- reader's Cover badge size. For a caller drawing a cover with no room around
-- it, such as a micro-module card that clips to what it returns.
function SpineWidget.badgeOverhang(card_w, card_h)
    return math.ceil(CoverProgress.badgeSize(_glyphSize(_markWidth(card_w, card_h))) * 0.6)
end

-- What a card on the cover shelf stands on, for something that is not a
-- book but sits among them (a shelf module): its card is the slot less
-- SHADOW_OFFSET each way, like a cover's (_cardDimensions), and this is
-- painted behind it -- the selection ring when selected, else the drop
-- shadow, else nothing when the reader turned shadows off. The ring is the
-- covers' own backdrop technique (BorderOverlay), so its inner edge is the
-- card's own rounded edge and no corner shows between them.
SpineWidget.SHADOW_OFFSET = SHADOW_OFFSET
SpineWidget.CARD_RADIUS = CARD_RADIUS
-- bare: the thing has no card (an ornament): just the ring, no fill.
function SpineWidget.cardBackdrop(card_w, card_h, selected, bare)
    if selected then
        return BorderOverlay:new{ width = card_w, height = card_h,
                                  thickness = SELECTED_BORDER, radius = CARD_RADIUS,
                                  ring_only = bare or nil }
    end
    if BookshelfSettings.read("cover_no_shadow", false) == true then return nil end
    return FrameContainer:new{
        bordersize = 0, padding = 0,
        padding_top = SHADOW_OFFSET, padding_left = SHADOW_OFFSET,
        ShadowRect:new{ width = card_w, height = card_h,
                        radius = CARD_RADIUS, exposed = SHADOW_OFFSET },
    }
end

return SpineWidget
