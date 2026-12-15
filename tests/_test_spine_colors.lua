-- tests/_test_spine_colors.lua
-- Spine colors (a Spines shelf's Books page): From cover, Rainbow, Ombre,
-- Random or One color. Every colour is held under the ceiling that keeps the
-- spines' light lettering legible, as a cover's is.
-- Run from the plugin root: lua tests/_test_spine_colors.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
package.loaded["lib/bookshelf_image_contrast"] = { spineLook = function(l) return l end }
local SC = require("lib/bookshelf_spine_colors")

local function luma(c) return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b end
local function entry(fp, extra)
    local e = { book = { filepath = fp }, look = { r = 90, g = 40, b = 20, aspect = 1.5, sampled = true } }
    for k, v in pairs(extra or {}) do e[k] = v end
    return e
end
local function row(n)
    local out = {}
    for i = 1, n do out[i] = entry("/b" .. i) end
    return out
end

t.test("From cover leaves every look as the plan made it", function()
    local es = row(3)
    local before = es[2].look
    SC.apply(es, 1, 3, nil)
    eq(es[2].look, before)
    SC.apply(es, 1, 3, { mode = "cover" })
    eq(es[2].look, before)
end)

t.test("a mode keeps the cover look aside and From cover puts it back", function()
    local es = row(3)
    local cover = es[1].look
    SC.apply(es, 1, 3, { mode = "one", hex = "#204060" })
    eq(es[1].look.r, 0x20); eq(es[1].look.g, 0x40); eq(es[1].look.b, 0x60)
    eq(es[1].look.aspect, 1.5, "the cover's shape is kept")
    SC.apply(es, 1, 3, { mode = "cover" })
    eq(es[1].look, cover)
end)

t.test("every colour stays dark enough for white lettering", function()
    for _, spec in ipairs({ { mode = "rainbow" }, { mode = "random" },
                            { mode = "ombre", hex = "#F0E0A0" }, { mode = "one", hex = "#FFFFFF" } }) do
        local es = row(12)
        SC.apply(es, 1, 12, spec)
        for i, e in ipairs(es) do
            assert(luma(e.look) <= SC.MAX_LUMA + 0.5, spec.mode .. " book " .. i .. " too light: " .. luma(e.look))
        end
    end
end)

t.test("Rainbow runs a spectrum along the row: neighbours differ, ends far apart", function()
    local es = row(8)
    SC.apply(es, 1, 8, { mode = "rainbow" })
    local h1 = SC.hueOf(es[1].look)
    local h8 = SC.hueOf(es[8].look)
    assert(math.abs(h8 - h1) > 180, "ends too close: " .. h1 .. " " .. h8)
    for i = 2, 8 do
        assert(SC.hueOf(es[i].look) ~= SC.hueOf(es[i - 1].look), "neighbours " .. i .. " alike")
    end
end)

t.test("Ombre goes light to dark along the row in the chosen colour", function()
    local es = row(6)
    SC.apply(es, 1, 6, { mode = "ombre", hex = "#3060C0" })
    for i = 2, 6 do
        assert(luma(es[i].look) < luma(es[i - 1].look), "not darker at " .. i)
    end
    assert(es[1].look.b > es[1].look.r, "kept the colour's hue")
end)

t.test("Random gives each book its own fixed colour, whatever its place", function()
    local a = row(5)
    SC.apply(a, 1, 5, { mode = "random" })
    local b = { a[5], a[4], a[3], a[2], a[1] }
    local keep = {}
    for i, e in ipairs(a) do keep[e.book.filepath] = e.look.r .. "," .. e.look.g .. "," .. e.look.b end
    SC.apply(b, 1, 5, { mode = "random" })
    for _, e in ipairs(b) do eq(e.look.r .. "," .. e.look.g .. "," .. e.look.b, keep[e.book.filepath]) end
end)

t.test("a stack's books are counted one by one along the row", function()
    local s1, s2 = entry("/s1"), entry("/s2")
    local stack = entry("/top", { stack = { books = { s1, s2 } } })
    local es = { entry("/a"), stack, entry("/b") }
    SC.apply(es, 1, 3, { mode = "rainbow" })
    local hues = { SC.hueOf(es[1].look), SC.hueOf(s1.look), SC.hueOf(s2.look), SC.hueOf(es[3].look) }
    for i = 2, 4 do assert(hues[i] ~= hues[i - 1], "position " .. i .. " repeats") end
end)

t.test("face-out covers, modules and spine-out boxes keep their own looks", function()
    local face = entry("/f", { face_out = true })
    local box = entry("/x", { series_box = { style = "spines" } })
    local mod = entry("/m", { shelf_module = {} })
    local before = { face.look, box.look, mod.look }
    SC.apply({ face, box, mod }, 1, 3, { mode = "one", hex = "#204060" })
    eq(face.look, before[1]); eq(box.look, before[2]); eq(mod.look, before[3])
end)

t.done()
