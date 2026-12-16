-- tests/_test_opds_resolve_queue.lua
-- _opdsNavResolveQueue: which nav tiles get their child feed fetched just to
-- learn whether they are a folder of one. A tile that cannot flatten is never
-- worth that fetch: one declaring several items, and (issue 650) one whose
-- entry text states its count, as calibre's author lists do - those stay
-- folders whatever they hold, so 28 fetches a page bought nothing.
--
-- Usage (from plugin root): lua tests/_test_opds_resolve_queue.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq
local src = io.open("lib/bookshelf_widget_opds.lua"):read("*a")

local body = src:match("\nlocal function _opdsNavResolveQueue%(records, chip%)\n(.-)\nend\n")
assert(body, "_opdsNavResolveQueue moved or was renamed")

local function queue(records)
    local mods = {
        ["lib/bookshelf_opds_window"] = {
            load = function() return { fetched_at = 0 } end },
        ["lib/bookshelf_opds_source"] = {
            getServer = function() return { url = "http://h/" } end },
        ["lib/bookshelf_opds_feed"] = dofile("lib/bookshelf_opds_feed.lua"),
        ["lib/bookshelf_opds_prefs"] = { timeouts = function() return {} end },
    }
    local env = { require = function(n) return assert(mods[n], n) end,
                  ipairs = ipairs, type = type, tonumber = tonumber }
    local fn = assert(load("return function(records, chip)\n" .. body .. "\nend",
                           "q", "t", env))()
    return fn(records, {})
end

local function nav(id, extra)
    local r = { is_opds_nav = true, filepath = "OPDS://srv/nav/" .. id,
                opds = { feed_url = "http://h/" .. id } }
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
end

t.test("an unknown-count tile is resolved", function()
    eq(#queue({ nav("a") }), 1)
end)

t.test("a tile declaring many items is not", function()
    eq(#queue({ nav("a", { nav_item_count = 10000 }) }), 0)
end)

t.test("an OPDS 2 tile declaring one item still is", function()
    eq(#queue({ nav("a", { nav_item_count = 1 }) }), 1)
end)

t.test("a tile whose entry text states its count is not, even at one (#650)", function()
    eq(#queue({ nav("a", { nav_item_count = 1, nav_keep_folder = true }) }), 0)
end)

t.test("nor is a category tile cached without the flag (#650)", function()
    local r = nav("a")
    r.opds.feed_url = "http://h/opds/author/12"
    eq(#queue({ r }), 0)
end)

t.done()
