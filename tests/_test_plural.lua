-- tests/_test_plural.lua
-- Plural forms for Bookshelf's translations (lib/bookshelf_plural,
-- lib/bookshelf_i18n): a .po's Plural-Forms rule picks the form for a
-- number, so Russian, Ukrainian and Slovak get their own word for 2 to 4.
-- Usage (from plugin root): lua tests/_test_plural.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

package.loaded["logger"] = { dbg = function() end, warn = function() end, info = function() end }
local P = require("lib/bookshelf_plural")

local RU = "(n%10==1 && n%100!=11 ? 0 : n%10>=2 && n%10<=4 && (n%100<10 || n%100>=20) ? 1 : 2)"
local SK = "(n==1) ? 0 : (n>=2 && n<=4) ? 1 : 2"

t.test("the Russian and Ukrainian rule", function()
    local f = assert(P.compile(RU))
    local want = { [1] = 0, [2] = 1, [4] = 1, [5] = 2, [11] = 2, [12] = 2, [14] = 2, [21] = 0,
                   [22] = 1, [25] = 2, [101] = 0, [111] = 2, [0] = 2 }
    for n, i in pairs(want) do eq(f(n), i, "n=" .. n) end
end)

t.test("the Slovak rule", function()
    local f = assert(P.compile(SK))
    eq(f(1), 0); eq(f(2), 1); eq(f(4), 1); eq(f(5), 2); eq(f(0), 2); eq(f(21), 2)
end)

t.test("two forms, French's, and none", function()
    local en, fr, ja = P.compile("n != 1"), P.compile("(n > 1)"), P.compile("0")
    eq(en(1), 0); eq(en(0), 1); eq(en(2), 1)
    eq(fr(0), 0); eq(fr(1), 0); eq(fr(2), 1)
    eq(ja(1), 0); eq(ja(7), 0)
end)

t.test("an expression that is not a plural rule is refused, never run", function()
    eq(P.compile("os.exit()"), nil)
    eq(P.compile("n ? "), nil)
    eq(P.compile(""), nil)
    eq(P.compile(nil), nil)
end)

t.test("the header's Plural-Forms line", function()
    local np, expr = P.header("Language: ru\nPlural-Forms: nplurals=3; plural=" .. RU .. ";\n")
    eq(np, 3); eq(expr, RU)
    eq(select(2, P.header("Plural-Forms: nplurals=1; plural=0;\n")), "0")
    eq(P.header("Language: de\n"), nil)
end)

t.test("a .po's plural entries are read, flat", function()
    local path = os.tmpname()
    local f = io.open(path, "w")
    f:write('msgid ""\nmsgstr ""\n"Language: ru\\n"\n"Plural-Forms: nplurals=3; plural=' .. RU .. ';\\n"\n\n',
        'msgid "Close"\nmsgstr "Закрыть"\n\n',
        'msgid "%1 title"\nmsgid_plural "%1 titles"\nmsgstr[0] "%1 тайтл"\nmsgstr[1] "%1 тайтла"\n',
        'msgstr[2] "%1 тайтлов"\n')
    f:close()
    package.loaded["lib/bookshelf_i18n"] = nil
    local I = require("lib/bookshelf_i18n")
    local map = I._parsePO(path)
    os.remove(path)
    eq(map["Close"], "Закрыть")
    eq(map["%1 title\5" .. 0], "%1 тайтл")
    eq(map["%1 title\5" .. 1], "%1 тайтла")
    eq(map["%1 title\5" .. 2], "%1 тайтлов")
    eq(map["%1 title"], "%1 тайтл", "gettext of the singular still answers")
    eq(map["\6plural"], RU)
end)

t.test("N_ with no translations, or a gettext-only stub, is English", function()
    package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
    eq(P.ngettext("%1 book", "%1 books", 1), "%1 book")
    eq(P.ngettext("%1 book", "%1 books", 3), "%1 books")
    eq(P.ngettext("%1 book", "%1 books", 0), "%1 books")
    package.loaded["lib/bookshelf_i18n"] = nil
end)

-- The shipped Russian catalogue, through the real loader: three forms.
t.test("Russian picks its form for 1, 2 and 5 from locale/ru.po", function()
    local was_settings = rawget(_G, "G_reader_settings")
    _G.G_reader_settings = { readSetting = function(_s, k) if k == "language" then return "ru" end end }
    package.loaded["lib/bookshelf_i18n"] = nil
    package.loaded["lib/bookshelf_bytecode"] = { data = function(path, _tag, build) return build(path) end }
    local I = require("lib/bookshelf_i18n")
    local one, two, five = I.ngettext("%1 title", "%1 titles", 1), I.ngettext("%1 title", "%1 titles", 2),
        I.ngettext("%1 title", "%1 titles", 5)
    assert(one ~= two and two ~= five and one ~= five, "three different forms: " .. one .. " / " .. two .. " / " .. five)
    eq(I.ngettext("%1 title", "%1 titles", 21), one, "21 takes the form of 1")
    eq(I.ngettext("%1 title", "%1 titles", 22), two, "22 takes the form of 2")
    for _i, s in ipairs({ one, two, five }) do assert(s:find("%1", 1, true), "lost its number: " .. s) end
    package.loaded["lib/bookshelf_i18n"] = nil
    package.loaded["lib/bookshelf_bytecode"] = nil
    _G.G_reader_settings = was_settings
end)

-- The POT is built with --keyword=N_:1,2, so xgettext extracts a plural only
-- from a call spelled N_(...). Seven called require(...).ngettext(...) inline:
-- none reached the POT, msgmerge then retired the old one-and-many msgids, and
-- every language showed "3 bookmarks", "12 ratings" and the rest in English.
t.test("every plural is called as N_(...), the spelling xgettext extracts", function()
    local files = { "main.lua" }
    for _i, dir in ipairs({ "lib", "micromodules" }) do
        local p = io.popen('ls "' .. dir .. '"/*.lua 2>/dev/null')
        for f in p:lines() do files[#files + 1] = f end
        p:close()
    end
    assert(#files > 50, "the source list came back short: " .. #files)
    local bad = {}
    for _i, f in ipairs(files) do
        if f ~= "lib/bookshelf_plural.lua" then
            local n = 0
            for line in io.lines(f) do
                n = n + 1
                local code = line:gsub("%-%-.*$", "")
                if code:find("ngettext%s*%(") and not code:find("^%s*local%s+N_%s*=")
                        and not code:find("function%s+[%w_.:]*ngettext%s*%(") then
                    bad[#bad + 1] = f .. ":" .. n
                end
            end
        end
    end
    eq(table.concat(bad, " "), "", "a plural called past N_ never reaches the POT")
end)

t.done()
