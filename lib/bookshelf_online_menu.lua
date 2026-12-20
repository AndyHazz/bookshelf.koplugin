-- lib/bookshelf_online_menu.lua
-- Bookshelf > Online tools: everything that reaches the internet, in one
-- place. Each row goes online only when it is chosen (nothing here runs on
-- its own): Hardcover, MangaDex, the guide to read offline, the theme pack
-- upload page, author photos, and which sources a book's Search online asks.

local UIManager = require("ui/uimanager")
local _ = require("lib/bookshelf_i18n").gettext

local M = {}

-- items(S) -> the submenu. S is the Settings object (self._bw is the shelf).
function M.items(S)
    local items = {}
    items[#items + 1] = {
        text = _("Hardcover"),
        sub_item_table_func = function() return S:_hardcoverSubItems() end,
    }
    -- A source most readers will not use: one row, its own menu behind it.
    items[#items + 1] = {
        text = _("MangaDex"),
        sub_item_table_func = function()
            return require("lib/bookshelf_mangadex_ui").menuItems()
        end,
        separator = true,
    }
    items[#items + 1] = {
        text = _("Bookshelf guide"),
        help_text = _("Download the user guide from its website and read it on this device, with no connection needed."),
        sub_item_table_func = function() return require("lib/bookshelf_guide").menuItems() end,
    }
    items[#items + 1] = {
        text = _("Browse and install theme packs\xE2\x80\xA6"),
        help_text = _("Shows an address and a QR code. Open it on a phone or computer on the same Wi-Fi to see the theme packs in the shop and send a pack you have downloaded to this device."),
        enabled_func = function()
            local ok, PackInstall = pcall(require, "lib/bookshelf_pack_install")
            return ok and type(PackInstall) == "table" and PackInstall.available
                and PackInstall.available() or false
        end,
        callback = function(touchmenu_instance)
            if touchmenu_instance then UIManager:close(touchmenu_instance) end
            UIManager:nextTick(function()
                require("lib/bookshelf_pack_install").start()
            end)
        end,
    }
    items[#items + 1] = {
        text = _("Find author images online\xE2\x80\xA6"),
        help_text = _("Looks up a photo of every author on your shelves that has no image yet, from Open Library, or Wikipedia when it has none, and saves it in the image library's authors folder. Images you already have are kept. To replace one author's image, long-press the author and choose Find author image online."),
        -- The menu closes first: the pass reports in the shelf's status
        -- line, which the menu would cover.
        callback = function(touchmenu_instance)
            if touchmenu_instance then UIManager:close(touchmenu_instance) end
            UIManager:nextTick(function()
                require("lib/bookshelf_author_images_flow").findAll(S._bw)
            end)
        end,
        separator = true,
    }
    local Sources = require("lib/bookshelf_search_sources")
    items[#items + 1] = {
        text = _("Cover search sources"),
        help_text = _("Where a book's Search online looks for covers. With every source off, Search online is greyed out."),
        sub_item_table_func = function() return Sources.menuItems("cover") end,
    }
    items[#items + 1] = {
        text = _("Description search sources"),
        help_text = _("Where a book's Search online looks for a description. With every source off, Search online is greyed out."),
        sub_item_table_func = function() return Sources.menuItems("description") end,
    }
    return items
end

return M
