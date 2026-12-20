-- tests/_test_menu_icons.lua
-- The glyphs in front of menu labels: where they may come from, and that
-- every top-level entry has one.
--
-- WHY THE RANGE IS THE RULE. KOReader bundles nerdfonts/symbols.ttf, which
-- covers the Private Use Area (U+E000..U+F8FF) and is listed as font fallback
-- 6 -- so a plain label renders one of these with no per-item font face. Reach
-- outside that range and two things go wrong: the glyph may not resolve at
-- all, and, far worse, a non-PUA arrow (U+21BB) once segfaulted the
-- start-menu render on a PW5, twice, with no Lua traceback. That broadening
-- was reverted rather than solved and the cause was never pinned, so this test
-- treats the PUA as a hard boundary rather than a preference.
--
-- The glyph also has to stay OUT of the translatable string. A private-use
-- codepoint is invisible in most .po editors and would be lost by the first
-- translator to retype the line.
--
-- Usage (from plugin root): lua tests/_test_menu_icons.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq
local Icons = dofile("lib/bookshelf_menu_icons.lua")
local main  = io.open("main.lua"):read("*a")

local function codepoint(g)
    local b1, b2, b3 = g:byte(1, 3)
    assert(b1 and b2 and b3, "not a three-byte sequence")
    return (b1 - 0xE0) * 0x1000 + (b2 - 0x80) * 0x40 + (b3 - 0x80)
end

local NAMES = { "RESET", "SHELF_SIZE", "SHELVES", "THEME",
                "HARDCOVER", "HARDCOVER_OFF", "ONLINE", "SETTINGS", "UPDATES",
                -- A theme's parts: the Theme menu's rows and the Theme
                -- library's cards (ornaments: bookshelf_ornaments' cup).
                "WALLPAPER", "PLANK", "COLORS", "LIGHT", "DARK", "LIGHT_DARK" }

-- Which top-level rows carry an icon, and which deliberately do not. Pinned in
-- BOTH directions: the plain pair is a decision, not an omission waiting to be
-- tidied up. The Bookshelf toggle switches a mode and About is a dead end, so
-- leaving them bare is what makes the icons above them read as a group of
-- destinations rather than as decoration on every line (maintainer).
local WANTS_ICON = {
    bookshelf_toggle     = false,
    bookshelf_shelf_size = true,
    bookshelf_shelf_tabs = true,
    bookshelf_theme      = true,
    bookshelf_online     = true,
    bookshelf_settings   = true,
    bookshelf_updates    = true,
    bookshelf_about      = false,
}

-- Maintainer: "I don't think the hardcover icon is right - we should change
-- that I think to a chain link icon". Linking is what it does.
t.test("Hardcover is a chain link, and its crossed-out one clears a link", function()
    eq(codepoint(Icons.HARDCOVER), 0xEA38)       -- link-variant
    eq(codepoint(Icons.HARDCOVER_OFF), 0xEA39)   -- link-variant-off
end)

t.test("every glyph sits inside the Private Use Area", function()
    for _i, name in ipairs(NAMES) do
        local g = Icons[name]
        assert(type(g) == "string" and g ~= "", "missing glyph: " .. name)
        local cp = codepoint(g)
        assert(cp >= 0xE000 and cp <= 0xF8FF, string.format(
            "%s is U+%04X, outside the PUA -- the bundled symbols face does "
            .. "not cover it and a non-PUA glyph has segfaulted this render "
            .. "path before", name, cp))
    end
end)

t.test("no two entries share a glyph", function()
    local seen = {}
    for _i, name in ipairs(NAMES) do
        local cp = codepoint(Icons[name])
        assert(not seen[cp], string.format(
            "%s and %s are both U+%04X; two menu rows would look the same",
            name, seen[cp], cp))
        seen[cp] = name
    end
end)

t.test("the spacing is applied in one place, not at each call site", function()
    eq(Icons.label("G", "Thing"), "G  Thing", "two spaces, as the module documents")
    eq(Icons.label(nil, "Thing"), "Thing", "a missing glyph must not print 'nil'")
    eq(Icons.label("", "Thing"), "Thing")
end)

t.test("the right top-level entries carry one, and the right ones do not", function()
    local order = main:match("Bookshelf%.MENU_ORDER = {(.-)\n}")
    assert(order, "MENU_ORDER moved")
    local seen = 0
    for key in order:gmatch('"([%w_]+)"') do
        local row = main:match("(menu_items%." .. key .. " = {.-\n    }\n)")
            or main:match("(menu_items%." .. key .. " = {.-\n            }\n)")
        assert(row, "could not read the row for " .. key)
        local want = WANTS_ICON[key]
        assert(want ~= nil, "new top-level entry " .. key .. ": decide whether it takes an icon")
        local has = row:find("MenuIcons.", 1, true) ~= nil
        if want then
            assert(has, key .. " lost its icon")
        else
            assert(not has,
                key .. " gained an icon; it is one of the two kept plain on "
                .. "purpose, to keep the hierarchy readable")
        end
        seen = seen + 1
    end
    assert(seen >= 7, "only " .. seen .. " entries checked; the order list shrank")
end)

