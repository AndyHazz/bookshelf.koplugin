-- tests/_test_sources.lua
-- The shelf source registry (lib/bookshelf_sources, issue 452): what a plugin's
-- spec must look like, how a broken one degrades, and the questions the rest of
-- Bookshelf asks it.
package.path = "./?.lua;./?/init.lua;" .. package.path
local warned = {}
package.loaded["logger"] = { dbg = function() end, info = function() end,
                              warn = function(...) warned[#warned + 1] = table.concat({ ... }, " ") end,
                              err = function() end }

local t  = dofile("tests/_helpers.lua").runner()
local eq = dofile("tests/_helpers.lua").eq
package.loaded["lib/bookshelf_sources"] = nil
local Sources = require("lib/bookshelf_sources")

local function spec(over)
    local s = {
        api = 1,
        label = function() return "Demo" end,
        available = function() return true end,
        list = function() return { { title = "B", filepath = "/d/b" }, { title = "A", filepath = "/d/a" } } end,
    }
    for k, v in pairs(over or {}) do s[k] = v end
    return s
end

t.test("the built-in Kindle and Kobo sources are registered", function()
    Sources._reset()
    assert(Sources.get("kindle"), "kindle")
    assert(Sources.get("kobo"), "kobo")
    assert(Sources.get("kobo").picker ~= false, "Kobo is an ordinary picker row, not a fixed shelf button")
    assert(Sources.get("kindle").library == true, "Kindle books count as library books")
end)

t.test("a good spec registers; a bad one is refused with a reason", function()
    Sources._reset()
    assert(Sources.register("demo", spec()))
    local ok, why = Sources.register("demo2", spec({ list = "nope" }))
    assert(not ok and why:match("list"), why)
    ok, why = Sources.register("opds", spec())
    assert(not ok and why:match("built%-in"), "a built-in kind must not be taken over")
    ok, why = Sources.register("has space", spec())
    assert(not ok, "ids are short words")
    ok, why = Sources.register("future", spec({ api = Sources.API + 1 }))
    assert(not ok and why:match("API"), "a spec for a newer contract is refused")
    ok, why = Sources.register("demo3", spec({ open = 42 }))
    assert(not ok and why:match("open"), "an optional hook must be a function when given")
end)

t.test("search: an optional hook, a function when given", function()
    Sources._reset()
    assert(Sources.register("srch", spec({ search = function() return true end })))
    local ok, why = Sources.register("srch2", spec({ search = "yes" }))
    assert(not ok and why:match("search"), why)
end)

t.test("search anywhere: both hooks needed, and only while available", function()
    Sources._reset()
    local avail = true
    local run = function() return true end
    local text = function() return "Search Demo" end
    assert(Sources.register("anyw", spec({ search_anywhere = run, search_anywhere_text = text,
        available = function() return avail end })))
    assert(Sources.register("half", spec({ search_anywhere = run })))
    assert(Sources.register("plain", spec()))
    local ok, why = Sources.register("bad", spec({ search_anywhere = "yes" }))
    assert(not ok and why:match("search_anywhere"), why)
    eq(table.concat(Sources.searchAnywhereIds(), ","), "anyw")
    avail = false
    eq(#Sources.searchAnywhereIds(), 0, "an unavailable source offers nothing")
    Sources._reset()
end)

t.test("every kind the shelf editor names itself is reserved (5.4: shelves, none)", function()
    Sources._reset()
    local f = assert(io.open("lib/bookshelf_chip_editor.lua"))
    local src = f:read("*a"); f:close()
    local block = assert(src:match("\nSOURCE_LABEL = {(.-)\n}"), "SOURCE_LABEL table")
    local n = 0
    for kind in block:gmatch("\n%s+([%w_]+)%s*=%s*function") do
        n = n + 1
        assert(not Sources.register(kind, spec()),
            kind .. " is a built-in kind and must not be taken over")
    end
    assert(n >= 20, "found the SOURCE_LABEL keys (" .. n .. ")")
    Sources._reset()
end)

t.test("list stamps source_kind and passes the shelf's own source table", function()
    Sources._reset()
    local seen
    Sources.register("demo", spec({ list = function(src) seen = src; return { { title = "X" } } end }))
    local books = Sources.list("demo", { kind = "demo", id = "lib-7" })
    eq(#books, 1)
    eq(books[1].source_kind, "demo")
    eq(seen.id, "lib-7")
end)

t.test("an unavailable, missing or throwing source lists nothing", function()
    Sources._reset()
    Sources.register("off", spec({ available = function() return false end,
                                   list = function() error("must not be asked") end }))
    eq(Sources.list("off"), nil)
    eq(Sources.list("nothing-here"), nil)
    warned = {}
    Sources.register("boom", spec({ list = function() error("server down") end }))
    eq(Sources.list("boom"), nil)
    assert(#warned > 0 and warned[1]:match("server down"), "a throw is logged")
    Sources.register("junk", spec({ list = function() return { "not a record", { title = "ok" } } end }))
    eq(#Sources.list("junk"), 1)
end)

t.test("the picker offers available sources that did not opt out", function()
    Sources._reset()
    Sources.register("demo", spec())
    Sources.register("hidden", spec({ picker = false }))
    Sources.register("gone", spec({ available = function() return false end }))
    local ids = table.concat(Sources.pickerIds(), ",")
    assert(ids:match("demo"), ids)
    assert(not ids:match("hidden") and not ids:match("gone"), ids)
end)

t.test("library sources need the opt-in AND a shelf that uses them", function()
    Sources._reset()
    Sources.register("lib", spec({ library = true }))
    Sources.register("nolib", spec())
    eq(#Sources.libraryIds({}), 0)
    local ids = Sources.libraryIds({ { source = { kind = "lib" } }, { source = { kind = "nolib" } } })
    eq(table.concat(ids, ","), "lib")
end)

t.test("ownerOf: the stamp first, then each source's own test", function()
    Sources._reset()
    Sources.register("demo", spec({ owns = function(b) return b.demo_id ~= nil end }))
    eq(Sources.ownerOf({ source_kind = "demo" }), "demo")
    eq(Sources.ownerOf({ demo_id = 3 }), "demo", "a rebuilt record without the stamp")
    eq(Sources.ownerOf({ is_kindle = true }), "kindle")
    eq(Sources.ownerOf({ filepath = "/x.epub" }), nil)
end)

t.test("invalidate reaches every source, and a throwing one does not stop the rest", function()
    Sources._reset()
    local got = {}
    Sources.register("a", spec({ invalidate = function() error("x") end }))
    Sources.register("b", spec({ invalidate = function(fp) got[#got + 1] = fp end }))
    Sources.invalidate("/f")
    eq(got[1], "/f")
end)

t.test("the plugin entry point hands off to the registry", function()
    local main = io.open("main.lua"):read("*a")
    assert(main:match("Bookshelf%.SOURCE_API = require%(\"lib/bookshelf_sources\"%)%.API"))
    assert(main:match("function Bookshelf:registerSource%(id, spec%)"))
end)

t.test("fetch mode: exactly one of list or fetch", function()
    Sources._reset()
    local both = spec({ fetch = function() return {} end })
    local ok, why = Sources.register("both", both)
    assert(not ok and why:match("one of"), why)
    local none = spec(); none.list = nil
    ok, why = Sources.register("neither", none)
    assert(not ok and why:match("one of"), why)
    local paged = spec({ fetch = function() return {} end }); paged.list = nil
    assert(Sources.register("paged", paged))
    assert(Sources.isPaged("paged") and not Sources.isPaged("kindle"))
end)

-- Issue 588: a fetch-mode source may opt in to Spines (spec.spines = true).
-- List mode always has them; fetch mode without the opt-in keeps the
-- catalogue rule (no spines), so nothing changes for a source that did not ask.
t.test("Spines: list mode yes, fetch mode only when the source opts in", function()
    Sources._reset()
    local plain = spec({ fetch = function() return {} end }); plain.list = nil
    assert(Sources.register("plain", plain))
    local opted = spec({ fetch = function() return {} end, spines = true }); opted.list = nil
    assert(Sources.register("opted", opted))
    assert(Sources.register("kindle", spec()))
    eq(Sources.spinesOk("kindle"), true, "a list-mode source lost its spines")
    eq(Sources.spinesOk("plain"), false, "a fetch-mode source that did not opt in got spines")
    eq(Sources.spinesOk("opted"), true, "a fetch-mode source that opted in got no spines")
    eq(Sources.spinesOk("all"), true, "Bookshelf's own sources lost their spines")
    local bad = spec({ fetch = function() return {} end, spines = "yes" }); bad.list = nil
    local ok, why = Sources.register("bad", bad)
    assert(not ok and why:match("spines"), "a non-boolean spines was accepted: " .. tostring(why))
end)

t.test("fetch passes source, drill, offset and limit, and dresses folder records", function()
    Sources._reset()
    local got
    local paged = spec({ fetch = function(src, drill, off, lim)
        got = { src = src, drill = drill, off = off, lim = lim }
        return { { title = "Series A", is_folder = true, id = "s1", drill = { series = "s1" } },
                 { title = "Book", filepath = "komga://book/9" } }, 40
    end })
    paged.list = nil
    Sources.register("komga", paged)
    local items, total = Sources.fetch("komga", { kind = "komga", library = "L" }, { series = "x" }, 20, 10)
    eq(total, 40)
    eq(got.src.library, "L"); eq(got.drill.series, "x"); eq(got.off, 20); eq(got.lim, 10)
    local f = items[1]
    eq(f.kind, "opds_nav"); assert(f.is_opds_nav and f.source_nav, "folder draws as a nav tile")
    eq(f.label, "Series A"); eq(f.source_kind, "komga")
    assert(f.filepath:match("^komga://nav/"), "a folder gets a stable pseudo-path: " .. tostring(f.filepath))
    eq(Sources.drillFor(f).series, "s1", "the record's own drill entry is the default")
    eq(items[2].kind, nil, "a book stays a book")
end)

-- Issue 588: on Spines a folder record may carry its member records in
-- `books`, and stands as a run of their spines. The members are the source's
-- books as much as top-level ones, so they carry its stamp too: opening a
-- remote member and its long-press info find their way back.
t.test("a folder's member books carry the source's stamp", function()
    Sources._reset()
    local paged = spec({ fetch = function()
        return { { title = "Saga", is_folder = true, id = "s1",
                   books = { { title = "Saga 1", filepath = "komga://book/1" },
                             { title = "Saga 2", filepath = "komga://book/2", source_kind = "other" } } } }
    end })
    paged.list = nil
    Sources.register("komga", paged)
    local items = Sources.fetch("komga", { kind = "komga" }, nil, 0, 1000000)
    local m = items[1].books
    eq(m[1].source_kind, "komga", "a member book lost its way back to the source")
    eq(m[2].source_kind, "other", "a member's own stamp was overwritten")
end)

t.test("open_folder decides the drill entry when given", function()
    Sources._reset()
    local paged = spec({ fetch = function() return {} end,
                         open_folder = function(rec) return { label = "In " .. rec.title, id = rec.id } end })
    paged.list = nil
    Sources.register("komga", paged)
    local d = Sources.drillFor({ source_kind = "komga", title = "X", id = 7 })
    eq(d.label, "In X"); eq(d.id, 7)
end)

t.test("remote paths: OPDS always, a registered prefix once registered", function()
    Sources._reset()
    assert(Sources.isRemotePath("OPDS://abc/1"))
    assert(not Sources.isRemotePath("komga://book/1"))
    assert(not Sources.isRemotePath("/mnt/us/book.epub"))
    local ok, why = Sources.register("bad", spec({ remote_prefix = "no-scheme" }))
    assert(not ok and why:match("remote_prefix"), why)
    Sources.register("komga", spec({ remote_prefix = "komga://" }))
    assert(Sources.isRemotePath("komga://book/1"))
    Sources.unregister("komga")
    assert(not Sources.isRemotePath("komga://book/1"), "the prefix goes with the source")
end)

t.test("changed reaches the named listener, and a newer one replaces it", function()
    local a, b = 0, 0
    Sources.onChanged("widget", function() a = a + 1 end)
    Sources.onChanged("widget", function(id) b = b + 1; eq(id, "komga") end)
    Sources.changed("komga")
    eq(a, 0); eq(b, 1)
    Sources.onChanged("widget", nil)
end)

local function fetchSpec(over)
    local s = spec({ list = false, fetch = function() return {} end })
    s.list = nil
    for k, v in pairs(over or {}) do s[k] = v end
    return s
end

t.test("editor_rows: a fetch-mode source's buttons, capped at 3 rows of 3", function()
    Sources._reset()
    local btn = function(n) return { text = "b" .. n, callback = function() end } end
    assert(Sources.register("demo", fetchSpec({ editor_rows = function(draft)
        assert(draft.source.kind == "demo", "the draft is passed in")
        return {
            { btn(1), btn(2), btn(3), btn(4) },
            { { text = "no callback" }, 42 },       -- nothing usable: row dropped
            { btn(5) }, { btn(6) }, { btn(7) },
        }
    end })))
    local rows = Sources.editorRows("demo", { source = { kind = "demo" } })
    eq(#rows, 3)
    eq(#rows[1], 3)
    eq(rows[2][1].text, "b5")
    eq(rows[3][1].text, "b6")
end)

t.test("editor_rows: none for list mode, a missing hook, or one that throws", function()
    Sources._reset()
    local rows_fn = function() return { { { text = "x", callback = function() end } } } end
    assert(Sources.register("listed", spec({ editor_rows = rows_fn })))
    eq(Sources.editorRows("listed", { source = { kind = "listed" } }), nil)
    assert(Sources.register("plain", fetchSpec()))
    eq(Sources.editorRows("plain", { source = { kind = "plain" } }), nil)
    assert(Sources.register("broken", fetchSpec({ editor_rows = function() error("boom") end })))
    eq(Sources.editorRows("broken", { source = { kind = "broken" } }), nil)
    local ok = Sources.register("bad", fetchSpec({ editor_rows = "nope" }))
    assert(not ok, "a non-function editor_rows is refused")
end)

t.test("editor_rows: a button's text may be a function of the draft, guarded", function()
    local draft = { source = { kind = "demo", list = "On Deck" } }
    eq(Sources.buttonText({ text = function(d) return "List: " .. d.source.list end }, draft), "List: On Deck")
    eq(Sources.buttonText({ text = "Sort" }, draft), "Sort")
    eq(Sources.buttonText({ text = function() error("boom") end }, draft), "")
    eq(Sources.buttonText({ text = function() return 5 end }, draft), "")
end)

t.done()
