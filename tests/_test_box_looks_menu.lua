-- The series hold menu's Box style and Box colors rows (series box looks).
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local F = dofile("tests/_binding_fixture.lua")
local Store = package.loaded["lib/bookshelf_settings_store"]
Store.saveDeferred = function(k, v) F.settings[k] = v end
Store.flushPending = function() F.flushes = F.flushes + 1 end
local Shelf = F.configure(require("lib/bookshelf_spine_shelf"))
local BoxLooks = require("lib/bookshelf_box_looks")
local Boxes = require("lib/bookshelf_series_boxes")
-- Lay flat boxes are off in the release (FLAT_BOXES); these test them
-- as they will be when they come back.
Boxes.FLAT_BOXES = true

local function groupMenu(opts)
    local src = F.source("lib/bookshelf_widget.lua")
    local state = { rebuilds = 0, refreshes = 0, dirty = {}, closed = 0 }
    local tab = { id = "main", series_boxes = opts.boxes }
    local mocks = {
        ["lib/bookshelf_page_dialog"] = { show = function(spec)
            state.spec = spec
            state.dialog = { refresh = function() state.refreshes = state.refreshes + 1 end }
            return state.dialog
        end },
        ["lib/bookshelf_image_source"] = {
            getStackImageOverride = function() end, resolveStackImage = function() end,
            getFolderImageOverride = function() end, resolveFolderImage = function() end,
        },
        ["lib/bookshelf_author_images"] = { isPlaceholder = function() return true end },
        ["lib/bookshelf_tab_model"] = { getById = function() return tab end },
        ["lib/bookshelf_settings"] = { _pickColorPair = function(self, ...)
            state.pick = { self = self, args = { n = select("#", ...), ... } }
        end },
    }
    local env = {
        require = function(name) return mocks[name] or require(name) end,
        _ = function(s) return s end,
        T = function(s, a, b) return (s:gsub("%%1", tostring(a)):gsub("%%2", tostring(b))) end,
        GROUP_KINDS = { series = { source_id_field = "series_name" },
            author = { source_id_field = "series_name" } },
        ViewMode = require("lib/bookshelf_view_mode"), Focus = require("lib/bookshelf_focus"),
        BFont = { getFace = function() return {} end },
        UIManager = {
            show = function() end,
            close = function() state.closed = state.closed + 1 end,
            setDirty = function(_, w, refresh)
                eq(refresh, "ui"); state.dirty[w] = (state.dirty[w] or 0) + 1
            end,
        },
    }
    local function method(name, args)
        local body = assert(src:match("function BookshelfWidget:" .. name .. "%([^\n]*%)\n(.-)\nend"))
        return F.compile("return function(self" .. args .. ")\n" .. body .. "\nend", env)()
    end
    local w = {
        chip = "main",
        _selection = { stackState = function() return "none" end, contains = function() return false end },
        _resolveStackPaths = function() return {} end,
        _viewMode = function() return opts.mode end, _isSpineMode = method("_isSpineMode", ""),
        _seriesBoxesEnabled = method("_seriesBoxesEnabled", ""),
        _opdsEffectiveTab = function() return nil end,
        _rebuild = function() state.rebuilds = state.rebuilds + 1 end,
    }
    local first = { filepath = "/l/one.epub", title = "One", has_cover = false, series_name = "Saga" }
    method("_openGroupMenu", ", group, kind")(w, { series_name = "Saga", path = "/l",
        first_book = first, books = { first } }, opts.kind or "series")
    state.widget = w
    function state.block(btype, label)
        for _i, b in ipairs(state.spec.page().blocks) do
            if b.type == btype and (b.label == label or b.text == label) then return b end
        end
    end
    return state
end

local function reset() F.settings.series_box_looks = nil end

t.test("rows show with boxes on in Spines", function()
    reset()
    local s = groupMenu({ mode = "spines", boxes = true })
    local seg = assert(s.block("segmented", "Box style"), "no Box style row")
    local keys = {}
    for i, it in ipairs(seg.items) do keys[i] = it.key .. "=" .. it.label end
    eq(table.concat(keys, " "),
        "follow=Same as shelf cover=Cover plain=Plain spines=Spines flat=Lay flat")
    eq(seg.active, "follow")
    assert(s.block("option", "Box colors\xE2\x80\xA6"), "no Box colors row")
    -- One hint for the whole section.
    local hints = 0
    for _i, b in ipairs(s.spec.page().blocks) do if b.type == "hint" then hints = hints + 1 end end
    eq(hints, 1)
end)

t.test("rows absent when Series boxes off or not Spines", function()
    reset()
    for _i, c in ipairs({ { mode = "spines", boxes = nil }, { mode = "covers", boxes = true },
            { mode = "list", boxes = true }, { mode = "spines", boxes = true, kind = "author" } }) do
        local s = groupMenu(c)
        eq(s.block("segmented", "Box style"), nil)
        eq(s.block("option", "Box colors\xE2\x80\xA6"), nil)
    end
end)

t.test("style pick stores and rebuilds", function()
    reset()
    local s = groupMenu({ mode = "spines", boxes = "spines" })
    s.block("segmented", "Box style").on_pick("flat")
    eq(BoxLooks.style("Saga"), "flat")
    eq(s.rebuilds, 1); eq(s.refreshes, 1); eq(s.dirty[s.widget], 1)
    eq(s.block("segmented", "Box style").active, "flat")
    s.block("segmented", "Box style").on_pick("flat")
    eq(s.rebuilds, 1)
    s.block("segmented", "Box style").on_pick("follow")
    eq(BoxLooks.style("Saga"), nil)
    eq(s.rebuilds, 2); eq(s.closed, 0)
end)

t.test("colors row opens the pair picker with the box store and sample", function()
    reset()
    local s = groupMenu({ mode = "spines", boxes = true })
    s.block("option", "Box colors\xE2\x80\xA6").callback()
    local p = assert(s.pick, "picker not opened")
    -- The page closes so the shelf shows the box change behind the picker.
    eq(s.closed, 1)
    local pair, title, tmi, refresh, anchor, store = (table.unpack or unpack)(p.args, 1, p.args.n)
    eq(title, "Box colors"); eq(tmi, nil); eq(anchor, nil)
    eq(pair.sample, "Saga"); eq(pair.start, "bg")
    eq(pair.bg.raw_key, "bg"); eq(pair.fg.raw_key, "fg"); eq(pair.fg.auto, true)
    -- Unset: the board the box paints by day, and the box's own ink.
    local look = Shelf.shownLook({ filepath = "/l/one.epub", has_cover = false })
    local b = Shelf.boardColor(look, false)
    eq(pair.bg.default_hex, string.format("#%02X%02X%02X", b.r, b.g, b.b))
    local i = Boxes.nameInk(false)
    eq(pair.fg.default_hex, string.format("#%02X%02X%02X", i.r, i.g, i.b))
    -- The store is the series' own.
    store.partSave("bg", { hex = "#2E5E4E" })
    eq(BoxLooks.colors("Saga").hex, "#2E5E4E")
    refresh()
    eq(s.rebuilds, 1); eq(s.dirty[s.widget], 1)
end)

t.done()
