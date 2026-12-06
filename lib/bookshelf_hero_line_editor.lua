-- bookshelf_hero_line_editor.lua
-- The hero card's half of the line editor: which region is being edited,
-- where its value lives, and what "live preview" means for a hero.
--
-- Everything ELSE -- the dialog, the draft, the font picker, the size nudge,
-- the bold / case / alignment controls, the token and icon pickers, Save and
-- Cancel -- is lib/bookshelf_line_editor.lua, which list view uses too. This
-- file is the adapter that says "the thing being edited is Regions[key]".
--
-- The public surface is unchanged from when the whole editor lived here:
-- show(), plus showFontPicker / showSizeNudge / hideParentMenu, which several
-- settings surfaces call directly. They are re-exported rather than moved so
-- no call site had to change.

local Regions   = require("lib/bookshelf_hero_regions")
local HeroBar   = require("lib/bookshelf_hero_bar")
local Editor    = require("lib/bookshelf_line_editor")
local _         = require("lib/bookshelf_i18n").gettext

local LineEditor = {}

-- show(region_key, bw, settings_module, touchmenu_instance)
--   region_key        — one of Regions.ORDER
--   bw                — live BookshelfWidget (live preview target). May be nil.
--   settings_module   — Settings handle (for the token picker).
--   touchmenu_instance — the FM TouchMenu we were launched from. The editor
--                       hides it on open so the user can see the live hero,
--                       and re-shows it on Save/Cancel.
function LineEditor.show(region_key, bw, settings_module, touchmenu_instance)
    local UIManager = require("ui/uimanager")
    local snapshot = Regions.snapshot(region_key)
    local current  = Regions.read()[region_key]

    -- The status line on the expanded shelf's strip or over the micro modules
    -- (bw:_statusOnStrip) is not in a hero card: there is no right column to
    -- swap, and its height is part of the layout, so a bigger font has to
    -- move what is under it. There the draft is previewed through
    -- Regions.preview and the shelf rebuilt; the rebuild waits for the taps
    -- to pause, as the size pages' previews do (one per tap queued taps
    -- behind it on a PW5). Before, the preview swapped a hero card that was
    -- not on screen and nothing changed until the next rebuild, Save
    -- included (maintainer).
    local function onStrip()
        return region_key == "status" and bw ~= nil and bw._statusOnStrip ~= nil
            and bw:_statusOnStrip() and bw._rebuild ~= nil
    end
    local function rebuildStrip()
        if bw and bw._rebuild then
            bw:_rebuild()
            UIManager:setDirty(bw, "ui")
        end
    end
    local function settleStrip(rebuild)
        UIManager:unschedule(rebuildStrip)
        Regions.preview(nil)
        if rebuild then rebuildStrip() end
    end

    -- Build a fully-populated regions table for the renderer: the inactive
    -- regions come from Regions.read() (i.e. stored values), the active region
    -- is the current draft. No settings write happens here.
    local function preview(draft)
        if onStrip() then
            local copy = {}
            for k, v in pairs(draft) do copy[k] = v end
            Regions.preview(region_key, copy)
            UIManager:unschedule(rebuildStrip)
            UIManager:scheduleIn(0.35, rebuildStrip)
            return
        end
        if not (bw and bw._swapHeroRightColumnInPlace) then return end
        local regions = Regions.read()
        regions[region_key] = draft
        bw:_swapHeroRightColumnInPlace(regions)
    end

    Editor.edit{
        title    = _(Regions.LABELS[region_key] or region_key),
        line     = current,
        defaults = Regions.DEFAULTS[region_key],
        -- Description has no case toggle (would be hostile on a long blurb).
        uppercase  = region_key ~= "description",
        -- Description is the only region rendered through a TextBoxWidget that
        -- can honour KOReader's justified flag, so it is the only one whose
        -- alignment cycle offers Justify. The hero card translates that state
        -- back to justified = true with left alignment (mirrored to right for
        -- RTL paragraphs by TextBoxWidget itself).
        justify    = region_key == "description",
        -- Only the progress region carries a bar.
        bar        = region_key == "progress",
        bar_styles = HeroBar.availableStyles,
        settings_module    = settings_module,
        touchmenu_instance = touchmenu_instance,
        on_preview = preview,
        on_save    = function(draft)
            local strip = onStrip()
            Regions.write(region_key, draft)
            -- The strip shows what was saved now, not at the next rebuild.
            if strip then settleStrip(true) end
        end,
        -- Nothing was written, so this only has to undo the preview. It
        -- restores the snapshot as well, as a safety net in case another
        -- surface wrote to this region while the editor was open.
        on_cancel  = function()
            local strip = onStrip()
            Regions.restore(region_key, snapshot)
            if strip then
                settleStrip(true)
            elseif bw and bw._swapHeroRightColumnInPlace then
                bw:_swapHeroRightColumnInPlace(Regions.read())
            end
        end,
    }
end

-- Re-exported: the Bookshelf UI font picker in settings, the tags-region
-- submenu's font-size nudge (#99), and several dialogs that hide their parent
-- menu all reach for these by this name.
LineEditor.showFontPicker = Editor.showFontPicker
LineEditor.showSizeNudge  = Editor.showSizeNudge
LineEditor.hideParentMenu = Editor.hideParentMenu

return LineEditor
