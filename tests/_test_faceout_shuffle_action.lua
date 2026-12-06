-- tests/_test_faceout_shuffle_action.lua
-- "Bookshelf: shuffle face-out books", a KOReader action to bind to a gesture
-- (issue 626: "make it easier to shuffle the face out books, with a
-- gesture"). It is the shelf editor's Face out > Shuffle for the shelf on
-- screen: a new seed for its random pick, the same rate, every other reason
-- kept. A shelf that faces no books out at random says so.
--
-- Driven against the real handler and the real SpineShelf.faceOutSpec,
-- extracted by name.
-- Run from the plugin root: lua tests/_test_faceout_shuffle_action.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local wsrc = io.open("lib/bookshelf_widget.lua"):read("*a")
local ssrc = io.open("lib/bookshelf_spine_shelf.lua"):read("*a")
local main = io.open("main.lua"):read("*a")

local function compile(code, env, name)
    if _G.setfenv then
        local f = assert(_G.loadstring(code, name)); _G.setfenv(f, env); return f
    end
    return assert(load(code, name, "t", env))
end

-- The real faceOutSpec, with the reasons as the file lists them.
local SS = {}
local reasons = assert(ssrc:match("\nSpineShelf%.FACE_REASONS = (%b{})"), "FACE_REASONS moved")
SS.FACE_REASONS = compile("return " .. reasons, {}, "reasons")()
SS.FACE_RANDOM_DEFAULT = tonumber(ssrc:match("\nSpineShelf%.FACE_RANDOM_DEFAULT = (%d+)"))
SS.withPoses = function(spec) return spec end
local spec_body = assert(ssrc:match("\nfunction SpineShelf%.faceOutSpec%(v%)\n(.-)\nend\n"), "faceOutSpec moved")
SS.faceOutSpec = compile("return function(v)\n" .. spec_body .. "\nend",
    setmetatable({ SpineShelf = SS }, { __index = _G }), "faceOutSpec")()

local tabs, saved, shown, seeds
local env = setmetatable({
    _ = function(s) return s end,
    UIManager = {
        setDirty = function() end,
        show = function(_u, w) shown[#shown + 1] = w end,
    },
    require = function(name)
        if name == "lib/bookshelf_tab_model" then
            return { load = function() return tabs end, save = function(x) saved = x end }
        elseif name == "lib/bookshelf_spine_shelf" then return SS
        elseif name == "lib/bookshelf_chip_editor" then
            return { _newSeed = function(old) seeds[#seeds + 1] = old; return 4242 end }
        elseif name == "ui/widget/notification" then
            return { new = function(_n, o) return o end }
        end
        return require(name)
    end,
}, { __index = _G })
local hbody = assert(wsrc:match("\nfunction BookshelfWidget:onBookshelfShuffleFaceOut%(%)\n(.-)\nend\n"),
    "BookshelfWidget:onBookshelfShuffleFaceOut is missing")
local handler = compile("return function(self)\n" .. hbody .. "\nend", env, "shuffle")()

local function shelf(chip, spines)
    local s = { chip = chip, rebuilt = 0, expired = 0, cleared = 0 }
    s._isSpineMode = function() return spines ~= false end
    s._rebuild = function(self) self.rebuilt = self.rebuilt + 1 end
    s._expireSpineFetch = function(self) self.expired = self.expired + 1 end
    s._pageCacheClear = function(self) self.cleared = self.cleared + 1 end
    return s
end
local function reset(list) tabs, saved, shown, seeds = list, nil, {}, {} end

t.test("the action is registered and sends the event the shelf answers", function()
    assert(main:find('registerAction("bookshelf_shuffle_face_out"', 1, true), "no action registered")
    assert(main:find('event    = "BookshelfShuffleFaceOut"', 1, true), "the action sends no event")
end)

t.test("a shelf with Random: a new seed, the rest of its choice kept", function()
    reset{ { id = "a", spine_face_out = { favorites = true, random = 12, random_seed = 7 } },
           { id = "b", spine_face_out = { random = 8, random_seed = 3 } } }
    local s = shelf("a")
    eq(handler(s), true)
    eq(saved, tabs, "not saved")
    eq(seeds[1], 7, "the new seed was not made different from the old")
    local v = tabs[1].spine_face_out
    eq(v.random_seed, 4242); eq(v.random, 12); eq(v.favorites, true)
    eq(tabs[2].spine_face_out.random_seed, 3, "another shelf's pick moved")
    eq(s.rebuilt, 1); eq(s.expired, 1); eq(s.cleared, 1)
    eq(#shown, 0)
end)

t.test("Random stored by name becomes a choice with a seed", function()
    reset{ { id = "a", spine_face_out = "random" } }
    handler(shelf("a"))
    local v = tabs[1].spine_face_out
    eq(type(v), "table")
    eq(v.random, SS.FACE_RANDOM_DEFAULT); eq(v.random_seed, 4242)
end)

t.test("a shelf without Random, All books, or a Covers view: says so, changes nothing", function()
    for _i, case in ipairs({
        { v = { favorites = true }, spines = true },
        { v = "all", spines = true },
        { v = nil, spines = true },
        { v = { random = 8, random_seed = 1 }, spines = false },
    }) do
        reset{ { id = "a", spine_face_out = case.v } }
        local s = shelf("a", case.spines)
        eq(handler(s), true)
        eq(saved, nil, "saved a shelf it had nothing to shuffle on")
        eq(s.rebuilt, 0)
        eq(#shown, 1, "nothing said")
    end
end)

t.done()
