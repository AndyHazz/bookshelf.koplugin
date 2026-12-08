-- tests/_test_search_dialog_sources.lua
-- The library search dialog on any shelf: a registered source that can search
-- from anywhere (MangaDex, while it is on) adds its own button, so it can be
-- searched without a shelf of it. The library keeps the Enter key.
-- Run from the plugin root: lua tests/_test_search_dialog_sources.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local src = io.open("lib/bookshelf_widget.lua"):read("*a")
local body = src:match("\nfunction BookshelfWidget:_openSearchDialog%(prefill%)\n(.-)\nend\n")

local shown, closed
local function method(ids, specs)
    assert(body, "BookshelfWidget:_openSearchDialog(prefill) is missing")
    local Sources = {
        searchAnywhereIds = function() return ids end,
        get = function(id) return specs[id] end,
        call = function(spec, name, ...)
            local f = spec and spec[name]
            if type(f) ~= "function" then return false end
            return pcall(f, ...)
        end,
    }
    local env = setmetatable({
        _ = function(s) return s end,
        UIManager = { show = function(_s, d) shown = d end, close = function(_s, d) closed = d end },
        BookshelfSettings = { read = function() return nil end },
        require = function(name)
            if name == "ui/widget/inputdialog" then
                return { new = function(_s, o)
                    o.getInputText = function(self) return self.text_now end
                    o.onShowKeyboard = function() end
                    return o
                end }
            end
            if name == "lib/bookshelf_sources" then return Sources end
            return require(name)
        end,
    }, { __index = _G })
    return assert(load("return function(self, prefill)\n" .. body .. "\nend", "search", "t", env))()
end

local function find(dlg, text)
    for _r, row in ipairs(dlg.buttons) do
        for _b, b in ipairs(row) do if b.text == text then return b end end
    end
end

local function shelf()
    local s = { searched = nil }
    s._searchAndDrill = function(self, q) self.searched = q end
    return s
end

t.test("no source to offer: the library search as it was", function()
    shown = nil
    local s = shelf()
    method({}, {})(s, "dune")
    eq(shown.title, "Search library")
    eq(shown.input, "dune")
    eq(#shown.buttons, 1)
    local b = find(shown, "Search")
    assert(b and b.is_enter_default, "Search keeps Enter")
    shown.text_now = "dune"
    b.callback()
    eq(s.searched, "dune")
end)

t.test("MangaDex on: its own button, the library keeps Enter", function()
    shown = nil
    local asked
    local specs = { mangadex = {
        search_anywhere_text = function() return "Search MangaDex" end,
        search_anywhere = function(q, ctx) asked = { q = q, w = ctx.widget }; return true end,
    } }
    local s = shelf()
    method({ "mangadex" }, specs)(s)
    eq(shown.title, "Search")
    local lib = find(shown, "Search my library")
    assert(lib and lib.is_enter_default, "the library keeps Enter")
    local md = find(shown, "Search MangaDex")
    assert(md and not md.is_enter_default, "MangaDex has its own button")
    shown.text_now = "  berserk "
    md.callback()
    eq(asked.q, "berserk", "trimmed")
    assert(asked.w == s, "the shelf on screen")
    eq(s.searched, nil, "not the library")
    assert(closed == shown, "the dialog closes")
end)

t.test("an empty query searches nothing", function()
    shown = nil
    local asked = false
    local specs = { mangadex = {
        search_anywhere_text = function() return "Search MangaDex" end,
        search_anywhere = function() asked = true end,
    } }
    method({ "mangadex" }, specs)(shelf())
    shown.text_now = "   "
    find(shown, "Search MangaDex").callback()
    eq(asked, false)
end)

t.test("a source whose button text fails is left out", function()
    shown = nil
    local specs = { broken = { search_anywhere_text = function() error("boom") end,
                               search_anywhere = function() end } }
    method({ "broken" }, specs)(shelf())
    eq(shown.title, "Search library")
    eq(#shown.buttons, 1)
end)

t.done()
