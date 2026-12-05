-- tests/_test_face_out_random.lua
-- Face out at random (issue 626): about one book in N faces out, and once
-- picked the same books stay picked, page after page and after a restart,
-- until the reader shuffles. Different shelves pick differently.
-- Usage (from plugin root): lua tests/_test_face_out_random.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local src = io.open("lib/bookshelf_spine_shelf.lua"):read("*a")

local function body(sig)
    return assert(src:match("\nfunction SpineShelf%." .. sig .. "\n(.-)\nend\n"), "SpineShelf." .. sig .. " moved")
end
local SS = {}
local env = setmetatable({
    SpineShelf = SS,
    _inCollection = function() return false end,
}, { __index = _G })
local function def(name, sig, params)
    local f = assert((loadstring or load)("return function(" .. params .. ")\n" .. body(sig) .. "\nend", name, "t", env))
    if setfenv then setfenv(f, env) end
    SS[name] = f()
end
SS.FACE_REASONS = assert((loadstring or load)("return " .. assert(src:match("\nSpineShelf%.FACE_REASONS = (%b{})"))))()
SS.FACE_RANDOM_DEFAULT = tonumber(src:match("\nSpineShelf%.FACE_RANDOM_DEFAULT = (%d+)"))
def("faceOutSpec", "faceOutSpec%(v%)", "v")
def("faceOutEmpty", "faceOutEmpty%(spec%)", "spec")
def("randomPick", "randomPick%(fp, one_in, seed%)", "fp, one_in, seed")
def("isUnread", "isUnread%(src%)", "src")
def("isUnreadStandalone", "isUnreadStandalone%(src%)", "src")
def("poseKey", "poseKey%(src%)", "src")
def("facesOut", "facesOut%(face_spec, f, src, fav, face_recent%)", "face_spec, f, src, fav, face_recent")

local function library(n)
    local out = {}
    for i = 1, n do out[i] = string.format("/books/Author %d/Title of book %04d.epub", i % 37, i) end
    return out
end

t.test("about one in N, for every choice offered", function()
    local books = library(2000)
    for _i, n in ipairs({ 4, 8, 12, 20 }) do
        local picked = 0
        for _j, fp in ipairs(books) do if SS.randomPick(fp, n, 12345) then picked = picked + 1 end end
        local want = 2000 / n
        assert(picked > want * 0.7 and picked < want * 1.3,
            string.format("1 in %d picked %d of 2000 (want about %.0f)", n, picked, want))
    end
end)

t.test("the same books every time: no reshuffle between pages or sessions", function()
    local books = library(300)
    local first = {}
    for _i, fp in ipairs(books) do first[fp] = SS.randomPick(fp, 8, 777) end
    for _round = 1, 3 do
        for _i, fp in ipairs(books) do eq(SS.randomPick(fp, 8, 777), first[fp], fp) end
    end
end)

t.test("a new seed (Shuffle, or another shelf) picks other books", function()
    local books = library(300)
    local same, either = 0, 0
    for _i, fp in ipairs(books) do
        local a, b = SS.randomPick(fp, 8, 777), SS.randomPick(fp, 8, 778)
        if a or b then either = either + 1 end
        if a and b then same = same + 1 end
    end
    assert(either > 0 and same < either / 2, "the shuffle moved few picks: " .. same .. " of " .. either)
end)

t.test("paths that differ only at the end still spread", function()
    local picked = 0
    for i = 1, 400 do
        if SS.randomPick("/books/Series/Vol " .. i .. ".cbz", 4, 1) then picked = picked + 1 end
    end
    assert(picked > 60 and picked < 140, "picked " .. picked .. " of 400 at 1 in 4")
end)

t.test("spec: Random keeps its rate and seed; nothing else turns it on", function()
    local sp = SS.faceOutSpec({ random = 12, random_seed = 99 })
    eq(sp.random, 12)
    eq(sp.random_seed, 99)
    assert(not SS.faceOutEmpty(sp), "a Random-only shelf is not empty")
    eq(SS.faceOutSpec({ random = 0 }).random, nil, "0 is off")
    eq(SS.faceOutSpec({ favorites = true }).random, nil)
    eq(SS.faceOutSpec("random").random, SS.FACE_RANDOM_DEFAULT, "a bare name means the default rate")
    eq(SS.faceOutSpec({ random = 8 }).random_seed, 0, "an older setting without a seed still works")
end)

t.test("facesOut: a Random pick faces out beside the other reasons", function()
    local spec = SS.faceOutSpec({ random = 1, random_seed = 5 })
    assert(SS.facesOut(spec, {}, { filepath = "/x.epub" }, false, nil), "1 in 1 is every book")
    spec = SS.faceOutSpec({ favorites = true, random = 1000000, random_seed = 5 })
    assert(SS.facesOut(spec, {}, { filepath = "/x.epub" }, true, nil), "a favourite still faces out")
    eq(SS.facesOut(SS.faceOutSpec({ favorites = true }), {}, { filepath = "/x.epub" }, false, nil), false)
end)

t.test("editor: Random is a reason with How many and Shuffle, saved as a table", function()
    local ed = io.open("lib/bookshelf_chip_editor.lua"):read("*a")
    assert(ed:find('toggle("random")', 1, true), "no Random chip")
    assert(ed:find('only ~= "random"', 1, true), "a Random-only set would be saved as a bare string and lose its rate")
    assert(ed:find('_("How many at random")', 1, true))
    assert(ed:find("x.random_seed = Editor._newSeed(x.random_seed)", 1, true), "Shuffle")
    assert(ed:find("n.random, n.random_seed = SS.FACE_RANDOM_DEFAULT, Editor._newSeed()", 1, true),
        "switching it on gives the shelf a seed of its own")
end)

t.done()
