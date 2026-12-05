-- tests/_test_shelf_poses.lua
-- A hand-ordered shelf's hand-set looks (lib/bookshelf_shelf_poses): books
-- faced out, turned spine out or laid flat from Arrange, on any Spines shelf
-- (before, only a Choose for each book shelf had them). And the shelf
-- editor's side: the By hand reason, and leaving Choose for each book.
-- Usage (from plugin root): lua tests/_test_shelf_poses.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local Poses = require("lib/bookshelf_shelf_poses")

t.test("a shelf's own map", function()
    local p = Poses.posesOf({ spine_poses = { ["/a"] = "out", ["/b"] = "flat", ["/c"] = "spine", ["/d"] = "x" } })
    eq(p["/a"], "out"); eq(p["/b"], "flat"); eq(p["/c"], "spine")
    eq(p["/d"], nil, "an unknown look is ignored")
end)

t.test("a Choose for each book shelf from before is read as it was", function()
    local p = Poses.posesOf({ spine_face_out = { chosen = true, spine = { ["/s"] = true }, flat = { ["/f"] = true } } })
    eq(p["/s"], "spine"); eq(p["/f"], "flat")
end)

t.test("the map wins over the old sets", function()
    local p = Poses.posesOf({ spine_face_out = { chosen = true, flat = { ["/f"] = true } },
        spine_poses = { ["/f"] = "out" } })
    eq(p["/f"], "out")
end)

t.test("nothing set: nil", function()
    eq(Poses.posesOf({ spine_face_out = "favorites" }), nil)
    eq(Poses.posesOf({ spine_face_out = { chosen = true } }), nil)
    eq(Poses.posesOf(nil), nil)
end)

-- The editor's helpers, read out of the source (the editor needs KOReader).
local src = io.open("lib/bookshelf_chip_editor.lua"):read("*a")
local Editor = {}
for _i, name in ipairs({ "_handPicked", "_clearHandPicked", "_fromChosen" }) do
    local body = assert(src:match("\n(function Editor%." .. name .. "%(.-\nend)\n"), name .. " moved")
    assert(load("local Editor = ...\n" .. body))(Editor)
end

t.test("By hand counts the books faced out by hand, and clears only those", function()
    local draft = { spine_poses = { ["/a"] = "out", ["/b"] = "out", ["/c"] = "flat" } }
    eq(Editor._handPicked(draft), 2)
    Editor._clearHandPicked(draft)
    eq(Editor._handPicked(draft), 0)
    eq(draft.spine_poses["/c"], "flat", "a flat book stays flat")
    Editor._clearHandPicked({})
    local only = { spine_poses = { ["/a"] = "out" } }
    Editor._clearHandPicked(only)
    eq(only.spine_poses, nil)
end)

t.test("a Choose for each book shelf from 6.7.0 becomes All books, looking the same", function()
    local draft = { spine_face_out = { chosen = true, spine = { ["/s"] = true }, flat = { ["/f"] = true } },
                    spine_poses = { ["/y"] = "out", ["/s"] = "out" } }
    Editor._fromChosen(draft)
    eq(draft.spine_face_out, "all")
    eq(draft.spine_poses["/f"], "flat")
    eq(draft.spine_poses["/s"], "out", "a look set since wins")
    eq(draft.spine_poses["/y"], "out")
    local plain = { spine_face_out = { chosen = true } }
    Editor._fromChosen(plain)
    eq(plain.spine_face_out, "all"); eq(plain.spine_poses, nil)
    local other = { spine_face_out = "favorites" }
    Editor._fromChosen(other)
    eq(other.spine_face_out, "favorites", "any other choice is left alone")
end)

t.done()
