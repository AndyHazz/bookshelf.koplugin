-- tests/_test_search_sources.lua
-- Online tools > Cover / Description search sources: each source on or off,
-- every one on until a reader says otherwise. All off is allowed: a book's
-- Search online is then greyed out (anyOn).
--
-- Usage (from plugin root): lua tests/_test_search_sources.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local data, flushes = {}, 0
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(k) return data[k] end,
    save = function(k, v) data[k] = v end,
    delete = function(k) data[k] = nil end,
    flush = function() flushes = flushes + 1 end,
}
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
local shown = {}
package.loaded["ui/uimanager"] = { show = function(_self, w) shown[#shown + 1] = w end }
package.loaded["ui/widget/infomessage"] = { new = function(_self, o) return o end }
local S = dofile("lib/bookshelf_search_sources.lua")

t.test("every source is on for a reader who never opened the menu", function()
    data = {}
    for _i, kind in ipairs({ "cover", "description" }) do
        for _j, s in ipairs(S.list(kind)) do eq(S.isOn(kind, s.id), true, kind .. " " .. s.id) end
    end
    eq(#S.list("cover"), 5); eq(#S.list("description"), 3)
    eq(S.list("cover")[1].id, "apple", "Apple first, as the search runs")
end)

t.test("off is stored as the set turned off, and on again leaves nothing behind", function()
    data, flushes = {}, 0
    eq(S.set("cover", "wikidata", false), true)
    eq(S.isOn("cover", "wikidata"), false)
    eq(S.isOn("description", "google"), true, "the other list is separate")
    eq(data.cover_sources_off.wikidata, true)
    eq(S.set("cover", "wikidata", true), true)
    eq(data.cover_sources_off, nil, "no empty table left in the settings")
    eq(flushes, 2, "each change is flushed")
end)

t.test("every source can be turned off, and anyOn says when none is left", function()
    data = {}
    eq(S.anyOn("description"), true)
    eq(S.set("description", "apple", false), true)
    eq(S.set("description", "google", false), true)
    eq(S.anyOn("description"), true)
    eq(S.set("description", "open_library", false), true, "the last one goes too")
    eq(S.isOn("description", "open_library"), false)
    eq(S.countOn("description"), 0)
    eq(S.anyOn("description"), false)
    eq(S.anyOn("cover"), true, "the other list is separate")
end)

t.test("the menu ticks follow the setting, with no note when the last goes off", function()
    data, shown = {}, {}
    local rows = S.menuItems("description")
    eq(#rows, 3); eq(rows[2].text, "Google Books")
    rows[1].callback(); rows[2].callback(); rows[3].callback()
    eq(rows[1].checked_func(), false); eq(rows[2].checked_func(), false)
    eq(rows[3].checked_func(), false)
    eq(#shown, 0)
end)

t.test("an unreadable store reads as every source on", function()
    package.loaded["lib/bookshelf_settings_store"].read = function() error("boom") end
    eq(S.isOn("cover", "apple"), true)
end)

t.done()
