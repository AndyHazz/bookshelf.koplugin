-- tests/_test_theme_library.lua
-- The Theme library (lib/bookshelf_theme_library): one card per theme, with
-- what it brings (the Theme menu rows' icons for the parts it has, nothing
-- for a part it has not), its description and its hero ornament; the choice in use marked; a
-- missing pack listed but not chosen again. One picker for the library and
-- every shelf. Building the cards decodes nothing.
-- Usage (from plugin root): lua tests/_test_theme_library.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
package.loaded["logger"] = { dbg = function() end, info = function() end,
                             warn = function() end, err = function() end }
-- Source strings, whatever the machine's locale.
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local DOT = " \xC2\xB7 "
-- A summary's icons (maintainer, 2026-10-09, variant B): the Theme menu
-- rows', a part's name or count after a no-break space, parts set apart by
-- space.
local MI = dofile("lib/bookshelf_menu_icons.lua")
local NB = "\xC2\xA0"
local GAP = NB .. NB .. "  "
local function ic(g, s) return s and (g .. NB .. s) or g end
local function row(...) return table.concat({ ... }, GAP) end

-- The theme scan, as bookshelf_theme_pack reports it.
local themes = {
    Macabre = { exists = true, wallpaper = { base = "wallpaper.png" }, planks = { { name = "Gothic Stone" } },
                manifest = { name = "Macabre", description = "Candles and skulls.", shelf = "dark",
                             hero = "munch - the scream" } },
    Planks  = { exists = true, planks = { {}, {}, {} } },
    Ukiyo   = { exists = true, colours = { day = {}, night = {} }, manifest = { name = "Ukiyo-e", shelf = "light" } },
    Autumn  = { exists = true, planks = {} },
    -- Nothing a card can name: no wallpaper, plank, colours, pieces or shelf.
    Empty   = { exists = true, planks = {} },
}
local library, mine_wall, mine_plank = "mine", "forest.png", { name = "Oak" }
local TP = { MINE = "mine", PLAIN = "plain" }
function TP.theme(p) return themes[p] or { exists = false, planks = {} } end
function TP.packOf(v) if v == nil or v == "mine" or v == "plain" then return nil end return v end
function TP.mineWallpaper() return mine_wall end
function TP.isPackName(n) return type(n) == "string" and n:sub(1, 11) == "theme-pack\1" end
function TP.minePlank() return mine_plank end
function TP.plankLabel(p) return p.name end
function TP.themeName(v)
    if v == nil or v == "mine" then return "Custom theme" end
    if v == "plain" then return "Plain" end
    if not themes[v] then return v .. " (missing)" end
    return (themes[v].manifest and themes[v].manifest.name) or v
