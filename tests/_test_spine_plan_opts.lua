-- tests/_test_spine_plan_opts.lua
-- SpineShelf.plan's two callers take the options they must agree on from ONE
-- place.
--
-- Usage (from plugin root): lua tests/_test_spine_plan_opts.lua
--
-- plan() is called two ways. The RENDER plans one page (_buildSpineRows);
-- PAGINATION plans the whole chip and cuts it into pages (_spinePageFirsts).
-- Anything that changes how many books fit a row has to be the same in both,
-- or the page boundaries pagination produces are not the ones the render
-- follows -- which the code has recorded going wrong more than once: row-end
-- ornaments decided differently, face-outs chosen from different lists, "the
-- same page number arrived twice". Seven options decide that, and each call
-- site used to build all seven itself.
--
-- They come from _spinePlanBase now; each caller adds only what is its own
-- (the render: its row count, where it resumes, which page it is;
-- pagination: an unbounded row count, how the result will be cut, no
-- balancing). A refactor, so the other half of the evidence is the rig: the
-- same shelf rendered and paginated before and after, pixel for pixel.

package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local src = io.open("lib/bookshelf_widget.lua"):read("*a")

local function fnBody(name)
    return src:match("\nfunction BookshelfWidget:" .. name .. "%((.-)%)\n(.-)\nend\n")
end

local SHARED = { "content_w", "row_h", "gap", "group_gap", "face_out",
                 "face_recent_set", "thickness_pct", "same_size", "hang_gap", "book_binding", "series_bindings",
                 "series_box_style", "text_scale", "lean", "book_sizes" }

-- ── the helper, run for real ───────────────────────────────────────────────

local args, body = fnBody("_spinePlanBase")
assert(body, "BookshelfWidget:_spinePlanBase is missing")
local SpineShelf = { BOOK_GAP_DP = 0, GROUP_GAP_DP = 12,
                     spineTextScale = function() return 100 end,
                     endMargin = function(h) return math.floor(h / 10) end }
local base = assert(load("return function(self, " .. args .. ")\n" .. body .. "\nend",
    "_spinePlanBase", "t", {
        require = function(name)
            if name == "lib/bookshelf_book_binding" then
                return { applyOptions = function(opts)
                    opts.book_binding = "hardcover"
                    opts.series_bindings = {}
                    return opts
                end }
            end
            assert(name == "lib/bookshelf_spine_shelf", "unexpected require " .. name)
            return SpineShelf
        end,
        Screen = { scaleBySize = function(_s, v) return v * 2 end },
        Space  = { px = function(v) return v * 2 end },
    }))()

local seen_recent_list
local shelf = {
    _spineFaceOut    = function() return "favorites" end,
    -- Leaning books take room: false is a choice, as face_out's is.
    _spineLean       = function() return false end,
    _spineFaceRecent = function(_s, list) seen_recent_list = list; return { list = list } end,
    _chipListValue   = function(_s, key) return key == "spine_thickness_pct" and 120 or nil end,
    _layoutPrimitives = function() return 16, "second value" end,
    _rowGap          = function(_s, pad) return pad * 3 end,
    _ornDrill        = function() return nil end,   -- the shelf's top level
    _spineSameSize   = function() return true end,
    _spineBookSizes  = function() return { ["/a"] = 80 } end,
    _seriesBoxStyle  = function() return "spines" end,
    -- Off at a shelf's top level: the option is left out, not false.
    _spineInSeries   = function() return false end,
}

