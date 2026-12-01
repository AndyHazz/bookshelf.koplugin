-- tests/_test_pill_fit.lua
-- lib/bookshelf_pill_fit: a pill too long for its row is cut short (keeping a
-- series' "#N"), and the "+N" overflow squeeze keeps at least one pill in the
-- row instead of leaving a lone "+N" (a 120-character series name pushed
-- every pill out of the hero's one-row strip).
package.path = "./?.lua;./?/init.lua;" .. package.path

local PillFit = require("lib/bookshelf_pill_fit")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1 else fail = fail + 1; print("FAIL " .. name .. ": " .. tostring(err)) end
end

-- 10 px per character (UTF-8 aware, so the ellipsis is one character).
local function measure(s)
    local n = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 0x80 or b >= 0xC0 then n = n + 1 end
    end
    return n * 10
end

local ELL = "\xE2\x80\xA6"
local long_name = string.rep("I'M IN LOVE WITH THE VILLAINESS ", 4):sub(1, 120)
assert(#long_name == 120)

test("a label that fits is untouched", function()
    assert(PillFit.fitLabel("DUNE #2", 200, measure) == "DUNE #2")
end)

test("a 120-char series label keeps its #N and is cut to fit", function()
    local label = long_name .. " #3"
    local out = PillFit.fitLabel(label, 300, measure)
    assert(measure(out) <= 300, "too wide: " .. measure(out))
    assert(out:sub(-3) == " #3", "lost the number: " .. out)
    assert(out:find(ELL, 1, true), "no ellipsis: " .. out)
    assert(out:sub(1, 10) == long_name:sub(1, 10), "name start lost: " .. out)
    -- no space dangling before the ellipsis
    assert(not out:find(" " .. ELL, 1, true), "space before ellipsis: " .. out)
end)

test("a long label with no number is left to TextWidget, measured once", function()
    local calls = 0
    local out = PillFit.fitLabel(long_name, 300, function(s) calls = calls + 1 return measure(s) end)
    assert(out == long_name, out)
    assert(calls == 1, "measured " .. calls .. " times")
end)

test("multi-byte names are cut on character boundaries", function()
    local name = string.rep("\xC3\xA9", 60)   -- 60 x e-acute
    local out = PillFit.fitLabel(name .. " #12", 200, measure)
    assert(measure(out) <= 200)
    assert(out:sub(-4) == " #12")
    -- valid UTF-8: no continuation byte follows an ASCII byte
    assert(not out:find("[%z\1-\127][\128-\191]"), "split a character")
end)

test("no room even for the ellipsis and number: returned as is", function()
    local label = long_name .. " #3"
    assert(PillFit.fitLabel(label, 20, measure) == label)
end)

-- planOverflowRow: the hero's one-row strip, 600 px, gap 8. "+N" is 50 px.
local function more_w() return 50 end

-- MangaDex books' pills end "Vol.<hairline>1" / "Ch.<hairline>153"
-- (lib/bookshelf_series_badge): the Vol. 1 was cut off with the name.
local HAIR = "\xE2\x80\x8A"
test("a word joined to its number by a hairline is kept whole", function()
    for _i, suffix in ipairs({ " VOL." .. HAIR .. "1", " CH." .. HAIR .. "153", " #" .. HAIR .. "12.5" }) do
        local out = PillFit.fitLabel(long_name .. suffix, 300, measure)
        assert(measure(out) <= 300, "too wide: " .. out)
        assert(out:sub(-#suffix) == suffix, "lost the number: " .. out)
        assert(out:find(ELL, 1, true), "no ellipsis: " .. out)
    end
end)

test("a word joined to its number by a space is kept whole", function()
    local out = PillFit.fitLabel(long_name .. " VOL. 1", 300, measure)
    assert(out:sub(-7) == " VOL. 1" and out:find(ELL, 1, true), out)
    -- A name ending in a plain word stays the plain cut (no number).
    local eq_plain = PillFit.fitLabel(long_name .. " BOSS", 300, measure)
    assert(eq_plain == long_name .. " BOSS", "no number: left to TextWidget")
end)

test("a 120-char series pill alone in the row stays, cut, beside +13", function()
    -- the series pill at full (capped) width fills the whole row
    local keep, hidden, first_max = PillFit.planOverflowRow({ 600 }, 8, 600, more_w, 13)
    assert(keep == 1, "series pill dropped, keep=" .. keep)
    assert(hidden == 13, "hidden=" .. hidden)
    assert(first_max == 600 - 8 - 50, "first_max=" .. tostring(first_max))
    -- the row fits: cut pill + gap + "+13"
    assert(first_max + 8 + 50 <= 600)
end)

test("trailing pills still drop to make room for +N", function()
    local keep, hidden, first_max = PillFit.planOverflowRow({ 200, 200, 180 }, 8, 600, more_w, 2)
    assert(keep == 2 and hidden == 3 and first_max == nil,
        ("keep=%d hidden=%d"):format(keep, hidden))
end)

test("a row with room keeps every pill and needs no cut", function()
    local keep, hidden, first_max = PillFit.planOverflowRow({ 100, 100 }, 8, 600, more_w, 4)
    assert(keep == 2 and hidden == 4 and first_max == nil)
end)

test("a row too narrow for any pill beside +N falls back to +N alone", function()
    local keep, hidden = PillFit.planOverflowRow({ 90 }, 8, 100, more_w, 1)
    assert(keep == 0 and hidden == 2, ("keep=%d hidden=%d"):format(keep, hidden))
end)

test("_buildPillGroup cuts the lone pill instead of dropping it", function()
    local src = dofile("tests/_widget_source.lua")
    local grp = src:match("\nfunction BookshelfWidget:_buildPillGroup%(.-\nend\n")
    assert(grp, "no _buildPillGroup")
    assert(grp:find("PillFit.planOverflowRow(", 1, true), "the squeeze does not use planOverflowRow")
    assert(grp:find("PillFit.fitLabel(", 1, true), "labels are not fitted with fitLabel")
end)

print(("%d pass, %d fail"):format(pass, fail))
if fail > 0 then os.exit(1) end
