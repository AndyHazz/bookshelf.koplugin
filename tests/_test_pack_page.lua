-- Unit test for the install web page (lib/bookshelf_pack_page.lua): the
-- strings go in as JSON a translation can't break out of, dynamic text is set
-- as text only, the code comes from the URL fragment and never sits in the
-- page, and the status poll stops once an install has finished.
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t, eq = helpers.runner(), helpers.eq

-- gettext, swappable per test.
local translate = function(s) return s end
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return translate(s) end }
package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end, err = function() end }

-- A small real JSON encoder for a flat string table, standing in for rapidjson.
local function jstr(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        local m = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
        return m[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end
package.loaded["rapidjson"] = {
    encode = function(v)
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys)
        local parts = {}
        for _i, k in ipairs(keys) do parts[#parts + 1] = jstr(k) .. ":" .. jstr(v[k]) end
        return "{" .. table.concat(parts, ",") .. "}"
    end,
}

local PackPage = require("lib/bookshelf_pack_page")

-- The page with the strings block cut out, so only the markup and JS remain.
local function outsideStrings(html)
    local a = html:find('<script id="s" type="application/json">', 1, true)
    assert(a, "no strings block")
    local b = html:find("</script>", a, true)
    return html:sub(1, a - 1) .. html:sub(b)
end

t.test("the page sets dynamic text with textContent only", function()
    local html = PackPage.html()
    for _i, bad in ipairs({ "innerHTML", "outerHTML", "insertAdjacentHTML", "document.write" }) do
        assert(not html:find(bad, 1, true), "page uses " .. bad)
    end
    assert(html:find("textContent", 1, true))
end)

t.test("strings are JSON in a script tag a translation can't close", function()
    local key_msgid = PackPage.STRINGS().install
    assert(key_msgid, "no install string")
    translate = function(s) if s == "Install" then return "</script><b>" end return s end
    local ok, html = pcall(PackPage.html)
    translate = function(s) return s end
    assert(ok, html)
    assert(not html:find("</script><b>", 1, true), "a translation closed the script tag")
    assert(html:find("\\u003c/script>\\u003cb>", 1, true), "escaped form missing")
end)

t.test("no < at all inside the strings block, so <!-- can't open a comment", function()
    translate = function(s) if s == "Install" then return "<!--<script" end return s end
    local html = PackPage.html()
    translate = function(s) return s end
    local open_tag = '<script id="s" type="application/json">'
    local a = html:find(open_tag, 1, true)
    local b = html:find("</script>", a, true)
    local block = html:sub(a + #open_tag, b - 1)
    assert(block:find("u003c!--", 1, true), "the translation is missing")
    assert(not block:find("<", 1, true), "a < inside the strings block: " .. block:sub(1, 80))
end)

t.test("every visible string is from STRINGS", function()
    local rest = outsideStrings(PackPage.html())
    for _i, phrase in ipairs({
        "Installing a pack you already have", "Sleep screen set", "Unpacking",
        "Set as default", "Just install", "Wrong code", "Not enough free space",
        "Settings > Screen",
    }) do
        assert(not rest:find(phrase, 1, true), "literal outside STRINGS: " .. phrase)
    end
    local S = PackPage.STRINGS()
    assert(S.reinstall_note:find("Installing a pack you already have resets it to the original.", 1, true))
    eq(S.sleep_set, "Sleep screen set. To change it: Settings > Screen > Sleep screen.")
end)

t.test("every STRINGS value is a non-empty string", function()
    local n = 0
    for k, v in pairs(PackPage.STRINGS()) do
        n = n + 1
        assert(type(v) == "string" and v ~= "", "empty string for " .. tostring(k))
    end
    assert(n > 10)
end)

t.test("the code is read from the fragment", function()
    local html = PackPage.html()
    assert(html:find("location.hash", 1, true))
    assert(html:find("X-Bookshelf-Code", 1, true))
end)

t.test("the page holds no code value", function()
    local rest = outsideStrings(PackPage.html())
    -- The header is set from a variable, never a literal or a template slot.
    assert(not rest:find("'X-Bookshelf-Code'%s*,%s*'"), "literal code in the page")
    assert(not rest:find('"X-Bookshelf-Code"%s*,%s*"'), "literal code in the page")
    assert(not rest:find("{{", 1, true) and not rest:find("%%CODE", 1, false), "template slot in the page")
    assert(not rest:find("['\"]%d%d%d%d['\"]"), "a quoted four-digit code in the page")
end)

t.test("polling stops at done or error", function()
    local rest = outsideStrings(PackPage.html())
    -- The next poll is scheduled only while the install is still running.
    local cond = rest:match("if%s*%(([^)]*)%)%s*[^;]*setTimeout%(%s*poll")
    assert(cond, "the poll is not conditioned")
    assert(cond:find("receiving", 1, true) and cond:find("unpacking", 1, true), cond)
    assert(not rest:find("setInterval", 1, true), "setInterval polls forever")
end)

t.test("html() takes no arguments and is self-contained", function()
    local html = PackPage.html()
    assert(html:sub(1, 15) == "<!DOCTYPE html>")
    -- No resource in the markup; images come only from the manifest, in JS.
    assert(not html:find("src=", 1, true), "external resource")
    -- Links only to the shop and the docs, each in a new tab (leaving the
    -- page would drop an upload).
    local allowed = {
        ["https://ko-fi.com/andyhazz/shop"] = true,
        ["https://andyhazz.github.io/bookshelf-docs/"] = true,
        ["https://andyhazz.github.io/bookshelf-docs/customise/packs/"] = true,
    }
    local n = 0
    for tag in html:gmatch("<a [^>]*>") do
        n = n + 1
        local href = tag:match('href="([^"]*)"')
        assert(href and allowed[href], "link to " .. tostring(href))
        assert(tag:find('target="_blank"', 1, true), "link opens in place: " .. tag)
        assert(tag:find('rel="noopener noreferrer"', 1, true), "no rel on " .. tag)
    end
    -- The one href outside an <a> is the tab icon, served by the device.
    eq(select(2, html:gsub("href=", "")), n + 1, "an href outside an <a>")
    eq(select(2, html:gsub('<link rel="icon" type="image/svg%+xml" href="/favicon.svg">', "")), 1,
        "the tab icon")
    assert(#html < 32768, "page is " .. #html .. " bytes")
end)

t.test("the size and free space are checked before the upload is sent", function()
    local rest = outsideStrings(PackPage.html())
    local click = rest:match("%$%('install'%)%.onclick = function %(%) {(.-)\n  };")
    assert(click, "no install handler")
    local get = click:find("req('GET', '/status'", 1, true)
    local send = click:find("send(f)", 1, true)
    assert(get and send and get < send, "the upload is not preceded by a /status check")
    assert(click:find("f.size > d.max", 1, true), "max not checked")
    assert(click:find("f.size * SPACE_FACTOR > d.free", 1, true), "free not checked")
    assert(click:find("typeof d.free === 'number'", 1, true), "an unknown free (null) must not refuse")
    assert(click:find("S.no_space_need", 1, true) and click:find("S.too_big", 1, true))
    -- The page's factor is the device's.
    local factor = rest:match("var SPACE_FACTOR = ([%d.]+);")
    local pi = io.open("lib/bookshelf_pack_install.lua"):read("*a")
    eq(factor, pi:match("PackInstall%.SPACE_FACTOR = ([%d.]+)"))
end)

t.test("a 503 says the device is busy with another upload", function()
    local rest = outsideStrings(PackPage.html())
    local n = 0
    for _ in rest:gmatch("=== 503%) [^\n]-S%.busy_other") do n = n + 1 end
    assert(n >= 3, "503 handled in " .. n .. " places")
    assert(not rest:find("503[^\n]-S%.failed"), "a 503 reads as a network failure")
    assert(PackPage.STRINGS().busy_other:find("busy with another upload", 1, true))
end)

t.test("the code is re-read from the fragment; a wrong one is cleared from it", function()
    local rest = outsideStrings(PackPage.html())
    assert(rest:find("addEventListener('hashchange'", 1, true), "no hashchange handler")
    local req = rest:match("function req%(method, path, body, cb%) {(.-)\n  }")
    assert(req and req:find("useHash()", 1, true), "req does not re-read the fragment")
    local send = rest:match("function send%(f%) {(.-)\n  }")
    assert(send and send:find("useHash()", 1, true), "the upload does not re-read the fragment")
    local ask = rest:match("function askCode%(wrong%) {(.-)\n  }")
    assert(ask and ask:find("history.replaceState", 1, true), "a wrong code stays in the fragment")
end)

t.test("sizes under 10 MB show one decimal", function()
    local rest = outsideStrings(PackPage.html())
    local mb = rest:match("function mb%(n%) {(.-)\n  }")
    assert(mb and mb:find("v < 10 ? v.toFixed(1)", 1, true), "mb() rounds small sizes to 0")
end)

t.test("an error with a partial result still lists what went in", function()
    local rest = outsideStrings(PackPage.html())
    local branch = rest:match("d%.state === 'error'%) {(.-)} else {")
    assert(branch and branch:find("if (d.result) showResult(d.result);", 1, true), "partial result not shown")
end)

t.test("the tab icon is Bookshelf's, plain SVG with nothing to fetch or run", function()
    local svg = PackPage.FAVICON
    assert(type(svg) == "string" and svg:find("^<svg "), "not an svg")
    assert(svg:find('viewBox="0 0 48 48"', 1, true), "not the 48-unit drawing")
    assert(not svg:find("<script", 1, true), "script in the icon")
    assert(not svg:find("href", 1, true), "the icon links out")
    assert(not svg:find("url%("), "the icon fetches")
end)

t.test("CSP opens only the docs origin for images and fetches", function()
    PackPage._docs_base = nil
    eq(PackPage.origin(), "https://andyhazz.github.io")
    local csp = PackPage.csp()
    eq(csp, "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
        .. "img-src 'self' https://andyhazz.github.io; connect-src 'self' https://andyhazz.github.io")
    assert(not csp:find("*", 1, true), "wildcard in CSP")
    assert(not csp:find("unsafe-eval", 1, true), "unsafe-eval in CSP")
end)

t.test("the CSP origin follows the _docs_base seam, scheme and port kept, path dropped", function()
    PackPage._docs_base = "http://192.168.50.76:8000/some/path/"
    eq(PackPage.origin(), "http://192.168.50.76:8000")
    local csp = PackPage.csp()
    assert(csp:find("img-src 'self' http://192.168.50.76:8000;", 1, true), csp)
    assert(csp:find("connect-src 'self' http://192.168.50.76:8000", 1, true), csp)
    assert(not csp:find("andyhazz.github.io", 1, true), csp)
    PackPage._docs_base = nil
end)

t.test("a malformed _docs_base cannot inject into the CSP", function()
    local DEFAULT = "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'"
    local bad = {
        "https://a.com;script-src */x", "https://a.com'/", "https://a b.com/",
        "https://a.com\r\nX: y/", "a.com/path/", "javascript:x", "", "https://",
        "https://a.com:80x/", "https://a.com,b/",
    }
    for _i, v in ipairs(bad) do
        PackPage._docs_base = v
        eq(PackPage.origin(), nil, "origin accepted " .. string.format("%q", v))
        eq(PackPage.csp(), DEFAULT, "csp not the default for " .. string.format("%q", v))
    end
    PackPage._docs_base = "https://example.org:8443"
    eq(PackPage.origin(), "https://example.org:8443")
    PackPage._docs_base = nil
end)

-- The previews (header strip and shop) ----------------------------------------

-- The page's JS (the last <script> without a type).
local function pageJs(html)
    local js = html:match("<script>\n(.-)</script>")
    assert(js, "no page script")
    return js
end

-- The validator's source, between its marker comments.
local function validatorJs(html)
    local v = html:match("// <validate>\n(.-)// </validate>")
    assert(v, "no validator markers")
    return v
end

t.test("the manifest URL is built from the docs base", function()
    PackPage._docs_base = "http://127.0.0.1:8765/docs/"
    local html = PackPage.html()
    PackPage._docs_base = nil
    local cfg = html:match('<script id="c" type="application/json">(.-)</script>')
    assert(cfg, "no config block")
    assert(cfg:find('"base":"http://127.0.0.1:8765/docs/"', 1, true), cfg)
    local js = pageJs(html)
    assert(js:find("fetch(BASE + 'assets/showcase/packs.json'", 1, true), "manifest URL not from the base")
    assert(PackPage.html():find('"base":"https://andyhazz.github.io/bookshelf-docs/"', 1, true), "default base")
end)

t.test("a base the CSP would refuse is not handed to the page", function()
    for _i, v in ipairs({ "javascript:x", "https://a.com;x/", "", "https://a.com/\"</script>" }) do
        PackPage._docs_base = v
        local cfg = PackPage.html():match('<script id="c" type="application/json">(.-)</script>')
        PackPage._docs_base = nil
        eq(cfg, '{"base":""}', "base kept for " .. string.format("%q", v))
    end
end)

t.test("the config block has no <", function()
    PackPage._docs_base = "https://a.com/x</b>/"
    local cfg = PackPage.html():match('<script id="c" type="application/json">(.-)</script>')
    PackPage._docs_base = nil
    assert(cfg and not cfg:find("<", 1, true), tostring(cfg))
end)

t.test("every image URL is the base, assets/, then a validated path", function()
    local js = pageJs(PackPage.html())
    local fn = js:match("function asset%(p%) {(.-)}")
    eq(fn and fn:gsub("^%s+", ""):gsub("%s+$", ""), "return BASE + 'assets/' + p;")
    -- Every src set in the page comes from asset().
    local n = 0
    for rhs in js:gmatch("%.src = ([^;\n]+);") do
        n = n + 1
        assert(rhs:find("^asset%(") or rhs == "u", "src from " .. rhs)
    end
    assert(n >= 3, "only " .. n .. " src assignments")
    for u in js:gmatch("var u = ([^;\n]+);") do assert(u:find("^asset%("), "u from " .. u) end
    assert(not js:find("srcset", 1, true) and not js:find("setAttribute('src'", 1, true))
end)

t.test("strip and shop start hidden; only a valid manifest shows them", function()
    local html = PackPage.html()
    local rest = outsideStrings(html)
    assert(rest:find('<div id="strip"[^>]* hidden'), "strip not hidden at first")
    assert(rest:find('<section id="shop"[^>]* hidden'), "shop not hidden at first")
    local js = pageJs(html)
    local strip = js:match("function buildStrip%(m%) {(.-)\n  }")
    local shop = js:match("function buildShop%(m%) {(.-)\n  }")
    assert(strip and shop, "no builders")
    assert(strip:find("$('strip').hidden = false", 1, true))
    -- The strip downloads a capped number of frames, whatever the manifest holds.
    assert(strip:find("frames = frames.slice(0, STRIP_MAX)", 1, true), "strip not capped")
    assert(js:find("var STRIP_MAX = 18;", 1, true), "STRIP_MAX")
    assert(shop:find("$('shop').hidden = false", 1, true))
    local outside = 0
    for _ in js:gsub("function buildStrip%(m%) {.-\n  }", ""):gsub("function buildShop%(m%) {.-\n  }", "")
        :gmatch("%$%('s[th][ro][ip]p?'%)%.hidden = false") do outside = outside + 1 end
    eq(outside, 0, "strip or shop shown outside the builders")
    local load = js:match("function loadPreviews%(%) {(.-)\n  }")
    assert(load, "no loader")
    local v = load:find("validManifest(", 1, true)
    local b1, b2 = load:find("buildStrip(m)", 1, true), load:find("buildShop(m)", 1, true)
    assert(v and b1 and b2 and v < b1 and v < b2, "built before validation")
    assert(load:find("if (!m) return;", 1, true), "an invalid manifest goes on")
end)

t.test("the shop and strip are built once; polling never rebuilds them", function()
    local js = pageJs(PackPage.html())
    eq(select(2, js:gsub("buildShop%(", "")), 2, "buildShop defined and called once")
    eq(select(2, js:gsub("buildStrip%(", "")), 2, "buildStrip defined and called once")
    eq(select(2, js:gsub("loadPreviews%(", "")), 2, "loadPreviews defined and called once")
    local render = js:match("function render%(d%) {(.-)\n  }")
    assert(render, "no render")
    for _i, bad in ipairs({ "buildShop", "buildStrip", "loadPreviews", "chips", "'r1'", "'r2'" }) do
        assert(not render:find(bad, 1, true), "render touches " .. bad)
    end
    local poll = js:match("function poll%(%) {(.-)\n  }")
    assert(poll and not poll:find("Preview", 1, true) and not poll:find("build", 1, true))
end)

t.test("the header goes to one row after waiting, without rebuilding", function()
    local html = PackPage.html()
    local js = pageJs(html)
    local render = js:match("function render%(d%) {(.-)\n  }")
    assert(render:find("if (d.state !== 'waiting') compact();", 1, true), "render does not compact")
    local compact = js:match("function compact%(%) {(.-)}")
    assert(compact and not compact:find("clear", 1, true) and not compact:find("build", 1, true), compact)
    assert(html:find(".done #r2{display:none}", 1, true), "second row stays in the compact header")
    assert(html:find("@media (prefers-reduced-motion:reduce){.row{animation:none}", 1, true), "no reduced motion")
    assert(not html:find(":hover", 1, true), "a hover/touch pause")
end)

t.test("shop, docs and title strings come from STRINGS", function()
    local S = PackPage.STRINGS()
    eq(S.shop_title, "More from the shop")
    eq(S.kofi, "Visit the Ko-fi shop")
    eq(S.how_packs, "How theme packs work")
    eq(S.title, "Add theme packs")
    -- No count with a noun: the page cannot pick a plural form per language.
    eq(S.done_n, "Packs installed: %1")
    eq(S.shop_note, "Packs for color and black and white screens.")
    local rest = outsideStrings(PackPage.html())
    for _i, phrase in ipairs({ "More from the shop", "Ko-fi shop", "How theme packs work", "Add theme packs",
        "Use one now", "'updated'", '"updated"', ">updated<" }) do
        assert(not rest:find(phrase, 1, true), "literal outside STRINGS: " .. phrase)
    end
    for _i, k in ipairs({ "shop_title", "kofi", "how_packs", "guide", "subtitle" }) do
        assert(rest:find('data-s="' .. k .. '"', 1, true), "no element for " .. k)
    end
    for _k, v in pairs(S) do
        assert(not v:find("\226\128[\147\148]"), "a long dash in " .. v)
        assert(not v:find("colour", 1, true), "British spelling in a source string: " .. v)
    end
end)

t.test("the validator's patterns are strict", function()
    local v = validatorJs(PackPage.html())
    assert(v:find("PATH = /^showcase\\/[a-z0-9-]+\\.webp$/", 1, true), "path pattern changed")
    assert(v:find("SLUG = /^[a-z0-9-]+$/", 1, true), "slug pattern changed")
    assert(v:find("hasOwnProperty", 1, true), "reads inherited keys")
    assert(v:find("own(m, 'version') !== 1) return null", 1, true), "version not checked")
    assert(not v:find("innerHTML", 1, true) and not v:find("eval", 1, true))
end)

-- Ruling G: the validator itself, run under node against hostile manifests.
local NODE_CHECK = [=[
const fs = require('fs');
const V = new Function(fs.readFileSync(process.argv[2], 'utf8') + '\nreturn validManifest;')();
const fails = [];
function ok(c, m) { if (!c) fails.push(m); }
const J = (o) => JSON.parse(JSON.stringify(o));
const good = { version: 1, shop: 'https://ko-fi.com/andyhazz/shop', packs: [{
  name: 'Autumn', slug: 'autumn', line: 'Leaves on every shelf.', chip: 'showcase/pack-autumn-chip.webp',
  shots: { light: 'showcase/pack-autumn-light.webp', dark: 'showcase/pack-autumn-dark.webp' },
  small: { light: 'showcase/pack-autumn-light-s.webp' } }], looks: ['showcase/look-a.webp'] };
let r = V(J(good));
ok(r && r.packs.length === 1 && r.looks.length === 1, 'good manifest dropped');
ok(r && r.packs[0].chip === 'showcase/pack-autumn-chip.webp', 'chip dropped');
ok(r && r.packs[0].shots.dark === 'showcase/pack-autumn-dark.webp' && r.packs[0].small.light, 'variants dropped');
ok(r && JSON.stringify(Object.keys(r).sort()) === '["looks","packs"]', 'extra top-level keys');
ok(r && JSON.stringify(Object.keys(r.packs[0]).sort()) === '["chip","line","name","shots","slug","small"]', 'pack keys');
// Hostile paths: every image slot drops them.
for (const p of ['javascript:alert(1)', 'https://evil/x.webp', '../x.webp', 'showcase/../x.webp', '/showcase/x.webp',
  '//evil/x.webp', 'showcase/x.webp?y', 'showcase/X.webp', 'showcase/x.png', 'showcase/x.webp\n',
  'data:image/webp;base64,AA', 'showcase/sub/x.webp', ' showcase/x.webp', 'showcase/' + 'a'.repeat(200) + '.webp',
  42, null, ['showcase/x.webp'], { p: 'showcase/x.webp' }]) {
  const m = J(good);
  m.packs[0].chip = p; m.packs[0].shots = { light: p, dark: p, grey: p }; m.packs[0].small = { light: p }; m.looks = [p];
  r = V(m);
  ok(r && r.packs[0].chip === null && r.packs[0].shots === null && r.packs[0].small === null && r.looks.length === 0,
    'path kept: ' + JSON.stringify(p));
}
// Wrong shapes at the top: nothing.
for (const m of [null, 1, 'x', [], [good], {}, { version: '1', packs: good.packs }, { version: 2, packs: good.packs },
  { version: 1 }, { version: 1, packs: 'x' }, { version: 1, packs: { 0: good.packs[0], length: 1 } },
  { version: 1, packs: [null, 1, 'x', []] }]) {
  ok(V(J(m)) === null, 'accepted ' + JSON.stringify(m));
}
// Bad packs dropped, good ones kept.
const bad = [{ name: 1, slug: 'a' }, { name: ['a'], slug: 'a' }, { name: '', slug: 'a' }, { name: 'x'.repeat(41), slug: 'a' },
  { name: 'A', slug: 'Autumn' }, { name: 'A', slug: 'a/b' }, { name: 'A', slug: '../x' }, { name: 'A' }, { slug: 'a' },
  { name: 'A', slug: 'a b' }, { name: 'A', slug: 'javascript:x' }];
r = V({ version: 1, packs: bad.concat([good.packs[0]]) });
ok(r && r.packs.length === 1 && r.packs[0].slug === 'autumn', 'bad pack kept');
// Wrong types for optional fields: dropped, pack kept.
r = V({ version: 1, packs: [{ name: 'A', slug: 'a', line: 'x'.repeat(161), chip: 5, shots: 'showcase/x.webp', small: [] }] });
ok(r && r.packs[0].line === '' && r.packs[0].chip === null && r.packs[0].shots === null && r.packs[0].small === null, 'bad optional kept');
// Oversized arrays: bounded.
const many = []; for (let i = 0; i < 5000; i++) many.push(good.packs[0]);
const looks = []; for (let i = 0; i < 5000; i++) looks.push('showcase/look-a.webp');
r = V(J({ version: 1, packs: many, looks: looks }));
ok(r && r.packs.length === 40, 'packs not capped: ' + (r && r.packs.length));
ok(r && r.looks.length <= 60, 'looks not capped: ' + (r && r.looks.length));
// Prototype pollution: an own __proto__ key is just data, and never read.
r = V(JSON.parse('{"version":1,"__proto__":{"packs":[{"name":"A","slug":"a"}],"polluted":1}}'));
ok(r === null, 'packs read through __proto__');
r = V(JSON.parse('{"version":1,"packs":[{"name":"A","slug":"a","__proto__":{"chip":"showcase/x.webp"},' +
  '"shots":{"__proto__":{"light":"showcase/x.webp"}},"small":{"constructor":{"light":"showcase/x.webp"}}}]}'));
ok(r && r.packs[0].chip === null && r.packs[0].shots === null && r.packs[0].small === null, 'field read through __proto__');
r = V(JSON.parse('{"version":1,"packs":[{"name":"A","slug":"a"}],"looks":{"__proto__":["showcase/x.webp"]}}'));
ok(r && r.looks.length === 0, 'looks read through __proto__');
ok(V(Object.create(J(good))) === null, 'inherited keys read');
const inh = J(good); inh.packs[0] = Object.create(good.packs[0]);
ok(V(inh) === null, 'inherited pack keys read');
ok(({}).polluted === undefined && ({}).chip === undefined && ({}).light === undefined, 'Object.prototype polluted');
// A name is text, kept as given (the page sets it with textContent).
r = V({ version: 1, packs: [{ name: '<img src=x onerror=alert(1)>', slug: 'x' }] });
ok(r && r.packs[0].name === '<img src=x onerror=alert(1)>', 'name changed');
console.log(fails.length ? 'FAILED\n' + fails.join('\n') : 'ALL OK');
]=]

t.test("the validator drops hostile manifests (node)", function()
    local has = os.execute("command -v node >/dev/null 2>&1")
    if not (has == true or has == 0) then return t.skip("node not installed") end
    local src, chk = os.tmpname(), os.tmpname()
    local f = assert(io.open(src, "w")); f:write(validatorJs(PackPage.html())); f:close()
    f = assert(io.open(chk, "w")); f:write(NODE_CHECK); f:close()
    local p = io.popen('node "' .. chk .. '" "' .. src .. '" 2>&1')
    local out = p:read("*a")
    p:close()
    os.remove(src); os.remove(chk)
    assert(out:find("ALL OK", 1, true), out)
end)

t.test("installed packs get a thumbnail by name, else an initial", function()
    local js = pageJs(PackPage.html())
    local pf = js:match("function packFor%(name%) {(.-)\n  }")
    assert(pf and pf:find("toLowerCase", 1, true), "no name match")
    local th = js:match("function thumb%(row, name%) {(.-)\n  }")
    assert(th and th:find("charAt(0)", 1, true), "no initial")
    local sr = js:match("function showResult%(r%) {(.-)\n  }")
    assert(sr and sr:find("S.badge_new", 1, true) and sr:find("S.badge_updated", 1, true), "no badges")
end)

-- The code goes out as a request header, and XMLHttpRequest.setRequestHeader
-- throws on any character past U+00FF: a phone keyboard that types Arabic-Indic
-- digits (inputmode="numeric" in an Arabic or Persian locale) left the page
-- silently doing nothing. The code is made plain ASCII before it is used.
local CODE_CHECK = [=[
const fs = require('fs');
const P = new Function(fs.readFileSync(process.argv[2], 'utf8') + '\nreturn plainCode;')();
const fails = [];
function eq(a, b) { if (a !== b) fails.push(JSON.stringify(a) + ' ~= ' + JSON.stringify(b)); }
eq(P('1234'), '1234');
eq(P(' 12 34 '), '1234');
eq(P('١٢٣٤'), '1234');
eq(P('۵۶۷۸'), '5678');
eq(P('９０'), '90');
eq(P('12\n34'), '1234');
eq(P('12é34一'), '1234');
eq(P(''), '');
for (const s of ['١٢٣٤', '12一', 'ÿĀ']) {
  if (!/^[\x21-\x7e]*$/.test(P(s))) fails.push('not plain: ' + JSON.stringify(P(s)));
}
console.log(fails.length ? 'FAILED\n' + fails.join('\n') : 'ALL OK');
]=]

t.test("the code is made plain ASCII before it becomes a header (node)", function()
    local js = pageJs(PackPage.html())
    local fn = js:match("// <code>\n(.-)// </code>")
    assert(fn, "no plainCode markers")
    -- Both ways in: the URL fragment and the typed box.
    local hc = js:match("function hashCode%(%) {(.-)\n  }")
    assert(hc and hc:find("plainCode(", 1, true), "fragment code not made plain")
    local ok_fn = js:match("%$%('codeok'%)%.onclick = function %(%) {(.-)\n  };")
    assert(ok_fn and ok_fn:find("plainCode(", 1, true), "typed code not made plain")
    local has = os.execute("command -v node >/dev/null 2>&1")
    if not (has == true or has == 0) then return t.skip("node not installed") end
    local src, chk = os.tmpname(), os.tmpname()
    local f = assert(io.open(src, "w")); f:write(fn); f:close()
    f = assert(io.open(chk, "w")); f:write(CODE_CHECK); f:close()
    local p = io.popen('node "' .. chk .. '" "' .. src .. '" 2>&1')
    local out = p:read("*a")
    p:close()
    os.remove(src); os.remove(chk)
    assert(out:find("ALL OK", 1, true), out)
end)

t.done()
