-- tests/_test_mangadex_mkdirs.lua
-- The MangaDex store makes its cache folders from a path that is relative
-- on Kindle and Kobo ("./cache/..."). Building it from "/" made "/./cache"
-- under the read-only root, so chapter lists and shelf levels never saved.
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t, eq = helpers.runner(), helpers.eq

local made, dirs = {}, {}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(p, what) if dirs[p] then return "directory" end end,
    mkdir = function(p) made[#made + 1] = p; dirs[p] = true; return true end,
}
local Store = require("lib/bookshelf_mangadex_store")

t.test("a relative path is made relative, not from the root", function()
    made = {}; dirs = { ["."] = true }
    Store._mkdirs("./cache/bookshelf/mangadex/chapters")
    eq(made[1], "./cache")
    eq(made[#made], "./cache/bookshelf/mangadex/chapters")
    for _, p in ipairs(made) do assert(p:sub(1, 1) ~= "/", "made from the root: " .. p) end
end)

t.test("an absolute path stays absolute", function()
    made = {}; dirs = {}
    Store._mkdirs("/mnt/onboard/.adds/x/levels")
    eq(made[1], "/mnt")
    eq(made[#made], "/mnt/onboard/.adds/x/levels")
end)

t.test("a folder that could not be made is tried again later", function()
    local real = package.loaded["libs/libkoreader-lfs"].mkdir
    package.loaded["libs/libkoreader-lfs"].mkdir = function() return nil end
    made = {}; dirs = {}
    Store._mkdirs("/ro/levels")
    package.loaded["libs/libkoreader-lfs"].mkdir = real
    Store._mkdirs("/ro/levels")
    eq(made[#made], "/ro/levels")
end)

t.done()
