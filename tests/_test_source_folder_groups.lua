-- tests/_test_source_folder_groups.lua
-- Issue 512: opt-in fetch-mode source folders that populate `books` render like
-- built-in groups (SeriesStack tile, group display mode, group count badge,
-- fanned ListGroup deck), while plain OPDS nav entries and fetch folders
-- without non-empty `books` stay FolderStack tiles / full-width nav rows.
package.path = "./?.lua;./?/init.lua;" .. package.path

package.loaded["logger"] = { dbg = function() end, info = function() end,
                             warn = function() end, err = function() end }

local STORE = {}
package.loaded["lib/bookshelf_settings_store"] = {
    read       = function(k, d) if STORE[k] == nil then return d end return STORE[k] end,
    save       = function(k, v) STORE[k] = v end,
    delete     = function(k) STORE[k] = nil end,
    isTrue     = function(k) return STORE[k] == true end,
    flush      = function() end,
    generation = function() return 0 end,
}

package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["lib/bookshelf_plural"] = {
    ngettext = function(s, p, n) return n == 1 and s or p end,
}

local function color8(v)
    return { a = v, getColor8 = function(self) return self end }
end
package.loaded["ffi/blitbuffer"] = {
    COLOR_BLACK = color8(0x00), COLOR_WHITE = color8(0xFF),
    gray = function(f) return color8(255 - math.floor(255 * f)) end,
    Color8 = color8,
    new = function() return nil end,
}

local function mkClass(extra)
    local cls = {}
    for k, v in pairs(extra or {}) do cls[k] = v end
    function cls:extend(t)
        t = t or {}
        setmetatable(t, { __index = self })
        t.extend = self.extend
        t.new = self.new
        return t
    end
    function cls:new(o)
        o = o or {}
        setmetatable(o, { __index = self })
        if o.init then o:init() end
        return o
    end
    function cls:getSize() return self.dimen or { w = self.width or 100, h = self.height or 100 } end
    function cls:handleEvent() return false end
    function cls:paintTo() end
    return cls
end

local Widget = mkClass()
package.loaded["ui/widget/widget"] = Widget
package.loaded["ui/widget/container/inputcontainer"] = mkClass()
package.loaded["ui/widget/container/centercontainer"] = mkClass()
package.loaded["ui/widget/container/framecontainer"] = mkClass()
package.loaded["ui/widget/verticalgroup"] = mkClass()
package.loaded["ui/widget/verticalspan"] = mkClass()
package.loaded["ui/widget/horizontalgroup"] = mkClass()
package.loaded["ui/widget/horizontalspan"] = mkClass()
package.loaded["ui/widget/overlapgroup"] = mkClass()
package.loaded["ui/widget/textboxwidget"] = mkClass()
package.loaded["lib/bookshelf_colour_text"] = mkClass()
package.loaded["ui/geometry"] = { new = function(_s, t) return t end }
package.loaded["ui/gesturerange"] = { new = function(_s, t) return t end }
package.loaded["ui/font"] = { getFace = function(_s, f, sz) return { font = f, size = sz } end }
package.loaded["ui/size"] = {
    padding = { tiny = 2, small = 4, default = 8, large = 14, fullscreen = 16 },
    border = { default = 2 },
    margin = { default = 4 },
}
package.loaded["device"] = { screen = {
    scaleBySize = function(_s, n) return n end,
    getSize = function() return { w = 1072, h = 1448 } end,
} }

