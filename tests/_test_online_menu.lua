-- tests/_test_online_menu.lua
-- Bookshelf > Online tools: the rows, in order, and what each one opens.
--
-- Usage (from plugin root): lua tests/_test_online_menu.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local closed, ticks, started, found = 0, {}, 0, nil
package.loaded["ui/uimanager"] = {
    close = function() closed = closed + 1 end,
    nextTick = function(_self, fn) ticks[#ticks + 1] = fn end,
}
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
local available = true
package.loaded["lib/bookshelf_pack_install"] = {
    available = function() return available end,
    start = function(...) started = started + 1; eq(select("#", ...), 0, "no Theme library hooks") end,
}
package.loaded["lib/bookshelf_author_images_flow"] = { findAll = function(bw) found = bw end }
package.loaded["lib/bookshelf_mangadex_ui"] = { menuItems = function() return { "mdx" } end }
package.loaded["lib/bookshelf_search_sources"] = {
    menuItems = function(kind) return { kind } end }
local M = dofile("lib/bookshelf_online_menu.lua")
local S = { _bw = "shelf", _hardcoverSubItems = function() return { "hc" } end }

local function byText(items, text)
    for _i, it in ipairs(items) do if it.text == text then return it end end
end

t.test("the rows, in order", function()
    local items = M.items(S)
    local want = { "Hardcover", "MangaDex", "Bookshelf guide", "Browse and install theme packs\xE2\x80\xA6",
                   "Find author images online\xE2\x80\xA6", "Cover search sources",
                   "Description search sources" }
    eq(#items, #want)
    for i, w in ipairs(want) do eq(items[i].text, w) end
end)

t.test("the guide's own menu goes nowhere until a row is chosen", function()
    local got
    package.loaded["lib/bookshelf_guide"] = { menuItems = function() got = true; return { "guide" } end }
    local row = byText(M.items(S), "Bookshelf guide")
    eq(got, nil, "not even loaded by building the menu")
    eq(row.sub_item_table_func()[1], "guide")
    package.loaded["lib/bookshelf_guide"] = nil
end)

t.test("Hardcover and MangaDex open their own menus", function()
    local items = M.items(S)
    eq(byText(items, "Hardcover").sub_item_table_func()[1], "hc")
    eq(byText(items, "MangaDex").sub_item_table_func()[1], "mdx")
    eq(byText(items, "Cover search sources").sub_item_table_func()[1], "cover")
    eq(byText(items, "Description search sources").sub_item_table_func()[1], "description")
end)

t.test("theme packs: greyed where the upload can't run, else closes the menu and starts it", function()
    local row = byText(M.items(S), "Browse and install theme packs\xE2\x80\xA6")
    available = false; eq(row.enabled_func(), false)
    available = true;  eq(row.enabled_func(), true)
    closed, ticks, started = 0, {}, 0
    row.callback({})
    eq(closed, 1); eq(started, 0, "after the menu has gone")
    ticks[1](); eq(started, 1)
end)

t.test("author images run on the live shelf after the menu closes", function()
    local row = byText(M.items(S), "Find author images online\xE2\x80\xA6")
    closed, ticks, found = 0, {}, nil
    row.callback({})
    eq(closed, 1); ticks[1](); eq(found, "shelf")
end)

t.test("Settings no longer holds MangaDex or author images", function()
    local src = io.open("lib/bookshelf_settings.lua"):read("*a")
    assert(not src:find('text                = _("MangaDex")', 1, true), "MangaDex row still in Settings")
    assert(not src:find('_("Find author images online\\xE2\\x80\\xA6")', 1, true), "author images still in Settings")
end)

t.done()
