-- tests/_test_stats_pages_plural.lua
-- The Reading stats card said "1 pages". One page reads "1 page", the way
-- the codebase's other page counts do (lib/bookshelf_hardcover_picker).
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t = H.runner()

package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
package.loaded["ffi/util"] = { template = function(s, ...)
    local a = { ... }
    return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
end }
local M = dofile("micromodules/reading_stats.lua")

t.test("one page, not one pages", function()
    H.eq(M._test.pagesText(1), "1 page")
    H.eq(M._test.pagesText(2), "2 pages")
    H.eq(M._test.pagesText(0), "0 pages")
end)

t.test("both card layouts use it", function()
    local src = io.open("micromodules/reading_stats.lua"):read("*a")
    assert(not src:find('T(_("%1 pages"), s.today_pages)', 1, true), "a card still says %1 pages")
    local _n, uses = src:gsub("pagesText%(s%.today_pages%)", "")
    H.eq(uses, 2)
end)

t.done()