package.loaded["lib/bookshelf_space"] = {
    px = function(n) return n end,
    padding = { tiny = 2, small = 4, default = 8, large = 14, fullscreen = 16 },
    border = { default = 2 },
    margin = { default = 4 },
    font = { tiny = 12, small = 14, default = 16, large = 20 },
}
package.loaded["lib/bookshelf_fonts"] = {
    getFace = function(_n, sz) return { face = "noto", size = sz } end,
    uiFace = function(sz) return { face = "noto", size = sz } end,
}
package.loaded["lib/bookshelf_gettime"] = function() return 0 end
package.loaded["lib/bookshelf_cover_progress"] = {
    resolvedColors = function() return { border = color8(0x00), ink = color8(0x00), panel_bg = color8(0xFF) } end,
}
package.loaded["lib/bookshelf_cover_label"] = {
    groupMode = function() return nil end,
    takeStats = function() return { hits = 0, misses = 0 } end,
}
package.loaded["lib/bookshelf_wallpaper"] = {
    isShowing = function() return false end,
    ground = function() return nil end,
}

package.loaded["lib/bookshelf_folder_card"] = { SHADOW_OFFSET = 8 }
package.loaded["lib/bookshelf_spine_widget"] = mkClass({
    CARD_RADIUS = 8,
    SHADOW_OFFSET = 8,
    shadowGray = function() return color8(0x26) end,
    fallbackBgs = function() return color8(0xEB), color8(0xFF) end,
    coverAspectCap = function() return 1.65 end,
    wantsDownloadedMark = function() return false end,
    repaintOverhangGlyphs = function() end,
})

local PROGRESS = {}
local FOLDER_PATHS = {}
package.loaded["lib/bookshelf_book_repository"] = {
    folderPaths = function(p) return FOLDER_PATHS[p] or {} end,
    readProgress = function(fp)
        local p = PROGRESS[fp]
        if not p then return nil, nil end
        return p.pct, p.status
    end,
    buildBookMeta = function(fp) return { filepath = fp } end,
    getCoverBB = function() return nil end,
    folderHasCover = function() return false end,
}