t.test("it produces exactly the options the two passes must agree on", function()
    local o = base(shelf, 1000, 300, { "whole", "list" })
    for _i, k in ipairs(SHARED) do
        assert(o[k] ~= nil, "the shared option " .. k .. " is missing")
    end
    local n = 0
    for _k in pairs(o) do n = n + 1 end
    eq(n, #SHARED, "the base carries an option only one pass should set")
end)

t.test("inside a series the plan is told so", function()
    local inside = setmetatable({ _spineInSeries = function() return true end }, { __index = shelf })
    eq(base(inside, 1000, 300, {}).in_series, true)
end)

t.test("the fill budget is the width less both end margins", function()
    eq(base(shelf, 1000, 300, {}).content_w, 1000 - 2 * 30)
end)

t.test("the rest are read, not invented", function()
    local o = base(shelf, 1000, 300, {})
    eq(o.row_h, 300)
    eq(o.gap, 0)
    eq(o.group_gap, 24)
    eq(o.face_out, "favorites")
    eq(o.lean, false)
    eq(o.thickness_pct, 120)
    -- A hanging piece's room includes the row gap above it: the layout's,
    -- so both passes size hanging pieces alike.
    eq(o.hang_gap, 48)
end)

t.test("face-outs are chosen from the list the caller names", function()
    -- The render passes the chip's WHOLE list, not the page it draws;
    -- pagination passes the whole list it plans. Both must name it.
    local whole = { "a", "b" }
    base(shelf, 1000, 300, whole)
    assert(seen_recent_list == whole, "the face-out set was built from another list")
end)

-- ── both callers go through it ─────────────────────────────────────────────

local function planCall(fname)
    local _a, b = fnBody(fname)
    assert(b, fname .. " moved")
    local at = b:find("SpineShelf.plan(", 1, true)
    assert(at, fname .. " no longer calls SpineShelf.plan")
    return b, b:sub(1, at - 1)
end

-- (_spineFirstsOf is the plan behind _spinePageFirsts; _spinePagePlan the
-- one behind the render, _buildSpineRows, and the follow, _spineFollowPage.)
for _i, fname in ipairs({ "_spinePagePlan", "_spineFirstsOf" }) do
    t.test(fname .. " builds its options from _spinePlanBase", function()
        local b = planCall(fname)
        assert(b:find("self:_spinePlanBase(", 1, true),
            fname .. " builds the shared options itself again")
    end)

    t.test(fname .. " sets none of the shared options itself", function()
        -- Only the option building BEFORE the plan call: the render's row
        -- widget has a table of its own further down, with its own gap.
        local _whole, before = planCall(fname)
        local code = before:gsub("%-%-[^\n]*", "")
        for _j, k in ipairs(SHARED) do
            assert(not code:find("opts%." .. k .. "%s*="),
                fname .. " overrides the shared " .. k .. ", so the passes can disagree")
            assert(not code:find("\n%s+" .. k .. "%s*=%s"),
                fname .. " still writes " .. k .. " into a table of its own")
        end
    end)
end

t.test("the render adds only its row count, where it resumes, and its page", function()
    local b = planCall("_spinePagePlan")
    assert(b:find("opts.n_rows     = n_rows", 1, true), "the render's row count")
    assert(b:find("opts.skip       = self:_spineSkip()", 1, true), "where it resumes")
    assert(b:find("opts.page_index = self.page", 1, true), "which page it is")
end)

t.test("pagination adds an unbounded plan, how it is cut, and no balancing", function()
    local b = planCall("_spineFirstsOf")
    assert(b:find("opts.n_rows        = math.huge", 1, true))
    assert(b:find("opts.rows_per_page = self:_nShelves()", 1, true))
    assert(b:find("opts.balance       = false", 1, true))
end)

t.test("the render's row widget uses the same book gap the plan did", function()
    local _a, b = fnBody("_buildSpineRows")
    assert(b, "_buildSpineRows moved")
    assert(b:find("local gap = opts.gap", 1, true),
        "the row widget computes its own gap, a second source for one number")
end)

t.test("the render and the follow plan a page only through _spinePagePlan", function()
    for _i, fname in ipairs({ "_buildSpineRows", "_spineFollowPage" }) do
        local _a, b = fnBody(fname)
        assert(b, fname .. " moved")
        assert(not b:find("SpineShelf.plan(", 1, true), fname .. " plans a page with options of its own")
        assert(b:find("_spinePagePlan(", 1, true), fname .. " does not plan through _spinePagePlan")
    end
    -- The rows build takes the plan as it is: no option of its own on top.
    local _a, b = fnBody("_buildSpineRows")
    local code = b:gsub("%-%-[^\n]*", "")
    for _j, k in ipairs(SHARED) do
        assert(not code:find("opts%." .. k .. "%s*="), "_buildSpineRows overrides the shared " .. k)
    end
end)


-- ── Untidy shelf > Twisted stacks: paint only ──────────────────────────────
-- A twist moves no book along the row, so pagination never plans with it:
-- the render asks once a page and hands every row it, as the Shelf module
-- hands its own rows the shelf's choice.

-- realTwistFor() -> SpineShelf.twistFor as written, run alone.
local function realTwistFor() return helpers.realSpineShelfFn("twistFor") end

t.test("_spineTwistStacks asks the shelf's Twisted stacks", function()
    local args, b = fnBody("_spineTwistStacks")
    assert(b, "BookshelfWidget:_spineTwistStacks is missing")
    local tabs = {
        stacks = { id = "stacks", spine_untidy = "stacks" },
        lean   = { id = "lean", spine_untidy = "lean" },
        both   = { id = "both", spine_untidy = "both" },
    }
    local TabModel = { getById = function(id) return tabs[id] end }
    local SS_ = { twistFor = realTwistFor() }
    local fn = assert(load("return function(self" .. (args ~= "" and ", " .. args or "") .. ")\n"
        .. b .. "\nend", "_spineTwistStacks", "t", {
        require = function(name)
            if name == "lib/bookshelf_tab_model" then return TabModel end
            assert(name == "lib/bookshelf_spine_shelf", "unexpected require " .. name)
            return SS_
        end,
    }))()
    local function on(chip, boxed, arranging)
        return fn({ chip = chip, _arranging = arranging,
                    _inBoxSet = function() return boxed == true end })
    end
    eq(on("stacks"), true)
    eq(on("both"), true)
    eq(on("lean"), false, "a lean-only shelf twists its stacks")
    eq(on("gone"), false, "no such shelf")
    eq(on("stacks", true), false, "inside a box set")
    eq(on("stacks", false, true), true, "twists stay while arranging: paint only, taps follow")
end)

t.test("the render asks for Twisted stacks once and hands every row it", function()
    local _a, b = fnBody("_buildSpineRows")
    local code = b:gsub("%-%-[^\n]*", "")
    local n = 0
    for _ in code:gmatch("self:_spineTwistStacks%(%)") do n = n + 1 end
    eq(n, 1, "asked other than once a page")
    local loop = code:find("for r = 1, n_rows do", 1, true)
    assert(loop, "the row loop moved")
    assert(code:find("self:_spineTwistStacks()", 1, true) < loop, "asked inside the row loop")
    local var = code:match("local%s+([%w_]+)%s*=%s*self:_spineTwistStacks%(%)")
    assert(var, "the answer is not kept in a local")
    local call = code:match("SpineShelf%.rowWidget(%b{})", loop)
    assert(call, "no rowWidget call in the row loop")
    assert(call:find("[{,%s]twist_stacks%s*=%s*" .. var .. "%s*[,}]"), "the rows are not handed twist_stacks")
end)

t.test("a Shelf module's rows twist as the shelf's own do", function()
    local card = io.open("micromodules/shelf.lua"):read("*a")
    local body = assert(card:match("\nlocal function spineBody%(.-\nend\n"), "spineBody moved")
    local code = body:gsub("%-%-[^\n]*", "")
    local call = code:match("SpineShelf%.rowWidget(%b{})")
    assert(call, "the module builds no spine rows")
    assert(call:find("[{,%s]twist_stacks%s*=%s*SpineShelf%.twistFor%(tab%)%s*[,}]"),
           "the module's rows are not handed the shelf's Twisted stacks")
end)

t.test("pagination never plans with twists", function()
    local _a, b = fnBody("_spinePlanBase")
    assert(b, "_spinePlanBase moved")
    assert(not b:find("twist", 1, true), "_spinePlanBase plans with twisted stacks")
end)

t.done()