t.test("the Theme menu's editing rows wear the icons the Theme library's cards show", function()
    -- Maintainer, 2026-10-09 (variant B): a card's parts are these icons, so
    -- the row that edits a part wears the same one.
    eq(codepoint(Icons.WALLPAPER), 0xE9E8); eq(codepoint(Icons.PLANK), 0xEE27)
    eq(codepoint(Icons.COLORS), 0xEAD7); eq(codepoint(Icons.LIGHT), 0xECA7)
    eq(codepoint(Icons.DARK), 0xE7DA); eq(codepoint(Icons.LIGHT_DARK), 0xEC0D)
    local settings = io.open("lib/bookshelf_settings.lua"):read("*a")
    local function body(sig)
        local b = settings:match("\nfunction Settings:" .. sig .. "(.-)\nend\n")
        assert(b, sig .. " moved")
        return b
    end
    assert(body("_plankRow%(markDirty%)"):find("MenuIcons.label(MenuIcons.PLANK,", 1, true),
        "the Plank row lost the plank icon")
    assert(body("_wallpaperRow%(%)"):find("MenuIcons.label(MenuIcons.WALLPAPER,", 1, true),
        "the Wallpaper row lost the wallpaper icon")
    local ld = body("_lightDarkRow%(%)")
    for _i, k in ipairs({ "LIGHT", "DARK", "LIGHT_DARK" }) do
        assert(ld:find("MenuIcons." .. k .. "%f[^%w_]"), "Light or dark lost its " .. k .. " icon")
    end
    local menu = io.open("lib/bookshelf_theme_menu.lua"):read("*a")
    assert(menu:find('require("lib/bookshelf_menu_icons").COLORS, _("Colors"))', 1, true),
        "the Colors row lost the colours icon")
    -- Declared above the first row that uses it: a local declared below a
    -- function is a nil global inside it.
    local decl = settings:find("\nlocal MenuIcons%s*=")
    local first = settings:find("MenuIcons.", 1, true)
    assert(decl and first and decl < first, "MenuIcons is used above its declaration")
end)

t.test("the glyphs live in the table and nowhere else", function()
    -- The strongest form of "it never enters a msgid": the bytes exist in one
    -- file, and that file has no gettext call in it at all. A glyph copied
    -- into a label elsewhere would be a second definition anyway.
    --
    -- Note this rule is about PRIVATE-USE glyphs, not about symbols in
    -- general: the colour menu's day/night header carries ◐ and ☀ inside its
    -- msgid on purpose, and those are ordinary BMP characters a translator can
    -- see and keep.
    local mod = io.open("lib/bookshelf_menu_icons.lua"):read("*a")
    assert(not mod:find("_(", 1, true),
        "the icon table now calls gettext; glyphs must stay out of msgids")
    for _i, path in ipairs({ "main.lua", "lib/bookshelf_settings.lua" }) do
        local src = io.open(path):read("*a")
        for _j, name in ipairs(NAMES) do
            assert(not src:find(Icons[name], 1, true),
                name .. "'s raw bytes appear in " .. path .. "; use the table")
        end
    end
end)

t.test("the bundled font actually has them", function()
    -- Skipped where KOReader is not installed beside the checkout; on the dev
    -- laptop it is, and a glyph the face lacks renders as a tofu box.
    local f = io.open("/usr/lib/koreader/fonts/nerdfonts/symbols.ttf", "rb")
    if not f then return t.skip("no KOReader font tree here") end
    f:close()
    local cps = {}
    for _i, name in ipairs(NAMES) do cps[#cps + 1] = codepoint(Icons[name]) end
    local py = io.popen("python3 -c \"import sys\ntry:\n from fontTools.ttLib import TTFont\nexcept ImportError:\n print('skip'); sys.exit()\nc=TTFont('/usr/lib/koreader/fonts/nerdfonts/symbols.ttf',fontNumber=0).getBestCmap()\nprint(' '.join(str(x) for x in ["
        .. table.concat(cps, ",") .. "] if x not in c) or 'ok')\" 2>/dev/null")
    local out = py and py:read("*a") or ""
    if py then py:close() end
    out = (out or ""):gsub("%s+$", "")
    if out == "" or out == "skip" then return t.skip("fontTools not available") end
    eq(out, "ok", "codepoints missing from the bundled symbols face: " .. out)
end)

t.test("the theme is a top-level row, after Edit shelf menu, with the image glyph", function()
    -- Maintainer, 2026-10-02: the theme got a row of its own; 2026-10-09: it
    -- is the ONE theme menu, its editing rows included, so the palette
    -- glyph of the old editing menu went with it.
    eq(codepoint(Icons.THEME), 0xF03E, "not U+F03E (image)")
    eq(Icons.APPEARANCE, nil, "the old editing menu's glyph is back, with nothing to carry it")
    local order = main:match("Bookshelf%.MENU_ORDER = {(.-)\n}")
    local keys = {}
    for key in order:gmatch('"([%w_]+)"') do keys[#keys + 1] = key end
    local at
    for i, k in ipairs(keys) do if k == "bookshelf_theme" then at = i end end
    assert(at, "no bookshelf_theme in MENU_ORDER")
    eq(keys[at - 1], "bookshelf_shelf_tabs", "the theme row is not just after Edit shelf menu")
    local row = main:match("(menu_items%.bookshelf_theme = {.-\n    }\n)")
    assert(row and row:find("ThemeMenu.items(S)", 1, true), "the row does not open the Theme menu")
    assert(row:find("MenuIcons.THEME", 1, true), "the row's glyph is not THEME")
end)

t.done()