-- Spy widgets so tests can inspect whether SeriesStack or FolderStack was
-- chosen and what props / callbacks were passed in both Group.tile and ShelfRow.
local BUILT = {}
local function spyStack(kind_tag)
    local cls = mkClass()
    function cls:new(o)
        o = o or {}
        o._widget_class = kind_tag
        BUILT[#BUILT + 1] = o
        setmetatable(o, { __index = self })
        return o
    end
    return cls
end
package.loaded["lib/bookshelf_series_stack"] = spyStack("SeriesStack")
package.loaded["lib/bookshelf_folder_stack"] = spyStack("FolderStack")

local helpers = dofile("tests/_helpers.lua")
local t, eq   = helpers.runner(), helpers.eq

local Sources      = require("lib/bookshelf_sources")
local StackDisplay = require("lib/bookshelf_stack_display")
local Group        = require("lib/bookshelf_list_group")
local ShelfRow     = require("lib/bookshelf_shelf_row")

local function reset()
    for k in pairs(STORE) do STORE[k] = nil end
    for k in pairs(PROGRESS) do PROGRESS[k] = nil end
    for k in pairs(FOLDER_PATHS) do FOLDER_PATHS[k] = nil end
    BUILT = {}
    Sources._reset()
end

local function makeSourceGroup(over)
    local b1 = { title = "Vol 1", author = "Urasawa", filepath = "/demo/v1.cbz", source_kind = "demo" }
    local b2 = { title = "Vol 2", author = "Urasawa", filepath = "/demo/v2.cbz", source_kind = "demo" }
    local b3 = { title = "Vol 3", author = "Urasawa", filepath = "/demo/v3.cbz", source_kind = "demo" }
    local item = {
        kind         = "opds_nav",
        is_opds_nav  = true,
        source_nav   = true,
        source_kind  = "demo",
        label        = "Pluto",
        title        = "Pluto",
        stack_author = "Urasawa",
        filepath     = "demo://series/pluto",
        drill        = { id = "pluto" },
        books        = { b1, b2, b3 },
    }
    for k, v in pairs(over or {}) do item[k] = v end
    return item
end

local function selectionOf(...)
    local set = {}
    for _, fp in ipairs({ ... }) do set[fp] = true end
    return {
        isActive = function() return true end,
        contains = function(_s, fp) return set[fp] == true end,
    }
end

-- ── Positive invariants ────────────────────────────────────────────────────

t.test("Sources.fetch keeps drill/source_nav and stamps source_kind on folder books", function()
    reset()
    local ok, why = Sources.register("demo", {
        api = Sources.API,
        label = function() return "Demo" end,
        available = function() return true end,
        fetch = function()
            return {
                {
                    is_folder = true,
                    title     = "Monster",
                    label     = "Monster",
                    filepath  = "demo://series/monster",
                    drill     = { id = "monster" },
                    books     = {
                        { title = "Vol 1", filepath = "demo://book/1" },
                        { title = "Vol 2", filepath = "demo://book/2" },
                    },
                },
            }
        end,
    })
    assert(ok, "source registration succeeded: " .. tostring(why))
    local items = Sources.fetch("demo", { kind = "demo" })
    eq(#items, 1)
    local item = items[1]
    eq(item.kind, "opds_nav")
    eq(item.is_opds_nav, true)
    eq(item.source_nav, true)
    eq(item.drill.id, "monster")
    eq(#item.books, 2)
    eq(item.books[1].source_kind, "demo")
    eq(item.books[2].source_kind, "demo")
    assert(type(StackDisplay.isSourceGroup) == "function", "StackDisplay.isSourceGroup exposed")
    eq(StackDisplay.isSourceGroup(item), true)
end)

t.test("StackDisplay treats fetch folders with books like built-in groups", function()
    reset()
    local sg = makeSourceGroup()
    local genre = { kind = "genre", label = "Pluto", series_name = "Pluto", stack_author = "Urasawa", books = sg.books }

    local label_sets = {
        { name = "nil",         val = nil },
        { name = "books_false", val = { books = false } },
        { name = "grp_author",  val = { books = false, groups = "author" } },
    }
    for _, mode in ipairs({ StackDisplay.DIVIDER, StackDisplay.RIBBON, StackDisplay.TEXT,
                            StackDisplay.STACK, StackDisplay.COLLAGE }) do
        for _, ls in ipairs(label_sets) do
            eq(StackDisplay.itemDrawsExternalLabel(sg, mode, ls.val),
               StackDisplay.itemDrawsExternalLabel(genre, mode, ls.val),
               "itemDrawsExternalLabel mismatch in " .. mode .. " labels=" .. ls.name)
        end
    end

    local sg_lbl, sg_ext = StackDisplay.groupLabel(StackDisplay.STACK, sg, sg.label, nil)
    local g_lbl,  g_ext  = StackDisplay.groupLabel(StackDisplay.STACK, genre, genre.label, nil)
    eq(sg_lbl, g_lbl)
    eq(sg_ext, g_ext)

    local sg_div, sg_div_ext = StackDisplay.groupLabel(StackDisplay.DIVIDER, sg, sg.label, "author")
    local g_div,  g_div_ext  = StackDisplay.groupLabel(StackDisplay.DIVIDER, genre, genre.label, "author")
    eq(sg_div, g_div)
    eq(sg_div_ext, g_div_ext)
end)

t.test("ListGroup treats fetch folders with books as SeriesStack rows with fanned deck and group counts", function()
    reset()
    local sg = makeSourceGroup({ nav_item_count = 99 })

    -- Not full-width: list row deals the fanned deck next to the tile.
    eq(Group.fillsRow(sg), false)
    eq(#Group.deckBooks(sg), 3)
    eq(Group.deckBooks(sg)[1].filepath, "/demo/v1.cbz")

    -- Follows group badge mode (default "groups"), ignores nav_item_count.
    eq(Group.countText(sg, nil), "3 books")

    -- Selection fraction & finished counts both work from sg.books.
    eq(Group.countText(sg, selectionOf("/demo/v1.cbz", "/demo/v3.cbz")), "2 of 3 selected")

    STORE["stack_count_badge_format"] = "finished_total"
    PROGRESS["/demo/v2.cbz"] = { status = "finished" }
    eq(Group.countText(sg, nil), "1 of 3 finished")

    -- Group.tile selects SeriesStack (not FolderStack) with chip's group_display.
    local tile = Group.tile(sg, 240, 400, { group_display = StackDisplay.COLLAGE })
    assert(tile, "Group.tile returned widget")
    eq(tile._widget_class, "SeriesStack")
    eq(tile.display_mode, StackDisplay.COLLAGE)
    eq(tile.series, sg)
end)

t.test("ShelfRow renders fetch folders with books as SeriesStack with opds_nav callbacks and group badges", function()
    reset()
    local sg = makeSourceGroup()
    PROGRESS["/demo/v1.cbz"] = { status = "finished" }
    STORE["stack_count_badge_format"] = "finished_total"

    local tap_cb  = function() return true end
    local hold_cb = function() return true end

    local _row = ShelfRow.new{
        width           = 900,
        items           = { sg },
        group_display   = StackDisplay.STACK,
        on_opds_nav_tap = tap_cb,
        on_opds_nav_hold = hold_cb,
    }
    eq(#BUILT, 1)
    local t1 = BUILT[1]
    eq(t1._widget_class, "SeriesStack")
    eq(t1.display_mode, StackDisplay.STACK)
    eq(t1.series, sg)
    eq(t1.on_tap, tap_cb)
    eq(t1.on_hold, hold_cb)
    eq(t1.show_count_badge, true)
    eq(t1.finished_count, 1)

    -- Selection mode wires partial_count & is_bulk_selected.
    BUILT = {}
    local _row_sel = ShelfRow.new{
        width           = 900,
        items           = { sg },
        group_display   = StackDisplay.RIBBON,
        on_opds_nav_tap = tap_cb,
        selection       = selectionOf("/demo/v1.cbz", "/demo/v2.cbz"),
    }
    eq(#BUILT, 1)
    local t2 = BUILT[1]
    eq(t2._widget_class, "SeriesStack")
    eq(t2.display_mode, StackDisplay.RIBBON)
    eq(t2.is_selected, true)
    eq(t2.is_bulk_selected, true)
    eq(t2.selected_count, 2)
    eq(t2.finished_count, nil, "finished count skipped during selection")
end)

t.test("ShelfRow in show_titles mode passes external label when group_display draws one", function()
    reset()
    local sg = makeSourceGroup({ label = "Pluto" })
    local row = ShelfRow.new{
        width           = 900,
        items           = { sg },
        show_titles     = true,
        label_mode      = "title",
        group_display   = StackDisplay.STACK,
        on_opds_nav_tap = function() return true end,
    }
    eq(BUILT[1]._widget_class, "SeriesStack")
    -- InputContainer child [1] is VerticalGroup; inside it are [1]=SeriesStack, [2]=span, [3]=TextWidget.
    local vg = row[1] and row[1][1]
    local found_label = false
    for _, child in ipairs(vg or {}) do
        if type(child) == "table" and child.text == "Pluto" then
            found_label = true
        end
    end
    assert(found_label, "expected external label 'Pluto' under SeriesStack tile")
end)

t.test("preview-subset source folders honour explicit book_count / finished_count without ignoring fallback", function()
    reset()
    STORE["stack_count_badge_format"] = "finished_total"
    local preview = makeSourceGroup({
        books = {
            { title = "Vol 1", filepath = "/demo/v1.cbz", source_kind = "demo" },
            { title = "Vol 2", filepath = "/demo/v2.cbz", source_kind = "demo" },
        },
        book_count     = 42,
        finished_count = 10,
    })

    eq(Group.countText(preview, nil), "10 of 42 finished")
    STORE["stack_count_badge_format"] = "total"
    eq(Group.countText(preview, nil), "42 books")

    STORE["stack_count_badge_format"] = "finished_total"
    BUILT = {}
    ShelfRow.new{
        width           = 900,
        items           = { preview },
        group_display   = StackDisplay.STACK,
        on_opds_nav_tap = function() return true end,
    }
    eq(#BUILT, 1)
    eq(BUILT[1]._widget_class, "SeriesStack")
    eq(BUILT[1].book_count, 42)
    eq(BUILT[1].finished_count, 10)
    eq(BUILT[1].finished_total, 42)

    -- Without explicit book_count / finished_count, falls back to #books and Repo.readProgress.
    local plain_group = makeSourceGroup()
    PROGRESS["/demo/v1.cbz"] = { status = "finished" }
    eq(Group.countText(plain_group, nil), "1 of 3 finished")
    STORE["stack_count_badge_format"] = "total"
    eq(Group.countText(plain_group, nil), "3 books")
end)

-- ── Negative / non-regression invariants ───────────────────────────────────

t.test("plain OPDS nav and fetch folders without non-empty books keep FolderStack and full-width nav behavior", function()
    reset()
    local plain_opds = {
        kind = "opds_nav", is_opds_nav = true,
        label = "All Books", filepath = "opds://all", nav_item_count = 9,
    }
    local no_books = {
        kind = "opds_nav", is_opds_nav = true, source_nav = true,
        label = "Recent", filepath = "demo://recent", cover_image_path = "/c/recent.jpg",
    }
    local empty_books = {
        kind = "opds_nav", is_opds_nav = true, source_nav = true,
        label = "Empty", filepath = "demo://empty", books = {},
    }

    for _, item in ipairs({ plain_opds, no_books, empty_books }) do
        eq(StackDisplay.isSourceGroup(item), false)
        eq(Group.fillsRow(item), true)
        eq(#Group.deckBooks(item), 0)
        eq(StackDisplay.itemDrawsExternalLabel(item, StackDisplay.DIVIDER, { groups = "author" }), false)
        eq(StackDisplay.itemDrawsExternalLabel(item, StackDisplay.STACK, nil), false)
        eq(StackDisplay.groupLabel(StackDisplay.DIVIDER, item, item.label, "author"), nil)

        BUILT = {}
        local tile = Group.tile(item, 240, 400, { group_display = StackDisplay.COLLAGE })
        assert(tile, "FolderStack tile built")
        eq(tile._widget_class, "FolderStack")
        eq(tile.display_mode, StackDisplay.TEXT)

        BUILT = {}
        ShelfRow.new{
            width           = 900,
            items           = { item },
            group_display   = StackDisplay.COLLAGE,
            on_opds_nav_tap = function() return true end,
        }
        eq(#BUILT, 1)
        eq(BUILT[1]._widget_class, "FolderStack")
    end

    -- OPDS nav countText still uses nav_item_count when non-group.
    eq(Group.countText(plain_opds, nil), "9 books")
    eq(Group.countText(no_books, nil), nil)
    eq(Group.countText(empty_books, nil), nil)
end)

t.test("built-in genre and local folder groups remain unchanged", function()
    reset()
    FOLDER_PATHS["/local/dir"] = { "/local/dir/1.epub", "/local/dir/2.epub" }
    local genre = {
        kind = "genre", label = "Sci-Fi", series_name = "Sci-Fi",
        books = { { filepath = "/a.epub" }, { filepath = "/b.epub" } },
    }
    local folder = { kind = "folder", path = "/local/dir", label = "Dir" }

    eq(StackDisplay.isSourceGroup(genre), false)
    eq(StackDisplay.isSourceGroup(folder), false)
    eq(Group.fillsRow(genre), false)
    eq(Group.fillsRow(folder), false)

    BUILT = {}
    local g_tile = Group.tile(genre, 240, 400, { group_display = StackDisplay.COLLAGE })
    eq(g_tile._widget_class, "SeriesStack")
    eq(g_tile.display_mode, StackDisplay.COLLAGE)

    BUILT = {}
    local f_tile = Group.tile(folder, 240, 400, { group_display = StackDisplay.COLLAGE })
    eq(f_tile._widget_class, "FolderStack")
    eq(f_tile.display_mode, StackDisplay.COLLAGE)
end)

t.done()
