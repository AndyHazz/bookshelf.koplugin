-- tests/_test_series_badge.lua
-- lib/bookshelf_series_badge: the text of a cover's series-number pill.
-- "#4" for any book; "Vol. 4" / "Ch. 153" for a MangaDex volume or chapter,
-- remote or downloaded. The space a translation puts next to the number
-- becomes a hair space, whatever its word order.
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local HAIR = "\xE2\x80\x8A"
local translations = {}
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return translations[s] or s end }
package.loaded["ffi/util"] = { template = function(s, ...)
    local a = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
end }
-- The download index, by path; nil until a test loads it.
package.loaded["lib/bookshelf_mangadex_store"] = nil

local Badge = require("lib/bookshelf_series_badge")

t.test("a regular book keeps #N", function()
    eq(Badge.text({ series_num = "4", filepath = "/books/a.epub" }), "#" .. HAIR .. "4")
    eq(Badge.text({ series_num = 2.5 }), "#" .. HAIR .. "2.5")
end)

t.test("a MangaDex volume reads Vol. N, a chapter Ch. N", function()
    eq(Badge.text({ series_num = "4", md_volume_book = true }), "Vol." .. HAIR .. "4")
    eq(Badge.text({ series_num = "153", md_chapter = "abc" }), "Ch." .. HAIR .. "153")
    eq(Badge.text({ series_num = "152.5", md_chapter = "abc" }), "Ch." .. HAIR .. "152.5")
end)

t.test("downloaded books are known by the download index, once it is loaded", function()
    local Store = { downloads = {}, volumeByPath = function(_p) return nil end,
                    downloadByPath = function(_p) return nil end }
    function Store.volumeByPath(p) if p == "/m/v.cbz" then return "k", {} end end
    function Store.downloadByPath(p) if p == "/m/c.cbz" then return "id", {} end end
    package.loaded["lib/bookshelf_mangadex_store"] = Store
    eq(Badge.text({ series_num = "3", filepath = "/m/v.cbz" }), "Vol." .. HAIR .. "3")
    eq(Badge.text({ series_num = "20", filepath = "/m/c.cbz" }), "Ch." .. HAIR .. "20")
    eq(Badge.text({ series_num = "1", filepath = "/books/x.epub" }), "#" .. HAIR .. "1")
    -- Not loaded yet: never loaded for a badge, so a plain #.
    Store.downloads = nil
    eq(Badge.text({ series_num = "3", filepath = "/m/v.cbz" }), "#" .. HAIR .. "3")
    package.loaded["lib/bookshelf_mangadex_store"] = nil
end)

t.test("the space beside the number becomes a hair space in any word order", function()
    eq(Badge.hairline("Vol. %1"), "Vol." .. HAIR .. "%1")
    eq(Badge.hairline("%1 Bd."), "%1" .. HAIR .. "Bd.")
    eq(Badge.hairline("%1巻"), "%1巻")
    eq(Badge.hairline("Vol.%1"), "Vol.%1")
    translations["Vol. %1"] = "%1巻"
    translations["Ch. %1"] = "%1 話"
    eq(Badge.text({ series_num = "4", md_volume_book = true }), "4巻")
    eq(Badge.text({ series_num = "7", md_chapter = "x" }), "7" .. HAIR .. "話")
    translations = {}
end)

t.test("no number, no text", function()
    eq(Badge.text({}), nil)
    eq(Badge.text(nil), nil)
end)


t.test("the series pill: Name #N, or Name Vol. N / Ch. N for MangaDex", function()
    eq(Badge.pillLabel("Dune", { series_num = "2" }), "Dune #2")
    eq(Badge.pillLabel("Dune", {}), "Dune")
    eq(Badge.pillLabel("Solo Leveling", { series_num = "4", md_volume_book = true }), "Solo Leveling Vol." .. HAIR .. "4")
    eq(Badge.pillLabel("Solo Leveling", { series_num = "153", md_chapter = "c" }), "Solo Leveling Ch." .. HAIR .. "153")
end)

t.test("a template's #%series_num reads Vol./Ch. for MangaDex only", function()
    local tpl = "[if:series]%series_name[if:series_num] / #%series_num[/if][/if]"
    eq(Badge.template(tpl, { series_num = "4", md_volume_book = true }),
        "[if:series]%series_name[if:series_num] / Vol." .. HAIR .. "4[/if][/if]")
    eq(Badge.template(tpl, { series_num = "4" }), tpl)
    eq(Badge.template("%title", { series_num = "4", md_chapter = "c" }), "%title")
    eq(Badge.template(tpl, nil), tpl)
    -- No number: left for the conditional to drop.
    eq(Badge.template(tpl, { md_chapter = "c" }), tpl)
end)

t.done()
