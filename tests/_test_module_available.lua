-- tests/_test_module_available.lua
-- The optional `available` field of a module spec: the Add picker leaves a
-- module out while its available() says false (the MangaDex modules while
-- MangaDex is off). A failing available() must not hide a module.
-- Run from the plugin root: lua tests/_test_module_available.lua
package.path = "./?.lua;" .. package.path
local t  = dofile("tests/_helpers.lua").runner()
local eq = dofile("tests/_helpers.lua").eq
local src = io.open("lib/bookshelf_module_picker.lua"):read("*a")

local body = src:match("\nfunction ModulePicker%._offered%(def, for_hero%)\n(.-)\nend\n")
assert(body, "could not find ModulePicker._offered - renamed?")
local chunk = assert((loadstring or load)("local def, for_hero = ...\n" .. body, "offered"))
local function offered(def, for_hero) return chunk(def, for_hero) end

t.test("a module whose available() is false is not offered", function()
    eq(offered({ key = "a", available = function() return false end }, true), false)
    eq(offered({ key = "a", available = function() return false end }, false), false)
    eq(offered({ key = "a", available = function() return true end }, false), true)
    eq(offered({ key = "a" }, false), true)
end)

t.test("available() erroring counts as available", function()
    eq(offered({ key = "a", available = function() error("boom") end }, false), true)
end)

t.test("hero_only still hides from the start-menu picker only", function()
    eq(offered({ key = "a", hero_only = true }, false), false)
    eq(offered({ key = "a", hero_only = true }, true), true)
end)

t.test("the picker filters its keys through it", function()
    assert(src:find("if ModulePicker._offered(Modules.get(key), opts.for_hero) then", 1, true),
        "show() no longer asks _offered")
end)

t.done()