end
function TP.choiceList(cur, shelf)
    local o = {}
    if shelf then o[1] = { same = true } end
    if TP.packOf(cur) and not themes[cur] then o[#o + 1] = { value = cur, missing = true } end
    for _i, v in ipairs({ "mine", "plain", "Macabre", "Ukiyo", "Autumn" }) do o[#o + 1] = { value = v } end
    return o
end
function TP.choiceLabel(v) if v == nil then return "Default theme" end return TP.themeName(v) end
function TP.libraryChoice() return library end
function TP.libraryTheme() return themes[library] and library or (TP.packOf(library) and "mine" or library) end
TP.rescans = 0
function TP.rescan() TP.rescans = TP.rescans + 1 end
function TP.addThemeLabel() return "Add theme pack\xE2\x80\xA6" end
function TP.showAddThemeInfo(o) TP.add_info = (TP.add_info or 0) + 1; TP.add_opts = o end
-- The reader's edits to each theme (bookshelf_theme_pack EDITABLE THEMES).
local edits = {}
function TP.editsOf(th) return edits[th] end
function TP.hasEdits(th) return edits[th] ~= nil end

-- The ornament scan: names and headers only. Rendering must not happen while
-- the cards are listed.
local function piece(pack, file) return { pack = pack, file = file, name = (pack and (pack .. "/") or "") .. file,
                                          path = "/o/" .. (pack and (pack .. "/") or "") .. file } end
-- File times: B07 is Autumn's newest; the starter cactus is newer than
-- everything but switched off.
local mtimes = { ["/o/Autumn/B07.png"] = 300, ["/o/Autumn/B03.png"] = 200, ["/o/cactus.svg"] = 900,
                 ["/o/Macabre/A01.png"] = 100, ["/o/Autumn/B01.png"] = 50 }
local off = { ["cactus.svg"] = true }
package.loaded["libs/libkoreader-lfs"] = { attributes = function(p, what)
    if what == "modification" then return mtimes[p] or 1 end end }
local all = {}
for i = 1, 55 do all[#all + 1] = piece("Macabre", string.format("A%02d.png", i)) end
all[#all + 1] = piece("Macabre", "Munch - The Scream.png")
for i = 1, 27 do all[#all + 1] = piece("Autumn", string.format("B%02d.png", i)) end
all[#all + 1] = piece("Ukiyo", "Wave.png")
local on = { piece("Autumn", "B01.png"), piece(nil, "cactus.svg"), piece("Macabre", "A01.png") }
local listAll_calls = 0
local Orn = {
    COLLECTION_ICON = "\xEF\x83\xB4",
    -- The settings deferral (Orn.beginDeferred): written once on close.
    _defer = false, deferred = {},
    beginDeferred = function() local O = package.loaded["test/orn"]; O._defer = true; O.deferred[#O.deferred + 1] = "begin" end,
    endDeferred = function() local O = package.loaded["test/orn"]; O._defer = false; O.deferred[#O.deferred + 1] = "end" end,
    listAll = function() listAll_calls = listAll_calls + 1; return all, { "Autumn", "Macabre", "Planks", "Ukiyo" } end,
    list = function() return on end,
    displayName = function(e) return (e.file:gsub("%.[^%.]+$", "")) end,
    isOff = function(name) return off[name] == true end,
    render = function() error("an ornament was decoded while the cards were listed") end,
    contentBox = function() error("an ornament was probed while the cards were listed") end,
}
package.loaded["test/orn"] = Orn
local TL = dofile("lib/bookshelf_theme_library.lua")
TL._tp, TL._orn = TP, Orn
-- The cup overhangs its advance: a second no-break space after it.
local function orn(n) return ic(Orn.COLLECTION_ICON .. NB, tostring(n)) end

t.test("a pack's summary names only the parts it has, its pieces counted", function()
    -- 56 = the 55 plus the hero
    eq(TL.summary("Macabre"), row(MI.WALLPAPER, MI.PLANK, orn(56), MI.DARK))
    eq(TL.summary("Planks"), ic(MI.PLANK, "3"), "a pack of planks")
    eq(TL.summary("Ukiyo"), row(MI.COLORS, orn(1), MI.LIGHT))
    eq(TL.summary("Autumn"), orn(27), "a pack of ornaments only says so by what it lists")
end)

t.test("a part a theme does not have is left out, icon and all; nothing to say is no summary", function()
    -- Maintainer, 2026-10-09: "instead of e.g. wallpaper icon and 'none'
    -- just don't show icon/label if that pack doesn't include wallpaper".
    for _i, th in ipairs({ "mine", "plain", "Macabre", "Planks", "Ukiyo", "Autumn" }) do
        local s = TL.summary(th)
        assert(not s:find("None", 1, true) and not s:find("No ", 1, true), th .. " names a part it has not: " .. s)
    end
    eq(TL.summary("Planks"):find(MI.WALLPAPER, 1, true), nil, "a wallpaper icon on a pack without one")
    eq(TL.summary("Planks"):find(Orn.COLLECTION_ICON, 1, true), nil, "an ornaments icon on a pack without pieces")
    eq(TL.summary("Empty"), nil, "a pack with nothing to name says something")
    edits.Empty = { keys = {} }
    eq(TL.summary("Empty"), "Edited", "an edited pack with nothing to name")
    edits.Empty = nil
    -- A Default theme card following it says which, and nothing after.
    local saved = library; library = "Empty"
    eq(TL.items{ shelf = "Home", current = nil }[1].summary, "Uses: Empty")
    library = saved
end)

t.test("off Spines, a pack of ornaments only says where they show; nothing else does", function()
    -- Maintainer, 2026-10-08: Autumn chosen for a Covers shelf changed
    -- nothing to be seen, and its card did not say why.
    eq(TL.summary("Autumn", false), orn(27) .. " (Spines shelves only)")
    eq(TL.summary("Autumn", true), orn(27))
    eq(TL.summary("Autumn"), orn(27), "no shelf to ask: no note")
    eq(TL.summary("Macabre", false), TL.summary("Macabre"), "a theme with other parts got the note")
    eq(TL.summary("Ukiyo", false), TL.summary("Ukiyo"), "a theme with colors got the note")
    eq(TL.summary("mine", false), TL.summary("mine")); eq(TL.summary("plain", false), TL.summary("plain"))
    local items = TL.items{ current = "mine", spines = false }
    eq(items[5].summary, orn(27) .. " (Spines shelves only)", "the cards are not told the shelf's style")
end)

t.test("the shelf's style is asked of the shelf on screen", function()
    local S = { _bw = { _isSpineMode = function() return false end } }
    package.loaded["lib/bookshelf_settings"] = S
    eq(TL.spinesShown(), false)
    S._bw._isSpineMode = function() return true end
    eq(TL.spinesShown(), true)
    package.loaded["lib/bookshelf_settings"] = nil
    eq(TL.spinesShown(), nil, "no shelf: no answer")
end)

t.test("light or dark only when the pack's theme.json says", function()
    eq(TL.summary("Autumn"):find(MI.DARK, 1, true), nil)
    eq(TL.summary("Autumn"):find(MI.LIGHT, 1, true), nil)
    assert(TL.summary("Macabre"):find(MI.DARK, 1, true), "a dark pack is not the moon")
end)

t.test("Custom theme is summed up from the reader's own settings; Plain is fixed", function()
    mine_wall, mine_plank = "forest.png", { name = "Oak" }
    -- The wallpaper by its name, as the Wallpaper row names it; "Your
    -- wallpaper" said nothing (maintainer, 2026-10-09).
    eq(TL.summary("mine"), row(ic(MI.WALLPAPER, "forest"), ic(MI.PLANK, "Oak"), orn(3)))
    mine_wall = "theme-pack\1Macabre\1wallpaper.png"
    eq(TL.summary("mine"):sub(1, #ic(MI.WALLPAPER, "Macabre pack") + #NB), ic(MI.WALLPAPER, "Macabre pack") .. NB,
        "a pack's picture is not named by its pack")
    -- No wallpaper: left out, not "None".
    mine_wall = nil
    eq(TL.summary("mine"), row(ic(MI.PLANK, "Oak"), orn(3)))
    mine_plank = nil
    local saved = on; on = {}
    eq(TL.summary("mine"), ic(MI.PLANK, "Plain color"), "a plain color plank is still a plank")
    on = saved; mine_wall, mine_plank = "forest.png", { name = "Oak" }
    eq(TL.summary("plain"), ic(MI.PLANK, "Oak"), "Plain names more than its oak plank")
    eq(TL.summary("Gone"), nil, "a missing pack has nothing to say")
end)

t.test("the hero: theme.json's (any case), else the newest piece switched on; none for Plain", function()
    -- Maintainer, 2026-10-07: skip pieces switched off (the starter cacti) and
    -- show the most recently added or changed piece, not the first by name.
    TL._hero_cache = {}
    eq(TL.hero("Macabre").file, "Munch - The Scream.png")
    eq(TL.hero("Autumn").file, "B07.png", "no hero named: not the newest piece")
    eq(TL.hero("Planks"), nil, "a pack without pieces has no hero")
    eq(TL.hero("mine").file, "A01.png", "Custom theme showed a piece switched off, or not its newest on")
    eq(TL.hero("plain"), nil)
    -- A pack's pieces are switched in its own edited set (editable themes,
    -- 2026-10-08); the collection's switches are Custom theme's.
    off["Autumn/B07.png"] = true; TL._hero_cache = {}
    eq(TL.hero("Autumn").file, "B07.png", "the collection's switch reached a pack's hero")
    off["Autumn/B07.png"] = nil
    local set = {}
    for _i, e in ipairs(all) do if e.pack == "Autumn" and e.file ~= "B07.png" then set[e.name] = true end end
    edits.Autumn = { pieces = set }; TL._hero_cache = {}
    eq(TL.hero("Autumn").file, "B03.png", "a piece switched off is still the hero")
    edits.Macabre = { pieces = { ["Macabre/A01.png"] = true } }; TL._hero_cache = {}
    eq(TL.hero("Macabre").file, "A01.png", "the named hero is shown though switched off")
    -- Plain with pieces switched on deals them: its card shows one.
    edits.plain = { pieces = { ["Autumn/B03.png"] = true } }
    eq(TL.hero("plain").file, "B03.png", "Plain's edited set has no hero")
    edits.Autumn, edits.Macabre, edits.plain = nil, nil, nil; TL._hero_cache = {}
end)

t.test("a pack or Plain the reader has edited says Edited first; Custom theme never does", function()
    edits.Macabre = { keys = { wallpaper_default = "leaves.png" } }
    eq(TL.summary("Macabre"), "Edited" .. TL.ICON_SEP .. row(MI.WALLPAPER, MI.PLANK, orn(56), MI.DARK))
    edits.Autumn = { keys = { progress_fill = { hex = "#00AA00" } } }
    eq(TL.summary("Autumn", false), "Edited" .. TL.ICON_SEP .. orn(27) .. " (Spines shelves only)")
    edits.plain = { keys = {} }
    eq(TL.summary("plain"), "Edited" .. TL.ICON_SEP .. ic(MI.PLANK, "Oak"))
    edits.mine = { keys = {} }
    eq(TL.summary("mine"):find("Edited", 1, true), nil, "Custom theme says Edited")
    local items = TL.items{ current = "mine" }
    eq(items[3].summary:sub(1, 6), "Edited", "the card does not say Edited")
    assert(not TL.summary("Macabre"):find(DOT, 1, true), "a dot between Edited and the icons")
    -- Between two words the dot stays: "Uses: Macabre · Edited".
    library = "Macabre"
    local shelf = TL.items{ shelf = "Home", current = nil }
    eq(shelf[1].summary:sub(1, #("Uses: Macabre" .. DOT .. "Edited")), "Uses: Macabre" .. DOT .. "Edited")
    -- A sub-shelf's first card follows its shelf of shelves, not the default.
    local sub = TL.items{ shelf = "Sci-fi", current = nil,
                          follow = { title = "Same as Fiction", shows = "plain" } }
    eq(sub[1].title, "Same as Fiction"); eq(sub[1].shows, "plain")
    eq(sub[1].summary:sub(1, #"Uses: Plain"), "Uses: Plain")
    library = "mine"
    edits.Macabre, edits.Autumn, edits.plain, edits.mine = nil, nil, nil, nil
    eq(TL.summary("Macabre"):find("Edited", 1, true), nil, "a theme reset still says Edited")
end)

t.test("the library's cards: the reader's own, Plain, each theme; titled by name, described by theme.json", function()
    library = "Macabre"
    local items = TL.items{ current = "Macabre" }
    local titles = {}
    for i, it in ipairs(items) do titles[i] = it.title end
    eq(table.concat(titles, ","), "Custom theme,Plain,Macabre,Ukiyo-e,Autumn")
    eq(items[3].description, "Candles and skulls.")
    eq(items[1].description, nil); eq(items[5].description, nil)
    eq(items[5].summary, orn(27))
    eq(TL.isCurrent(items[3], "Macabre"), true); eq(TL.isCurrent(items[1], "Macabre"), false)
    eq(TL.indexOf(items, "Macabre"), 3); eq(TL.indexOf(items, "nothing"), 1)
end)

t.test("a missing pack still chosen is listed first, marked, with nothing to show", function()
    local items = TL.items{ current = "Gone" }
    eq(items[1].title, "Gone (missing)"); eq(items[1].missing, true)
    eq(items[1].summary, nil); eq(TL.isCurrent(items[1], "Gone"), true)
    eq(#TL.items{ current = "Macabre" }, 5, "a missing pack listed when it is not the choice")
end)

t.test("a shelf's cards start with Default theme, which shows the default's theme", function()
    library = "Macabre"
    local items = TL.items{ shelf = "Home", current = nil }
    -- Maintainer, 2026-10-08: it read as a second "Custom theme" card. Named
    -- for following, the theme it follows first in its summary. "Default",
    -- not "library", the picker's own name (maintainer, 2026-10-09).
    eq(items[1].same, true); eq(items[1].title, "Default theme")
    eq(items[1].shows, "Macabre")
    -- A word before icons is set apart by their spacing, not a dot (a dot
    -- against an icon sat oddly, maintainer 2026-10-10).
    eq(items[1].summary, "Uses: Macabre" .. TL.ICON_SEP .. TL.summary("Macabre"))
    eq(items[1].description, "Candles and skulls.")
    eq(TL.isCurrent(items[1], nil), true); eq(TL.isCurrent(items[2], nil), false)
    eq(TL.isCurrent(items[1], "mine"), false, "a shelf on Custom theme read as following the default")
    local gone = TL.items{ shelf = "Home", current = "Gone" }
    eq(gone[2].missing, true); eq(TL.indexOf(gone, "Gone"), 2)
end)

t.test("listing the cards decodes nothing: counts from the scan, heroes only at paint", function()
    -- Orn.render and Orn.contentBox raise here; every card of every kind
    -- is built without them.
    for _i, ctx in ipairs({ { current = "mine" }, { shelf = "Home" }, { current = "Gone" } }) do
        local ok, err = pcall(TL.items, ctx)
        assert(ok, tostring(err))
    end
end)

-- ── The picker ──────────────────────────────────────────────────────────
local shown, dirty, tasks = {}, {}, {}
package.loaded["ui/uimanager"] = {
    show = function(_u, w) shown[#shown + 1] = w end,
    close = function(_u, w) w.closed = true; if w.config.on_closed then w.config.on_closed() end end,
    setDirty = function(_u, w, mode) dirty[#dirty + 1] = tostring(w) .. ":" .. tostring(mode) end,
    scheduleIn = function(_u, secs, fn) tasks[#tasks + 1] = { secs = secs, fn = fn } end,
    tickAfterNext = function(_u, fn) tasks[#tasks + 1] = { secs = 0, after_paint = true, fn = fn } end,
    unschedule = function(_u, fn)
        for i = #tasks, 1, -1 do if tasks[i].fn == fn then table.remove(tasks, i) end end
    end,
}
-- runTasks() -> how many scheduled tasks ran (the UIManager's next turn).
local function runTasks()
    local due = tasks
    tasks = {}
    for _i, task in ipairs(due) do task.fn() end
    return #due
end
package.loaded["device"] = { screen = { getWidth = function() return 1236 end, getHeight = function() return 1648 end,
                                        scaleBySize = function(_s, v) return math.floor(v * 1.875) end } }
package.loaded["lib/bookshelf_space"] = { px = function(v) return v end }
package.loaded["lib/bookshelf_library_modal"] = {
    rowsForShare = function() return 6 end,
    new = function(_c, o)
        o.refreshes = 0
        function o:refresh() self.refreshes = self.refreshes + 1 end
        -- A keys device: LibraryModal seeds the focus unless the caller
        -- asks for it on the first key press (focus_on_key).
        if not o.config.focus_on_key then o._dpad_idx = 1 end
        return o
    end,
}

local function open(opts)
    shown, dirty, tasks = {}, {}, {}
    local m = TL.show(opts)
    return m, m.config
end

t.test("the default's picker: titled Default theme, opens on page 1 always, Add theme pack, Reset, Close", function()
    library = "Autumn"
    local before = TP.rescans
    local m, c = open{ current = function() return library end, choose = function(v) library = v end }
    eq(TP.rescans, before + 1, "a pack copied in since start-up is not seen")
    -- Named for what it sets, as its row is (maintainer, 2026-10-09).
    eq(c.title, "Default theme")
    eq(c.grid_cols(), 1, "one card per row")
    -- Maintainer, 2026-10-08: the built-ins stay in sight; the choice in use
    -- (Autumn, the fifth card) is marked on its own page.
    eq(c.cells_per_page() < 5, true)
    eq(m.page, 1, "not opened on the first page, where Custom theme and Plain are")
    -- No focus ring until a key is pressed: seeded on the first card, it
    -- read as the in-use mark (review, 2026-10-09).
    eq(m._dpad_idx, nil, "the keys' focus ring shows before any key is pressed")
    eq(c.focus_on_key(), 5, "the first key press does not look for the choice in use")
    -- Add theme pack, then Reset (maintainer, 2026-10-09), on the strip
    -- under the title; Close in the footer.
    local f = c.header_actions
    eq(#f, 2); eq(f[1].label, "Add theme pack\xE2\x80\xA6"); eq(f[2].label, "Reset edited theme"); eq(f[1].at_left, true)
    eq(#c.footer_rows[1], 1); eq(c.footer_rows[1][1].label, "Close")
    f[1].on_tap(); eq(TP.add_info, 1)
    -- Install from phone or computer closes the library first.
    assert(TP.add_opts and TP.add_opts.before_install, "the library does not hand over its close")
    eq(m.closed, nil)
    TP.add_opts.before_install()
    eq(m.closed, true, "before_install did not close the library")
    eq(shown[1], m)
    library = "plain"
    local m2 = open{ current = function() return library end, choose = function(v) library = v end }
    eq(m2.page, 1); eq(m2._dpad_idx, nil)
    eq(m2.config.focus_on_key(), 2, "the keys' focus does not show on the choice in use on page 1")
end)

t.test("four cards a page, the picker no taller than they need, the cards as tall as before", function()
    -- Maintainer, 2026-10-07: "shorter so we can see more behind, 3 instead of 5";
    -- 2026-10-09: four.
    local _m, c = open{ current = function() return library end, choose = function() end }
    eq(c.cells_per_page(), 4)
    -- The card the half-screen picker gave (6 rows of 64dp, 4 cards of ~84dp, at this scale).
    eq(TL.cardHeight(), 185, "a card's height changed")
    eq(c.area_height(1000), 4 * 185 + 3 * 10, "the cards' area is not four cards and their gaps")
    eq(c.anchor, nil, "the picker is not centred")
    local lm = io.open("lib/bookshelf_library_modal.lua"):read("*a")
    assert(lm:find("local r = room()", 1, true) and lm:find("area_height = self.config.area_height(cw, r)", 1, true),
        "the modal ignores the caller's area height")
end)

t.test("a tap chooses and moves the mark, then the shelf behind is rebuilt; the picker stays open", function()
    library = "mine"
    local chosen, built = {}, {}
    local m, c = open{ current = function() return library end,
                       choose = function(v) chosen[#chosen + 1] = tostring(v); library = v end,
                       apply = function() built[#built + 1] = library end }
    m._dpad_idx = 1                                         -- a key was pressed
    c.on_cell_tap(c.item_at(3))
    eq(table.concat(chosen, ","), "Macabre")
    eq(m.refreshes, 1, "the mark did not move")
    eq(m._dpad_idx, 3, "the keys' focus did not stay on the card chosen")
    eq(#built, 0, "the shelf was rebuilt before the mark could show")
    eq(tasks[1] and tasks[1].secs, TL.APPLY_DELAY, "the shelf behind is not rebuilt after a tap")
    runTasks()
    eq(table.concat(built, ","), "Macabre", "the shelf behind did not follow the choice while the picker is open")
    -- No full refresh of its own while the picker is up: it flashed the
    -- picker after the card's outline (maintainer: one paint per tap). The
    -- shelf's rebuild refreshes as ui (TL.previewing); nor as the picker
    -- closes (maintainer: the shelf behind already shows the theme).
    for _i, d in ipairs(dirty) do assert(d ~= "all:full", "a theme tap flashed the whole screen") end
    eq(TL.previewing, true, "the shelf does not know the previews are the picker's")
    eq(m.closed, nil, "the picker closed on a choice")
    c.on_cell_tap(c.item_at(3))
    eq(#chosen, 1, "choosing the theme in use again did something")
    eq(runTasks(), 0, "choosing the theme in use again rebuilt the shelf")
    c.on_closed()
    for _i, d in ipairs(dirty) do assert(d ~= "all:full", "the picker flashed the screen as it closed") end
    eq(TL.previewing, false)
end)

t.test("a run of taps is one rebuild, for the last choice", function()
    library = "mine"
    local built = {}
    local _m, c = open{ current = function() return library end,
                        choose = function(v) library = v end,
                        apply = function() built[#built + 1] = library end }
    c.on_cell_tap(c.item_at(3)); c.on_cell_tap(c.item_at(4)); c.on_cell_tap(c.item_at(2))
    eq(#tasks, 1, "every tap queued a rebuild of its own")
    runTasks()
    eq(table.concat(built, ","), "plain", "not one rebuild for the last choice")
    local full = 0
    for _i, d in ipairs(dirty) do if d == "all:full" then full = full + 1 end end
    eq(full, 0, "a full refresh while the picker is up")
    c.on_closed()
    full = 0
    for _i, d in ipairs(dirty) do if d == "all:full" then full = full + 1 end end
    eq(full, 0, "a full refresh as the picker closed")
end)

t.test("a choice still waiting is applied when the picker closes, before the caller comes back", function()
    library = "mine"
    local order = {}
    local m, c = open{ current = function() return library end,
                       choose = function(v) library = v end,
                       apply = function() order[#order + 1] = "apply:" .. tostring(library) end,
                       on_closed = function() order[#order + 1] = "back" end }
    c.on_cell_tap(c.item_at(3))
    c.footer_rows[1][1].on_tap()
    eq(m.closed, true)
    eq(table.concat(order, ","), "apply:Macabre,back", "the menu came back before the shelf followed the choice")
    eq(runTasks(), 0, "a rebuild was left waiting after the picker closed")
end)

t.test("taps keep the choice in memory; the settings are written once, as the picker closes", function()
    -- Measured on a PW5, 2026-10-08: every tap wrote the 125 KB settings
    -- file (~60ms). Deferred as the ornament collection does, flushed on
    -- every way out (on_closed: Close, the X, Back, a tap outside).
    library = "mine"
    -- Pickers opened above were never closed.
    Orn.deferred, Orn._defer = {}, false
    local order = {}
    local m, c = open{ current = function() return library end,
                       choose = function(v) library = v; order[#order + 1] = "choose:" .. tostring(Orn._defer) end,
                       apply = function() order[#order + 1] = "apply" end,
                       on_closed = function() order[#order + 1] = "back:" .. tostring(Orn._defer) end }
    eq(table.concat(Orn.deferred, ","), "begin", "the picker does not defer the settings while open")
    c.on_cell_tap(c.item_at(3)); c.on_cell_tap(c.item_at(4))
    m.config.on_closed()
    eq(table.concat(order, ","), "choose:true,choose:true,apply,back:true",
        "the choices were written before the shelf followed them")
    -- Written once the close has painted, not in its way (~115ms on a PW5).
    eq(table.concat(Orn.deferred, ","), "begin", "the write held up the close")
    eq(#tasks, 1); eq(tasks[1].after_paint, true, "the write is not left for after the close's paint")
    runTasks()
    eq(table.concat(Orn.deferred, ","), "begin,end", "the settings were not written as the picker closed")
    m.config.on_closed(); runTasks()
    eq(table.concat(Orn.deferred, ","), "begin,end", "a second close ended the deferral again")
    -- Opened while something else defers (the collection), it is not ours to end.
    Orn.deferred = {}; Orn._defer = true
    local m2 = open{ current = function() return library end, choose = function() end }
    m2.config.on_closed()
    eq(#Orn.deferred, 0, "the picker ended a deferral it did not begin")
    Orn._defer = false
end)

t.test("a suspend or KOReader's autosave while the picker is open writes its choices", function()
    -- The picker writes as it closes; a Kindle frame switch after a
    -- suspend can kill KOReader before it does.
    local src = io.open("lib/bookshelf_widget.lua"):read("*a")
    local at = src:find("\nlocal function flushOpenPickers%(%)\n")
    local body = src:match("\nlocal function flushOpenPickers%(%)\n(.-)\nend\n")
    assert(at and body, "flushOpenPickers moved")
    assert(body:find("Orn and Orn._defer", 1, true) and body:find("BookshelfSettings.flush()", 1, true),
        "the open picker's choices are not flushed")
    for _i, name in ipairs({ "onSuspend", "onFlushSettings" }) do
        local s0 = src:find("\nfunction BookshelfWidget:" .. name .. "%(%)\n")
        local fn = src:match("\nfunction BookshelfWidget:" .. name .. "%(%)\n(.-)\nend\n")
        assert(fn and fn:find("flushOpenPickers()", 1, true), name .. " does not land an open picker's choices")
        assert(s0 > at, name .. " is above the local it calls")
    end
end)

t.test("a missing pack cannot be chosen again; once left it drops out of the list", function()
    library = "Gone"
    local chosen = 0
    local _m, c = open{ current = function() return library end,
                        choose = function(v) chosen = chosen + 1; library = v end }
    eq(c.item_at(1).missing, true)
    c.on_cell_tap(c.item_at(1)); eq(chosen, 0)
    c.on_cell_tap(c.item_at(3)); eq(chosen, 1)
    eq(c.item_count(), 5, "the missing pack is still listed after leaving it")
end)

t.test("a shelf's picker is titled for it, and Close brings the caller back once", function()
    local back = 0
    local m, c = open{ shelf = "Home", current = function() return nil end, choose = function() end,
                       on_closed = function() back = back + 1 end }
    eq(c.title, "Theme: Home")
    eq(c.item_at(1).same, true)
    c.footer_rows[1][1].on_tap()
    eq(m.closed, true); eq(back, 1)
end)

t.test("a card's hero is the ornaments' own cached render, through the collection's preview", function()
    local src = io.open("lib/bookshelf_theme_library.lua"):read("*a")
    local card = src:match("\nfunction TL%._renderCard%(item, dimen, current, all%)\n(.-)\nend\n")
    assert(card, "_renderCard moved")
    assert(card:find("TL.heroWidget(e, hero_w, inner_h)", 1, true), "the hero is not the shadowed hero")
    local hw = src:match("\nfunction TL%.heroWidget%(e, box_w, box_h%)\n(.-)\nend\n")
    assert(hw and hw:find('require("lib/bookshelf_ornament_browser").preview(e,', 1, true),
        "the hero is not drawn as the collection draws a piece")
    assert(card:find("TL.hero(item.shows, all)", 1, true), "the card's hero is not its theme's")
    local ob = io.open("lib/bookshelf_ornament_browser.lua"):read("*a")
    local prev = ob:match("\nfunction Browser%.preview%(e, box_w, box_h, mirror%)\n(.-)\nend\n")
    assert(prev and prev:find("night = Screen.night_mode", 1, true), "the preview is not drawn for night mode")
    local crop = ob:match("\nfunction Cropped:paintTo%(bb, x, y%)\n(.-)\nend\n")
    assert(crop and crop:find("O().render(p.entry, p.w, p.h, self.night, p.mirror)", 1, true),
        "the preview does not use the ornaments' cached renderer")
end)

t.test("a hero casts the long-press menu's drop shadow, inside its box, for the frame's night", function()
    -- Maintainer, 2026-10-09: the same shadow as the ornament long-press
    -- menu (Orn.shadowFor, SHADOW_DP right and down), no second copy.
    local names = { "ui/geometry", "ui/widget/widget", "lib/bookshelf_ornament_menu",
                    "lib/bookshelf_ornament_browser", "lib/bookshelf_night_mode_sync" }
    local had = {}
    for _i, n in ipairs(names) do had[n] = package.loaded[n] end
    local asked = {}
    package.loaded["ui/geometry"] = { new = function(_g, o) return o end }
    package.loaded["ui/widget/widget"] = { new = function(_w, o) return o end }
    package.loaded["lib/bookshelf_ornament_menu"] = { SHADOW_DP = 3 }
    local night = true
    package.loaded["lib/bookshelf_night_mode_sync"] = { active = function() return night end }
    local painted = {}
    package.loaded["lib/bookshelf_ornament_browser"] = {
        preview = function(e, w, h)
            asked.box = { w, h }
            return { w = w - 10, h = h - 20, src_x = 4, src_y = 5,
                     placement = { entry = e, w = 300, h = 400 },
                     paintTo = function(_p, _bb, x, y) painted[#painted + 1] = "pic@" .. x .. "," .. y end }
        end,
    }
    local orn0 = TL._orn
    local shadow = {}
    TL._orn = { shadowFor = function(pl, n) asked.pl, asked.night = pl, n; return shadow end }
    local bb = { alphablitFrom = function(_b, src, x, y, sx, sy, w, h)
        painted[#painted + 1] = (src == shadow and "shadow" or "?") .. "@" .. table.concat({ x, y, sx, sy, w, h }, ",")
    end }
    local ok, err = pcall(function()
        local w = TL.heroWidget({ name = "Macabre/skull.png" }, 100, 120)
        local d = 5                                   -- 3dp at the test's scale (1.875)
        eq(asked.box[1], 100 - d, "the picture is not shrunk by the shadow's offset")
        eq(asked.box[2], 120 - d)
        local sz = w:getSize()
        eq(sz.w <= 100 and sz.h <= 120, true, "the shadow reaches out of the hero's box")
        w:paintTo(bb, 10, 20)
        eq(table.concat(painted, " "), "shadow@15,25,4,5,85,95 pic@10,20", "not the shadow under the picture, offset right and down")
        eq(asked.pl.w, 300); eq(asked.pl.h, 400); eq(asked.pl.entry.name, "Macabre/skull.png")
        eq(asked.night, true, "the shadow is not drawn for the frame's night")
    end)
    TL._orn = orn0
    for _i, n in ipairs(names) do package.loaded[n] = had[n] end
    assert(ok, err)
    local orn_src = io.open("lib/bookshelf_ornaments.lua"):read("*a")
    local cap = tonumber(orn_src:match("\nM%.SHADOW_CACHE = (%d+)\n"))
    assert(cap and cap >= TL.PER_PAGE + 1, "the shadow cache cannot hold a page of heroes and the long-press menu's")
    assert(orn_src:find("while #M._shadow_order > M.SHADOW_CACHE do", 1, true), "the cache ignores its size")
end)

t.test("the ornaments are scanned once per open, not per card, page or tap", function()
    -- Measured on a PW5, 2026-10-08: listAll walks every ornament folder
    -- (~28ms) before answering from its cache, and the cards asked it 18
    -- times for each open and again for each tap.
    library = "mine"
    local scans_seen = {}
    local list0 = TP.choiceList
    TP.choiceList = function(cur, shelf, scan) scans_seen[#scans_seen + 1] = scan; return list0(cur, shelf) end
    local render0 = TL._renderCard
    -- The card as the picker paints it, its widgets aside: the hero asked of
    -- the scan it is handed.
    TL._renderCard = function(item, _dimen, _current, all) return TL.hero(item.shows, all) end
    listAll_calls = 0
    local _m, c = open{ current = function() return library end, choose = function(v) library = v end }
    for i = 1, c.item_count() do TL._hero_cache = {}; c.cell_renderer(c.item_at(i), {}) end
    c.on_cell_tap(c.item_at(3)); c.on_cell_tap(c.item_at(4))
    for i = 1, c.item_count() do TL._hero_cache = {}; c.cell_renderer(c.item_at(i), {}) end
    eq(listAll_calls, 1, "the ornaments were scanned again by a card, a page or a tap")
    eq(#scans_seen >= 3 and scans_seen[1] ~= nil and scans_seen[1] == scans_seen[#scans_seen], true,
        "the theme list is not handed the picker's scan")
    listAll_calls = 0
    local _m2, c2 = open{ shelf = "Home", current = function() return nil end, choose = function() end }
    eq(listAll_calls, 1, "a shelf's picker scanned more than once")
    eq(c2.item_at(1).same, true)
    -- Listed on its own (no picker), the cards share one scan.
    listAll_calls = 0
    TL.items{ current = "mine" }
    eq(listAll_calls, 1, "items() scanned per card")
    TP.choiceList, TL._renderCard = list0, render0
end)

t.test("the choice in use is a heavier frame, not a radio mark", function()
    -- Maintainer, 2026-10-07: the radio mark did not look good on a card.
    local src = io.open("lib/bookshelf_theme_library.lua"):read("*a")
    local card = src:match("function TL%._renderCard%(.-\nend\n")
    assert(card, "_renderCard moved")
    assert(not card:find("Marks.Radio", 1, true), "the radio mark is back")
    -- Every card is the popup kit's grey card (STYLE.md); the one in use
    -- has the kit's heavy outline.
    assert(card:find(".cardify(FrameContainer:new{", 1, true), "not the kit's card")
    assert(card:find("}, { outline = current })", 1, true), "no heavier frame for the choice in use")
end)

t.test("the footer's Reset: the marked theme, greyed unless an edited pack or Plain, asked first", function()
    -- Maintainer, 2026-10-09: Reset left the Theme menu for the picker's
    -- footer, between Add theme pack and Close, acting on the theme marked.
    local asked = {}
    TP.confirmReset = function(th, after) asked[#asked + 1] = { theme = th, after = after } end
    local on_screen = "Macabre"
    TP.shelfTheme = function() return on_screen end
    library = "Macabre"
    local built = 0
    local m, c = open{ current = function() return library end, choose = function(v) library = v end,
                       apply = function() built = built + 1 end }
    local reset = c.header_actions[2]
    eq(reset.key, "reset")
    -- As original: greyed, and a tap (keys can still reach it) does nothing.
    eq(reset.enabled_when(), false, "Reset is not greyed on a theme as original")
    reset.on_tap(); eq(#asked, 0, "a greyed Reset asked")
    edits.Macabre = { keys = { wallpaper_default = "leaves.png" } }
    eq(reset.enabled_when(), true, "Reset is greyed on the marked theme, edited")
    m.refreshes = 0
    reset.on_tap()
    eq(asked[1] and asked[1].theme, "Macabre", "Reset did not ask about the marked theme")
    eq(m.refreshes, 0, "the cards were redrawn before the question was answered")
    edits.Macabre = nil                                -- what confirmReset's OK does
    asked[1].after()
    eq(c.item_at(3).summary:find("Edited", 1, true), nil, "the card still says Edited")
    eq(m.refreshes, 1, "the card and the footer were not redrawn at once")
    eq(reset.enabled_when(), false, "Reset is not greyed once reset")
    local full = 0
    for _i, d in ipairs(dirty) do if d == "all:full" then full = full + 1 end end
    eq(full, 0, "a full refresh before the shelf behind was rebuilt (a second flash)")
    runTasks()
    eq(built, 1, "the shelf behind showing that theme did not follow")
    c.on_closed()
    for _i, d in ipairs(dirty) do assert(d ~= "all:full", "the picker flashed the screen as it closed") end
    full = 0
    for _i, d in ipairs(dirty) do if d == "all:full" then full = full + 1 end end
    eq(full, 0, "a full refresh for a reset")
    -- Plain, edited, marked: Reset. The shelf behind on another theme: left
    -- alone.
    library = "plain"; edits.plain = { keys = {} }; on_screen = "Ukiyo"
    eq(reset.enabled_when(), true)
    reset.on_tap(); eq(asked[2].theme, "plain")
    edits.plain = nil; asked[2].after()
    eq(runTasks(), 0, "the shelf behind was rebuilt for a theme it does not show")
    -- Custom theme (no original) and Default theme (it stands for another
    -- card): greyed, even when the reader has changed things.
    edits.mine = { keys = {} }; edits.Macabre = { keys = {} }
    library = "mine"
    eq(reset.enabled_when(), false, "Custom theme offered a reset")
    local _m2, c2 = open{ shelf = "Home", current = function() return nil end, choose = function() end }
    eq(c2.header_actions[2].enabled_when(), false, "the Default theme card offered a reset")
    c2.header_actions[2].on_tap(); eq(#asked, 2, "a greyed Reset asked")
    -- A shelf's picker, its own pack marked and edited: Reset.
    local _m3, c3 = open{ shelf = "Home", current = function() return "Macabre" end, choose = function() end }
    eq(c3.header_actions[2].enabled_when(), true)
    edits.mine, edits.Macabre = nil, nil
    TP.confirmReset, TP.shelfTheme = nil, nil
end)

t.test("LibraryModal greys a footer button whose enabled_when says so, and a press on it does nothing", function()
    -- The keys' focus can rest on it (the footer is a row of Buttons), but
    -- its callback runs only while enabled.
    local lm = io.open("lib/bookshelf_library_modal.lua"):read("*a")
    assert(lm:find("if a.enabled_when then enabled = a.enabled_when() end", 1, true),
        "the footer ignores enabled_when")
    -- The row is the kit's (Kit.footerRow): greyed, and its callback held back.
    local kit = io.open("lib/bookshelf_popup_kit.lua"):read("*a")
    local fr = kit:match("\n(function Kit%.footerRow%(.-\nend)\n")
    assert(fr and fr:find("callback = function() if enabled then a.callback() end end,", 1, true)
        and fr:find("enabled = enabled,", 1, true), "a greyed footer button still acts")
    local tl = io.open("lib/bookshelf_theme_library.lua"):read("*a")
    assert(tl:find('{ key = "add", label = tp.addThemeLabel()', 1, true)
        < tl:find('{ key = "reset", label = _("Reset edited theme"),', 1, true)
        and tl:find('{ key = "reset", label = _("Reset edited theme"),', 1, true) < tl:find('{ key = "close", label = _("Close")', 1, true),
        "Reset is not between Add theme pack and Close")
    -- Header buttons grey the same way.
    assert(lm:find("into[#into + 1] = PopupKit.headerButton{ text = a.label, icon = a.icon,\n            font_size = 16, enabled = enabled,", 1, true),
        "a header button ignores enabled_when")
end)

t.test("a long-press on an edited pack's or Plain's card asks to reset it; unedited says so", function()
    -- Maintainer, 2026-10-09: Reset on the card, asked first (TP.confirmReset,
    -- the Theme menu's question, which names the theme); the card loses
    -- Edited, and the shelf behind follows when it shows that theme. No
    -- dialog of one (greyed) button in between: the question is the dialog,
    -- and a theme as it came gets a note, not a greyed button (STYLE.md).
    package.loaded["ui/widget/buttondialog"] = { new = function() error("a one-button dialog") end }
    package.loaded["ui/widget/notification"] = { new = function(_c, o) o.note = true; return o end }
    local asked = {}
    TP.confirmReset = function(th, after) asked[#asked + 1] = { theme = th, after = after } end
    local on_screen = "Macabre"
    TP.shelfTheme = function() return on_screen end
    library = "mine"
    local built = 0
    local m, c = open{ current = function() return library end, choose = function(v) library = v end,
                       apply = function() built = built + 1 end }
    assert(c.cell_long_tap, "a card has no long-press")
    edits.Macabre = { keys = { wallpaper_default = "leaves.png" } }
    m.refreshes = 0
    local mac = c.item_at(3)
    eq(mac.title, "Macabre")
    c.cell_long_tap(mac)
    eq(asked[1] and asked[1].theme, "Macabre", "the long-press did not ask about that card's theme")
    edits.Macabre = nil                                -- what confirmReset's OK does
    asked[1].after()
    eq(c.item_at(3).summary:find("Edited", 1, true), nil, "the card still says Edited")
    eq(m.refreshes, 1, "the cards were not redrawn")
    runTasks()
    eq(built, 1, "the shelf behind showing that theme did not follow")
    -- Unedited: a note, no question. Plain edited: asked. The shelf behind
    -- on another theme: left alone.
    local n = #asked
    c.cell_long_tap(c.item_at(3))
    eq(#asked, n, "asked to reset a theme as it came")
    assert(shown[#shown].note and shown[#shown].text:find("Macabre", 1, true), "no note naming the theme")
    edits.plain = { keys = {} }
    on_screen = "Ukiyo"
    c.cell_long_tap(c.item_at(2))
    eq(asked[#asked].theme, "plain")
    edits.plain = nil
    asked[#asked].after()
    eq(runTasks(), 0, "the shelf behind was rebuilt for a theme it does not show")
    -- Custom theme (no original), Default theme (it stands for another card)
    -- and a missing pack: nothing.
    n = #shown
    local na = #asked
    eq(c.item_at(1).value, "mine")
    c.cell_long_tap(c.item_at(1))
    eq(#shown, n, "Custom theme's card showed something")
    local _m2, c2 = open{ shelf = "Home", current = function() return nil end, choose = function() end }
    n = #shown
    eq(c2.item_at(1).same, true)
    c2.cell_long_tap(c2.item_at(1))
    eq(TL.showReset({ value = "Gone", missing = true, title = "Gone (missing)" }), nil)
    eq(#shown, n, "a card with nothing to reset showed something")
    eq(TL.showReset({ value = "mine", title = "Custom theme" }), nil, "Custom theme offered a reset")
    eq(#asked, na)
    TP.confirmReset, TP.shelfTheme = nil, nil
    package.loaded["ui/widget/buttondialog"] = nil
    package.loaded["ui/widget/notification"] = nil
end)

t.done()
