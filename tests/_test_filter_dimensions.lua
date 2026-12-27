-- Plugin filters share the editor and saved selection format of the built-ins.
-- Usage (from plugin root): lua tests/_test_filter_dimensions.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t, eq = helpers.runner(), helpers.eq
local warnings = 0
package.loaded["logger"] = { warn = function() warnings = warnings + 1 end }
local Extra = require("lib/bookshelf_filter_dimensions")
local Filter = require("lib/bookshelf_filter")

local reads, revision = 0, 0
local publisher = {
    label = function() return "Publisher" end,
    icon = "P",
    values = function(book) reads = reads + 1; return book.publishers end,
    normalize = string.lower,
    value_label = function(v) return v == "red" and "Red Press" or v end,
    revision = function() return revision end,
}

t.test("built-in dimensions and all their storage keys are reserved", function()
    for _i, dim in ipairs(Filter.dimensions()) do
        for _j, key in ipairs(Filter.dimKeys(dim.key)) do eq(Extra.register(key, publisher), false) end
    end
    eq(Extra.register("bad id", publisher), false)
    eq(Extra.register("pub", { label = publisher.label }), false)
    eq(Extra.register("pub", { label = publisher.label, values = publisher.values, normalize = 1 }), false)
end)

t.test("order, labels and icons survive a module reload", function()
    assert(Extra.register("pub", publisher))
    assert(Extra.register("artist", {
        label = function() return "Artist" end,
        values = function(b) return b.artists end,
    }))
    local dims = dofile("lib/bookshelf_filter.lua").dimensions()
    eq(#dims, 10); eq(dims[9].key, "artist"); eq(dims[10].label, "Publisher")
    eq(dims[10].icon, "P"); eq(dims[10].kind, "multi")
    eq(dofile("lib/bookshelf_filter_dimensions.lua").get("pub").spec, publisher)
end)

t.test("no provider reads for inactive filters or a book already ruled out", function()
    reads = 0
    local off = { pub = {} }
    eq(Filter.isActive(off), false); eq(Filter.signature(off), "")
    eq(Filter.matches({}, Filter.compile(off)), true)
    local f = { pub = { red = true }, statuses = { reading = true } }
    eq(Filter.matches({ _status = "finished" }, Filter.compile(f)), false)
    eq(reads, 0)
end)

t.test("any pick within each dimension, all dimensions together", function()
    local f = { pub = { blue = true, red = true }, artist = { Alex = true } }
    local c = Filter.compile(f)
    eq(Filter.matches({ artists = { "Alex" }, publishers = { "Green", "RED" } }, c), true)
    eq(Filter.matches({ artists = { "Alex" }, publishers = { "Green" } }, c), false)
    eq(Filter.matches({ publishers = { "blue" } }, c), false)
    eq(Filter.summary(f), "2 active")
    eq(Filter.dimSummary(f, "pub"), "Red Press, blue")
end)

t.test("signatures distinguish separators, revisions and provider replacements", function()
    local a = { pub = { ["red,blue|green"] = true } }
    local b = { pub = { red = true, ["blue|green"] = true } }
    local before = Filter.signature(a)
    assert(before ~= Filter.signature(b))
    eq(Filter.signature(b), Filter.signature({ pub = { ["blue|green"] = true, red = true } }))
    revision = revision + 1
    local after = Filter.signature(a)
    assert(before ~= after)
    assert(Extra.register("pub", publisher))
    assert(after ~= Filter.signature(a))
end)

t.test("removing a provider leaves saved selections dormant and intact", function()
    local f = { pub = { red = true } }
    assert(Extra.register("pub", nil))
    eq(Filter.isActive(f), false); eq(Filter.signature(f), "")
    eq(Filter.matches({}, Filter.compile(f)), true)
    assert(Extra.register("pub", publisher))
    eq(Filter.isActive(f), true); eq(Filter.dimSummary(f, "pub"), "Red Press")
    eq(Filter.matches({}, Filter.compile(f)), false)
end)

t.test("broken callbacks cannot take down a shelf or log once per book", function()
    local function broken() error("broken") end
    assert(Extra.register("pub", {
        label = broken, values = broken, revision = broken, value_label = broken,
    }))
    local f = { pub = { red = true } }
    eq(Filter.dimensions()[10].label, "pub")
    eq(Filter.dimSummary(f, "pub"), "red")
    assert(Filter.signature(f) ~= "")
    local c = Filter.compile(f)
    for i = 1, 10 do eq(Filter.matches({}, c), false) end
    eq(warnings, 1)
end)

t.test("any, all and none share one provider read and count as one dimension", function()
    local spec = {
        label = publisher.label, values = publisher.values, normalize = string.lower,
        value_label = publisher.value_label, sets = { "any", "all", "none" },
    }
    assert(Extra.register("press", spec))
    eq(Extra.register("press_all", publisher), false)
    eq(Extra.register("press_not", publisher), false)
    local f = {
        press = { RED = true, blue = true },
        press_all = { green = true, orange = true },
        press_not = { black = true },
    }
    eq(Filter.summary(f), "1 active")
    eq(Filter.dimSummary(f, "press"), "Red Press, blue; all of green, orange; not black")
    local compiled = Filter.compile(f)
    reads = 0
    eq(Filter.matches({ publishers = { "Red", "Green", "ORANGE" } }, compiled), true)
    eq(reads, 1)
    eq(Filter.matches({ publishers = { "Blue", "Green", "green" } }, compiled), false)
    eq(Filter.matches({ publishers = { "Green", "Orange" } }, compiled), false)
    eq(Filter.matches({ publishers = { "Red", "Green", "Orange", "Black" } }, compiled), false)
    local none = { press_not = f.press_not }
    eq(Filter.matches({}, Filter.compile(none)), true)
    eq(Filter.matches({ publishers = { "BLACK" } }, Filter.compile(none)), false)
    eq(Filter.isActive(none), true)
    assert(Filter.signature(none) ~= Filter.signature({ press_all = f.press_not }))
    assert(Filter.signature(none) ~= Filter.signature({ press = f.press_not }))
    Extra.register("press", nil)
    eq(Filter.isActive(f), false)
    eq(Filter.signature(f), "")
    assert(Extra.register("press_all", publisher))
    eq(Extra.register("press", spec), false)
    Extra.register("press_all", nil)
end)

t.test("a two-list provider reserves only the exclusion key", function()
    local spec = { label = publisher.label, values = publisher.values, sets = { "all" } }
    eq(Extra.register("press", spec), false)
    spec.sets = { "any", "none" }
    assert(Extra.register("press", spec))
    eq(Filter.dimKeys("press")[2], "press_not")
    eq(Filter.matches({ publishers = { "red" } }, Filter.compile({ press_not = { red = true } })), false)
    eq(Filter.isActive({ press_all = { red = true } }), false)
    Extra.register("press", nil)
end)

t.test("normalizing a pick preserves its spelling across edits and summary limits", function()
    assert(Extra.register("topic", {
        label = function() return "Topic" end,
        values = function(book) return book.topics end,
        normalize = string.lower, sets = { "any", "all", "none" },
    }))
    local f = { topic_all = { ["Slow Burn"] = true, Travel = true }, topic_not = { Drama = true } }
    local set = Filter.selection("topic", f.topic_all)
    eq(set["slow burn"], "Slow Burn")
    f.topic_all = Filter.savedSelection("topic", set)
    eq(f.topic_all["Slow Burn"], true)
    eq(Filter.dimSummary(f, "topic"), "Slow Burn + Travel; not Drama")
    eq(Filter.dimSummary(f, "topic", 12), "Slow Burn…")
    eq(Filter.dimSummary(f, "topic", 18), "Slow Burn + Travel…")
    eq(Filter.matches({ topics = { "TRAVEL", "slow burn" } }, Filter.compile(f)), true)
    local excluded = Filter.compile({ topic_not = f.topic_not })
    eq(Filter.matches({ topics = false }, excluded), false)
    eq(Filter.matches({ topics = {} }, excluded), true)
    Extra.register("topic", nil)
end)

t.done()
