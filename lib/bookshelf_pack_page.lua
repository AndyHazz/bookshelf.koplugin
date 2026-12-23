-- The install web page: the one page a phone or computer browser opens to
-- upload a theme pack zip to the device and apply what was installed.
--
-- One static page with its CSS and JS inline (the server's CSP allows nothing
-- else). Its words come from STRINGS() through gettext, put in at serve time
-- as JSON in <script id="s" type="application/json">. Every "<" in that JSON
-- becomes the escape \u003c, so no translation can close the tag or open a comment
-- ("<!--" in a script changes how the HTML parser finds its end).
--
-- The page talks to the routes in lib/bookshelf_pack_install.lua. It reads
-- the pairing code from the URL fragment (the QR code carries it there, so it
-- never reaches the server in a URL) or asks for it, and sends it on every
-- request as X-Bookshelf-Code. The fragment is read again before each
-- request and when it changes (a second scan of the QR code). A wrong code
-- is never retried on its own: five wrong ones stop the server. After one,
-- the fragment is cleared, so a reload does not send it again.
-- Before an upload the page checks /status's max and free: a browser sends
-- the whole body before it reads an early 413 or 507, and then usually
-- reports a dropped connection instead. /status is polled only while an upload is
-- receiving or unpacking, since every request keeps the device's idle timer
-- from running out.
--
-- All text from the device (pack names, reasons, shelf labels, messages) is
-- set with textContent or option.text, never parsed as HTML: pack names come
-- from zip paths, which whoever made the zip controls.
--
-- Previews: the phone's browser (never the e-reader) fetches a small manifest
-- from the docs site, <base>assets/showcase/packs.json, and builds the header
-- strip and the "More from the shop" section from it, once. The manifest is
-- validated strictly in the page (validManifest, between the <validate>
-- markers; the tests run it under node): known keys only, image paths only
-- under showcase/, so every image URL is the base, "assets/", then that path.
-- Without the manifest (offline phone, docs down, bad data) both stay
-- hidden and the install works as before.

local _ = require("lib/bookshelf_i18n").gettext

local PackPage = {}

-- Seam for tests: the JSON encoder.
PackPage._encode = nil

-- The browser tab's icon, served by the device at /favicon.svg: the same
-- filled drawing as the docs site's favicon (four spines over the logo's two
-- planks), dark on light and light on dark. Without it every browser asks for
-- /favicon.ico and gets a 404.
PackPage.FAVICON = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">'
    .. '<style>g{fill:#1e1c19}@media (prefers-color-scheme:dark){g{fill:#f1ebe0}}</style>'
    .. '<g><rect x="6" y="9.5" width="7" height="20.5" rx="1"/>'
    .. '<rect x="15" y="13" width="6" height="17" rx="1"/>'
    .. '<rect x="23" y="6.5" width="9" height="23.5" rx="1"/>'
    .. '<rect x="34" y="11.5" width="7" height="18.5" rx="1"/>'
    .. '<rect x="3" y="31.5" width="42" height="4" rx="1"/>'
    .. '<rect x="3" y="37.5" width="42" height="4" rx="1"/></g></svg>'

-- Where the docs site lives. Only the phone's browser fetches from it (theme
-- pack previews); the e-reader makes no request.
PackPage.DOCS_BASE = "https://andyhazz.github.io/bookshelf-docs/"
-- Seam for tests and the device check: a different base (e.g. a laptop copy).
PackPage._docs_base = nil

function PackPage.docsBase()
    return PackPage._docs_base or PackPage.DOCS_BASE
end

-- scheme://host[:port] of the docs base, no path. Strict on purpose: the
-- result goes into a response header, so anything but a plain host (and
-- digits for a port) gives nil.
function PackPage.origin()
    local base = PackPage.docsBase()
    if type(base) ~= "string" then return nil end
    local o, rest = base:match("^(https?://[%w%.%-]+)(.*)$")
    if not o then return nil end
    local port, tail = rest:match("^(:%d+)(.*)$")
    if port then o, rest = o .. port, tail end
    if rest ~= "" and rest:sub(1, 1) ~= "/" then return nil end
    return o
end

-- The page's Content-Security-Policy: the server's own, plus images and the
-- manifest fetch from the docs origin only.
function PackPage.csp()
    local o = PackPage.origin()
    if not o then
        return "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'"
    end
    return "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
        .. "img-src 'self' " .. o .. "; connect-src 'self' " .. o
end

-- The base the page fetches previews from: the docs base when the CSP allows
-- its origin and its path is plain, ending in "/"; else "" (no previews).
local function pageBase()
    local o = PackPage.origin()
    if not o then return "" end
    local path = PackPage.docsBase():sub(#o + 1)
    if path == "" then path = "/" end
    if not path:match("^/[%w%-%._~/]*$") then return "" end
    if path:sub(-1) ~= "/" then path = path .. "/" end
    return o .. path
end

function PackPage.STRINGS()
    return {
        title = _("Add theme packs"),
        subtitle = _("Send theme packs to your e-reader over this Wi-Fi."),
        done_one = _("Installed 1 pack"),
        done_n = _("Packs installed: %1"),
        code_label = _("Code shown on the device"),
        code_ok = _("OK"),
        code_wrong = _("That code is wrong. Check the code on the device and type it again."),
        zip_label = _("Choose a zip"),
        drop_title = _("Choose a pack or bundle"),
        drop_note = _("The zip you downloaded from the shop"),
        install = _("Install"),
        reinstall_note = _("Installing a pack you already have resets it to the original."),
        no_file = _("Choose a zip file first."),
        uploading = _("Uploading %1 MB of %2 MB"),
        unpacking = _("Unpacking\xE2\x80\xA6"),
        busy = _("The device is still unpacking the last zip. Try again in a moment."),
        busy_other = _("The device is busy with another upload. Try again in a moment."),
        too_big = _("That file is too big. The most the device takes is 300 MB."),
        no_space = _("Not enough free space on the device."),
        no_space_need = _("Not enough free space on the device. This zip needs about %1 MB free."),
        failed = _("The upload failed. Check the device is still on the same network, then try again."),
        lost = _("Lost contact with the device. Is the install screen still open?"),
        installed_new = _("Installed"),
        badge_new = _("new"),
        badge_updated = _("updated"),
        sleep_installed = _("Sleep screens"),
        skipped = _("Skipped"),
        skipped_files = _("Files inside packs skipped (not images or JSON): %1"),
        bad = _("Not installed"),
        sleep_bad = _("Sleep screens not installed"),
        item_reason = _("%1: %2"),
        nothing = _("Nothing was installed from that zip."),
        apply_title = _("Use one now"),
        pack_label = _("Theme pack"),
        mode_none = _("Just install"),
        mode_default = _("Set as default"),
        mode_shelves = _("Default for selected shelves"),
        mode_default_clear = _("Set as default and clear shelf overrides"),
        use_sleep = _("Use as sleep screen"),
        apply = _("Apply"),
        sleep_set = _("Sleep screen set. To change it: Settings > Screen > Sleep screen."),
        shop_title = _("More from the shop"),
        shop_note = _("Packs for color and black and white screens."),
        kofi = _("Visit the Ko-fi shop"),
        how_packs = _("How theme packs work"),
        guide = _("Bookshelf user guide"),
    }
end

local PAGE_HEAD = [==[<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Bookshelf</title>
<link rel="icon" type="image/svg+xml" href="/favicon.svg">
<style>
:root{--ink:#2a2622;--mut:#6b635a;--acc:#8a4b2a;--btn:#9c5428;--dk:#16140f;--ln:#e6dccb}
*{box-sizing:border-box}
[hidden]{display:none!important}
body{font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;margin:0;color:var(--ink);background:#f4efe6}
.hd{position:relative;overflow:hidden;background:var(--dk);color:#f6efe3}
.hd.has{height:230px}
.done .hd.has{height:170px}
.plane{position:absolute;inset:-30px -30% auto -30%;transform:rotateX(14deg) rotateZ(-6deg);display:flex;flex-direction:column;gap:12px;padding-top:14px}
.row{display:flex;gap:12px;width:max-content;animation:slide 60s linear infinite}
#r2{animation-direction:reverse}
.done #r2{display:none}
@keyframes slide{to{transform:translateX(-50%)}}
.mini{flex:none;width:84px;aspect-ratio:3/4;border-radius:8px;background:#1d1b19;padding:4px 4px 9px;box-shadow:0 8px 18px #0006}
.mini img,.layer img{width:100%;height:100%;object-fit:cover;display:block}
.shade{position:absolute;inset:0;background:linear-gradient(180deg,#16140f22,#16140fbb 55%,#16140f)}
.hd:not(.has) .shade{display:none}
.title{position:relative;padding:1.4rem 1.2rem 1rem;max-width:34rem;margin:0 auto}
.has .title{position:absolute;left:0;right:0;bottom:0}
.tag{display:inline-block;font-size:.68rem;letter-spacing:.08em;text-transform:uppercase;padding:.1rem .5rem;border-radius:999px;background:var(--acc);color:#fff}
h1{font:1.6rem/1.15 Georgia,serif;margin:.3rem 0 0}
.title p{margin:.15rem 0 0;opacity:.85;font-size:.88rem}
main{max-width:34rem;margin:0 auto}
section{margin:1rem;background:#fff;border-radius:16px;padding:1rem;box-shadow:0 2px 12px #0000000d}
section>:first-child{margin-top:0}
h2{font-size:1rem;margin:0 0 .5rem}
h3{font-size:.95rem;margin:.9rem 0 .2rem}
label{display:block;margin:.35rem 0}
select,input[type=text]{font:inherit;width:100%;padding:.5rem;border-radius:10px;border:1px solid #ddd2c0;background:#fff;margin:.2rem 0}
#code{width:7em;letter-spacing:.2em}
button{font:inherit;font-weight:600;padding:.55rem 1.2rem;margin-top:.6rem;border-radius:10px;border:0;background:var(--btn);color:#fff}
button:disabled{opacity:.5}
.btn{display:block;width:100%;text-align:center;padding:.75rem;margin-top:.8rem;border-radius:10px;font-weight:600;color:#fff;background:var(--btn);text-decoration:none}
.kofi{background:#1b6f9c}
.vh{position:absolute;width:1px;height:1px;opacity:0;overflow:hidden}
.drop{border:2px dashed #d6c8b2;border-radius:12px;padding:1.1rem;text-align:center;color:var(--mut);cursor:pointer;margin:0;overflow-wrap:anywhere}
.drop b{display:block;color:var(--ink)}
.vh:focus-visible+.drop{outline:2px solid var(--btn);outline-offset:2px}
progress{-webkit-appearance:none;appearance:none;width:100%;height:10px;border:0;border-radius:999px;background:#eee5d6;overflow:hidden;margin-top:.8rem}
progress::-webkit-progress-bar{background:#eee5d6}
progress::-webkit-progress-value{background:#c9773f}
progress::-moz-progress-bar{background:#c9773f}
ul{margin:.2rem 0;padding-left:1.3rem}
.note{color:var(--mut);font-size:.85rem;margin:.5rem 0 0}
.msg{margin:.6rem 0 0}
.bad{color:#a00}
.sub{margin-left:1.6rem}
select.sub{width:calc(100% - 1.6rem)}
.ok{display:flex;gap:.6rem;align-items:center;padding:.35rem 0;border-bottom:1px solid #f1eadf;font-size:.95rem;overflow-wrap:anywhere}
.thumb{flex:none;width:38px;height:38px;border-radius:8px;background:#efe6d6;color:var(--acc);display:flex;align-items:center;justify-content:center;font-weight:600;overflow:hidden}
.thumb img{width:100%;height:100%;object-fit:cover}
.badge{margin-left:auto;flex:none;font-size:.75rem;padding:.1rem .5rem;border-radius:999px;background:#e8f2e3;color:#2f5a23}
.badge.r{background:#f3ece0;color:var(--acc)}
.modes{display:grid;gap:3px;padding:3px;border:1px solid #ddd2c0;border-radius:10px;margin:.4rem 0}
.modes label{margin:0;position:relative}
.modes input{position:absolute;opacity:0}
.modes span{display:block;padding:.4rem .6rem;border-radius:8px;font-size:.9rem;color:var(--mut)}
.modes input:checked+span{background:var(--ink);color:#fff}
.modes input:focus-visible+span{outline:2px solid var(--btn)}
.shop{background:linear-gradient(135deg,#f6efe3,#e9dfcd)}
.shop p{margin:.1rem 0 .7rem;color:var(--mut);font-size:.88rem}
.big{position:relative;width:220px;margin:0 auto;aspect-ratio:3/4;border-radius:14px;background:#1d1b19;box-shadow:0 12px 26px #0004}
.layer{position:absolute;inset:8px 8px 18px;border-radius:3px;overflow:hidden}
.wipe{clip-path:circle(0% at 50% 50%)}
.wipe.go{clip-path:circle(75% at 50% 50%);transition:clip-path .9s cubic-bezier(.6,0,.2,1)}
.shop #shopline{text-align:center;margin:.7rem 0 0;color:var(--ink);min-height:2.8em}
.chips{display:flex;gap:.4rem;overflow-x:auto;padding:.6rem 0 .2rem;scrollbar-width:none}
.chip{flex:none;display:flex;align-items:center;gap:.35rem;margin:0;padding:.2rem .7rem .2rem .2rem;border-radius:999px;background:#fff;color:var(--ink);border:1px solid #e1d6c3;font-size:.85rem;font-weight:400;min-height:34px}
.chip img{width:26px;height:26px;border-radius:50%;object-fit:cover}
.chip.on{border-color:var(--acc);box-shadow:0 0 0 2px #8a4b2a55}
footer{text-align:center;font-size:.88rem;color:var(--mut);padding:0 1rem 1.6rem}
footer a{color:var(--acc)}
@media (prefers-reduced-motion:reduce){.row{animation:none}.wipe.go{transition:none}}
</style>
</head><body><header id="hd" class="hd">
<div id="strip" class="plane" aria-hidden="true" hidden><div class="row" id="r1"></div><div class="row" id="r2"></div></div>
<div class="shade"></div>
<div class="title"><span class="tag">Bookshelf</span><h1 id="h1" data-s="title"></h1><p data-s="subtitle"></p></div>
</header><main>
<section id="codebox" hidden>
<label for="code" data-s="code_label"></label>
<input id="code" type="text" inputmode="numeric" autocomplete="off" maxlength="8">
<button id="codeok" type="button" data-s="code_ok"></button>
<p id="codemsg" class="msg bad" hidden></p>
</section>
<section id="up">
<h2 data-s="zip_label"></h2>
<input id="file" class="vh" type="file" accept=".zip,application/zip">
<label class="drop" for="file"><b data-s="drop_title"></b><span id="fname" data-s="drop_note"></span></label>
<button id="install" class="btn" type="button" data-s="install"></button>
<p class="note" data-s="reinstall_note"></p>
<progress id="prog" value="0" max="1" hidden></progress>
<p id="upmsg" class="msg" hidden></p>
</section>
<section id="res" hidden></section>
<section id="ap" hidden>
<h2 data-s="apply_title"></h2>
<div id="packbox">
<label for="pack" data-s="pack_label"></label>
<select id="pack"></select>
<div id="modes" class="modes"></div>
<div id="shelves" class="sub" hidden></div>
</div>
<div id="sleepbox" hidden>
<label><input id="usesleep" type="checkbox"> <span data-s="use_sleep"></span></label>
<select id="sleep" class="sub"></select>
</div>
<button id="apply" class="btn" type="button" data-s="apply"></button>
<p id="apmsg" class="msg" hidden></p>
<p id="apsleep" class="msg" hidden></p>
</section>
<section id="shop" class="shop" hidden>
<h2 data-s="shop_title"></h2>
<p id="shopnote"></p>
<div class="big"><div class="layer"><img id="bigbase" alt=""></div><div id="wipe" class="layer wipe" aria-hidden="true"><img id="wipeimg" alt=""></div></div>
<p id="shopline"></p>
<div id="chips" class="chips"></div>
<a class="btn kofi" href="https://ko-fi.com/andyhazz/shop" target="_blank" rel="noopener noreferrer" data-s="kofi"></a>
</section>
</main>
<footer><a href="https://andyhazz.github.io/bookshelf-docs/customise/packs/" target="_blank" rel="noopener noreferrer" data-s="how_packs"></a> · <a href="https://andyhazz.github.io/bookshelf-docs/" target="_blank" rel="noopener noreferrer" data-s="guide"></a></footer>
<script id="s" type="application/json">]==]

local PAGE_MID = [==[</script>
<script id="c" type="application/json">]==]

local PAGE_TAIL = [==[</script>
<script>
(function () {
  var S = JSON.parse(document.getElementById('s').textContent);
  function $(id) { return document.getElementById(id); }
  function T(s) {
    var a = arguments;
    return String(s).replace(/%(\d)/g, function (m, n) { return a[+n] !== undefined ? String(a[+n]) : m; });
  }
  function say(el, text, bad) {
    el.textContent = text || '';
    el.className = bad ? 'msg bad' : 'msg';
    el.hidden = !text;
  }
  function clear(el) { while (el.firstChild) el.removeChild(el.firstChild); }
  function add(parent, tag, text) {
    var e = document.createElement(tag);
    if (text !== undefined) e.textContent = text;
    parent.appendChild(e);
    return e;
  }
  // One decimal under 10 MB, so a small zip never reads "0 MB of 0 MB".
  function mb(n) {
    var v = (n || 0) / 1048576;
    return v < 10 ? v.toFixed(1) : String(Math.round(v));
  }
  // The space an upload needs free on the device: as SPACE_FACTOR in
  // bookshelf_pack_install (the zip, its unpacked copy, and room to spare).
  var SPACE_FACTOR = 2.2;

  var nodes = document.querySelectorAll('[data-s]');
  for (var i = 0; i < nodes.length; i++) nodes[i].textContent = S[nodes[i].getAttribute('data-s')] || '';
  document.title = S.title;

  $('file').onchange = function () {
    var f = this.files[0];
    $('fname').textContent = f ? f.name : S.drop_note;
  };

  // <code>
  // The code goes out as a header, and setRequestHeader throws on anything
  // past U+00FF: Arabic-Indic, Persian or full-width digits (what some phone
  // keyboards type in a numeric box) become ASCII; anything else that is not
  // plain printable ASCII is dropped, spaces included.
  function plainCode(s) {
    return String(s).replace(/[\u0660-\u0669\u06f0-\u06f9\uff10-\uff19]/g, function (c) {
      var n = c.charCodeAt(0);
      return String(n - (n >= 0xff10 ? 0xff10 : n >= 0x06f0 ? 0x06f0 : 0x0660));
    }).replace(/[^\x21-\x7e]/g, '');
  }
  // </code>
  function hashCode() {
    try { return plainCode(decodeURIComponent(location.hash.replace(/^#/, ''))); } catch (e) { return ''; }
  }
  var code = hashCode();
  var working = false;
  // The fragment wins when it holds a code: read before every request.
  function useHash() {
    var h = hashCode();
    if (h) code = h;
  }
  window.addEventListener('hashchange', function () {
    var h = hashCode();
    if (!h) return;
    code = h;
    $('codebox').hidden = true;
    if (!working) poll();
  });

  function askCode(wrong) {
    code = '';
    if (wrong && location.hash) {
      // The wrong code is not sent again by a reload.
      try { history.replaceState(null, '', location.pathname + location.search); } catch (e) {}
    }
    $('codebox').hidden = false;
    say($('codemsg'), wrong ? S.code_wrong : '', true);
    $('code').focus();
  }
  $('codeok').onclick = function () {
    var v = plainCode($('code').value);
    if (!v) return;
    code = v;
    $('codebox').hidden = true;
    poll();
  };
  $('code').onkeydown = function (e) { if (e.key === 'Enter') $('codeok').onclick(); };

  function setWorking(on) {
    working = on;
    $('install').disabled = on;
    $('apply').disabled = on;
  }

  // One request with the code; cb(status, parsed JSON or null). Status 0 is
  // a network failure.
  function req(method, path, body, cb) {
    useHash();
    var x = new XMLHttpRequest();
    x.open(method, path);
    x.setRequestHeader('X-Bookshelf-Code', code);
    if (body !== null) x.setRequestHeader('Content-Type', 'application/json');
    x.onload = function () {
      var d = null;
      try { d = JSON.parse(x.responseText); } catch (e) { d = null; }
      cb(x.status, d);
    };
    x.onerror = function () { cb(0, null); };
    x.send(body);
  }

  function poll() {
    if (!code) return askCode(false);
    req('GET', '/status', null, function (st, d) {
      if (st === 403) { setWorking(false); return askCode(true); }
      if (st === 503) { setWorking(false); return say($('upmsg'), S.busy_other, true); }
      if (st !== 200 || !d) { setWorking(false); return say($('upmsg'), S.lost, true); }
      render(d);
      if (d.state === 'receiving' || d.state === 'unpacking') setTimeout(poll, 2000);
    });
  }

  $('install').onclick = function () {
    var f = $('file').files[0];
    if (!f) return say($('upmsg'), S.no_file, true);
    useHash();
    if (!code) return askCode(false);
    $('res').hidden = true;
    say($('apmsg'), '');
    say($('apsleep'), '');
    setWorking(true);
    // Size and space first: refused mid-body, the browser would only say
    // the connection dropped.
    req('GET', '/status', null, function (st, d) {
      if (st === 403) { setWorking(false); say($('upmsg'), ''); return askCode(true); }
      if (st === 503) { setWorking(false); return say($('upmsg'), S.busy_other, true); }
      if (st !== 200 || !d) { setWorking(false); return say($('upmsg'), S.lost, true); }
      if (d.state === 'unpacking') { setWorking(false); return say($('upmsg'), S.busy, true); }
      if (typeof d.max === 'number' && f.size > d.max) {
        setWorking(false);
        return say($('upmsg'), S.too_big, true);
      }
      if (typeof d.free === 'number' && f.size * SPACE_FACTOR > d.free) {
        setWorking(false);
        return say($('upmsg'), T(S.no_space_need, mb(f.size * SPACE_FACTOR)), true);
      }
      send(f);
    });
  };

  function send(f) {
    useHash();
    compact();
    var x = new XMLHttpRequest();
    x.open('PUT', '/upload');
    x.setRequestHeader('X-Bookshelf-Code', code);
    x.setRequestHeader('X-File-Name', encodeURIComponent(f.name));
    var prog = $('prog');
    prog.hidden = false;
    prog.value = 0;
    x.upload.onprogress = function (e) {
      if (!e.lengthComputable) return;
      prog.max = e.total;
      prog.value = e.loaded;
      say($('upmsg'), T(S.uploading, mb(e.loaded), mb(e.total)));
    };
    x.onload = function () {
      var d = null;
      try { d = JSON.parse(x.responseText); } catch (e) { d = null; }
      var err = d && d.error;
      prog.hidden = true;
      if (x.status === 202) { say($('upmsg'), S.unpacking); setTimeout(poll, 2000); return; }
      setWorking(false);
      if (x.status === 403) { say($('upmsg'), ''); return askCode(true); }
      if (x.status === 409) return say($('upmsg'), S.busy, true);
      if (x.status === 503) return say($('upmsg'), S.busy_other, true);
      if (x.status === 413) return say($('upmsg'), S.too_big, true);
      if (x.status === 507) return say($('upmsg'), err || S.no_space, true);
      say($('upmsg'), err || S.failed, true);
    };
    x.onerror = function () { prog.hidden = true; setWorking(false); say($('upmsg'), S.failed, true); };
    x.send(f);
  }

  function list(parent, title, items) {
    if (!items || !items.length) return;
    add(parent, 'h3', title);
    var ul = add(parent, 'ul');
    for (var i = 0; i < items.length; i++) {
      var it = items[i];
      add(ul, 'li', typeof it === 'string' ? it : T(S.item_reason, it.name, it.reason));
    }
  }

  // An installed row: the pack's shop square when the manifest has a pack
  // of that name, else its initial (swapped in later if the manifest comes
  // after the result).
  var THUMBS = [];
  function packFor(name) {
    if (!MAN) return null;
    var n = String(name).toLowerCase();
    for (var i = 0; i < MAN.packs.length; i++) {
      var p = MAN.packs[i];
      if (p.name.toLowerCase() === n || p.slug === n.replace(/\s+/g, '-')) return p;
    }
    return null;
  }
  function chipFor(t) {
    var p = packFor(t.bsName);
    if (!p || !p.chip || t.bsImg) return;
    t.bsImg = true;
    var im = document.createElement('img');
    im.alt = '';
    im.onload = function () { clear(t); t.appendChild(im); };
    im.src = asset(p.chip);
  }
  function thumb(row, name) {
    var t = add(row, 'span', String(name).charAt(0).toUpperCase());
    t.className = 'thumb';
    t.bsName = name;
    THUMBS.push(t);
    chipFor(t);
  }
  function item(parent, name, badge, cls) {
    var r = add(parent, 'div');
    r.className = 'ok';
    thumb(r, name);
    add(r, 'span', name);
    if (badge) add(r, 'span', badge).className = 'badge' + (cls || '');
  }

  function showResult(r) {
    var box = $('res');
    clear(box);
    THUMBS = [];
    var rep = {}, fresh = [];
    for (var i = 0; i < r.replaced.length; i++) rep[r.replaced[i]] = true;
    for (i = 0; i < r.installed.length; i++) if (!rep[r.installed[i]]) fresh.push(r.installed[i]);
    if (r.installed.length) add(box, 'h2', S.installed_new);
    for (i = 0; i < fresh.length; i++) item(box, fresh[i], S.badge_new, '');
    for (i = 0; i < r.replaced.length; i++) item(box, r.replaced[i], S.badge_updated, ' r');
    if (r.sleep.length) add(box, 'h3', S.sleep_installed);
    for (i = 0; i < r.sleep.length; i++) item(box, r.sleep[i]);
    list(box, S.skipped, r.skipped);
    if (r.skipped_files) add(box, 'p', T(S.skipped_files, r.skipped_files)).className = 'note';
    list(box, S.bad, r.bad);
    list(box, S.sleep_bad, r.sleep_bad);
    if (!r.installed.length && !r.sleep.length) add(box, 'p', S.nothing).className = 'msg bad';
    var n = r.installed.length;
    $('h1').textContent = n === 1 ? S.done_one : n > 1 ? T(S.done_n, n) : S.title;
    box.hidden = false;
  }

  var MODES = ['none', 'default', 'shelves', 'default_clear'];
  function mode() {
    var r = document.querySelector('input[name=mode]:checked');
    return r ? r.value : 'none';
  }
  function fill(sel, names, pick) {
    clear(sel);
    for (var i = 0; i < names.length; i++) {
      var o = document.createElement('option');
      o.value = names[i];
      o.text = names[i];
      o.selected = names[i] === pick;
      sel.appendChild(o);
    }
  }

  function showApply(d, r) {
    var packs = d.packs || [], sleep = d.sleep || [];
    $('ap').hidden = !packs.length && !sleep.length;
    $('packbox').hidden = !packs.length;
    var one = r && r.installed.length === 1 ? r.installed[0] : null;
    fill($('pack'), packs, one);
    var modes = $('modes');
    clear(modes);
    for (var i = 0; i < MODES.length; i++) {
      var lab = add(modes, 'label');
      var rb = document.createElement('input');
      rb.type = 'radio';
      rb.name = 'mode';
      rb.value = MODES[i];
      rb.checked = MODES[i] === (one ? 'default' : 'none');
      rb.onchange = function () { $('shelves').hidden = mode() !== 'shelves'; };
      lab.appendChild(rb);
      add(lab, 'span', S['mode_' + MODES[i]]);
    }
    var sh = $('shelves');
    clear(sh);
    sh.hidden = true;
    var shelves = d.shelves || [];
    for (i = 0; i < shelves.length; i++) {
      var l = add(sh, 'label');
      var cb = document.createElement('input');
      cb.type = 'checkbox';
      cb.value = shelves[i].id;
      l.appendChild(cb);
      l.appendChild(document.createTextNode(' ' + shelves[i].label));
    }
    $('sleepbox').hidden = !sleep.length;
    $('usesleep').checked = false;
    fill($('sleep'), sleep, null);
  }

  // One header row once anything has started; only a class changes, so the
  // strip that is running keeps running.
  function compact() { document.body.className = 'done'; }

  function render(d) {
    if (d.state !== 'waiting') compact();
    if (d.state === 'receiving') {
      say($('upmsg'), T(S.uploading, mb(d.received), mb(d.total)));
    } else if (d.state === 'unpacking') {
      setWorking(true);
      say($('upmsg'), S.unpacking);
    } else if (d.state === 'error') {
      setWorking(false);
      say($('upmsg'), d.error || S.failed, true);
      // Packs already in place when the unpack failed are still listed.
      if (d.result) showResult(d.result);
      showApply(d, null);
    } else {
      setWorking(false);
      if (d.state === 'done') say($('upmsg'), '');
      if (d.state === 'done' && d.result) showResult(d.result);
      showApply(d, d.state === 'done' ? d.result : null);
    }
  }

  $('apply').onclick = function () {
    var body = { mode: mode() };
    if (!$('packbox').hidden && $('pack').value) body.pack = $('pack').value;
    if (body.mode === 'shelves') {
      body.shelves = [];
      var boxes = $('shelves').querySelectorAll('input:checked');
      for (var i = 0; i < boxes.length; i++) body.shelves.push(boxes[i].value);
    }
    var withSleep = !$('sleepbox').hidden && $('usesleep').checked && $('sleep').value;
    if (withSleep) body.sleep = $('sleep').value;
    say($('apmsg'), '');
    say($('apsleep'), '');
    setWorking(true);
    req('POST', '/apply', JSON.stringify(body), function (st, d) {
      setWorking(false);
      if (st === 403) return askCode(true);
      if (st === 503) return say($('apmsg'), S.busy_other, true);
      if (st === 200 && d && d.ok) {
        say($('apmsg'), d.message || '');
        if (withSleep) say($('apsleep'), S.sleep_set);
        return;
      }
      say($('apmsg'), (d && d.error) || S.lost, true);
    });
  };

  // Previews from the docs site ------------------------------------------

  // <validate>
  // The manifest comes off the network: keep only known keys of the right
  // type and size, image paths only as plain names under showcase/. Own keys
  // only, so a "__proto__" key stays data. Returns null when nothing is left.
  function validManifest(m) {
    var PATH = /^showcase\/[a-z0-9-]+\.webp$/, SLUG = /^[a-z0-9-]+$/;
    var VARS = ['light', 'dark', 'grey'];
    function obj(o) { return o !== null && typeof o === 'object' && !Array.isArray(o); }
    function own(o, k) { return obj(o) && Object.prototype.hasOwnProperty.call(o, k) ? o[k] : undefined; }
    function str(s, max) { return typeof s === 'string' && s.length > 0 && s.length <= max; }
    function path(p) { return str(p, 100) && PATH.test(p) ? p : null; }
    function vars(o) {
      var out = {}, n = 0;
      for (var k = 0; k < VARS.length; k++) {
        var p = path(own(o, VARS[k]));
        if (p) { out[VARS[k]] = p; n++; }
      }
      return n ? out : null;
    }
    if (own(m, 'version') !== 1) return null;
    var src = own(m, 'packs'), lk = own(m, 'looks'), packs = [], looks = [], i;
    if (Array.isArray(src)) {
      for (i = 0; i < src.length && i < 40; i++) {
        var p = src[i], name = own(p, 'name'), slug = own(p, 'slug'), line = own(p, 'line');
        if (!str(name, 40) || !str(slug, 40) || !SLUG.test(slug)) continue;
        packs.push({ name: name, slug: slug, line: str(line, 160) ? line : '', chip: path(own(p, 'chip')),
          shots: vars(own(p, 'shots')), small: vars(own(p, 'small')) });
      }
    }
    if (Array.isArray(lk)) {
      for (i = 0; i < lk.length && i < 60; i++) if (path(lk[i])) looks.push(lk[i]);
    }
    return packs.length ? { packs: packs, looks: looks } : null;
  }
  // </validate>

  var BASE = '', MAN = null;
  try { BASE = JSON.parse($('c').textContent).base; } catch (e) {}
  if (typeof BASE !== 'string' || !/^https?:\/\/[A-Za-z0-9.-]+(:\d+)?\/([A-Za-z0-9._~-]+\/)*$/.test(BASE)) BASE = '';
  var REDUCED = !!(window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches);
  function asset(p) {
    return BASE + 'assets/' + p;
  }
  function firstOf(v) { return v && (v.light || v.dark || v.grey); }

  // Mini frames in two drifting rows; each row's list twice over, so the
  // loop (translateX -50%) has no seam.
  // About 2 MB of screens in the live list: the strip shows a few of them.
  var STRIP_MAX = 18;
  function buildStrip(m) {
    var packFrames = [], frames = [], k, i;
    for (k = 0; k < 3; k++) {
      for (i = 0; i < m.packs.length; i++) {
        var s = m.packs[i].small, v = s && s[['light', 'dark', 'grey'][k]];
        if (v) packFrames.push(v);
      }
    }
    for (i = 0; i < Math.max(packFrames.length, m.looks.length); i++) {
      if (packFrames[i]) frames.push(packFrames[i]);
      if (m.looks[i]) frames.push(m.looks[i]);
    }
    if (!frames.length) return;
    frames = frames.slice(0, STRIP_MAX);
    var rows = [$('r1'), $('r2')];
    for (var r = 0; r < 2; r++) {
      var row = rows[r], half = [];
      for (i = r; i < frames.length; i += 2) half.push(frames[i]);
      if (!half.length) half = frames.slice();
      while (half.length < 10) half = half.concat(half);
      row.style.animationDuration = (half.length * (r ? 5 : 4)) + 's';
      half = half.concat(half);
      for (i = 0; i < half.length; i++) mini(row, half[i]);
    }
    $('strip').hidden = false;
    $('hd').className = 'hd has';
  }
  function mini(row, p) {
    var d = add(row, 'div');
    d.className = 'mini';
    var im = add(d, 'img');
    im.alt = '';
    im.onerror = function () {
      if (d.parentNode) row.removeChild(d);
      if (!$('r1').firstChild && !$('r2').firstChild) { $('strip').hidden = true; $('hd').className = 'hd'; }
    };
    im.src = asset(p);
  }

  // Chips for every pack with a screenshot; a tap reveals its shot in the
  // frame with a circular wipe. A pack whose shot fails to load is dropped;
  // the section shows only once a shot has loaded.
  function buildShop(m) {
    var chips = $('chips'), big = $('bigbase'), wipe = $('wipe'), wimg = $('wipeimg'), seq = 0, n = 0, i;
    function show(c, now) {
      var my = ++seq, p = c.bsPack, u = asset(firstOf(p.shots)), pre = new Image();
      for (var k = chips.firstChild; k; k = k.nextSibling) {
        k.className = k === c ? 'chip on' : 'chip';
        k.setAttribute('aria-pressed', k === c ? 'true' : 'false');
      }
      pre.onload = function () {
        if (my !== seq) return;
        $('shopline').textContent = p.line;
        big.alt = p.name;
        $('shop').hidden = false;
        if (now || REDUCED) { big.src = u; return; }
        wimg.src = u;
        wipe.className = 'layer wipe';
        void wipe.offsetWidth;
        wipe.className = 'layer wipe go';
        setTimeout(function () {
          if (my !== seq) return;
          big.src = u;
          wipe.className = 'layer wipe';
        }, 950);
      };
      pre.onerror = function () {
        if (my !== seq) return;
        chips.removeChild(c);
        if (chips.firstChild) show(chips.firstChild, true);
        else $('shop').hidden = true;
      };
      pre.src = u;
    }
    for (i = 0; i < m.packs.length; i++) {
      var p = m.packs[i];
      if (!firstOf(p.shots)) continue;
      var c = add(chips, 'button');
      c.type = 'button';
      c.className = 'chip';
      c.bsPack = p;
      if (p.chip) {
        var ci = add(c, 'img');
        ci.alt = '';
        ci.loading = 'lazy';
        ci.onerror = function () { this.parentNode.removeChild(this); };
        ci.src = asset(p.chip);
      }
      add(c, 'span', p.name);
      c.onclick = function () { show(this, false); };
      n++;
    }
    if (!n) return;
    $('shopnote').textContent = S.shop_note;
    show(chips.firstChild, true);
  }

  // Once per page load; a failure leaves both hidden, and the install as it was.
  function loadPreviews() {
    if (!BASE || !window.fetch) return;
    fetch(BASE + 'assets/showcase/packs.json', { credentials: 'omit' }).then(function (r) {
      return r.ok ? r.text() : '';
    }).then(function (t) {
      if (!t || t.length > 65536) return;
      var m = validManifest(JSON.parse(t));
      if (!m) return;
      MAN = m;
      buildStrip(m);
      buildShop(m);
      for (var i = 0; i < THUMBS.length; i++) chipFor(THUMBS[i]);
    }).catch(function () {});
  }

  poll();
  loadPreviews();
})();
</script>
</body></html>
]==]

local function encode(t)
    if PackPage._encode then return PackPage._encode(t) end
    return require("rapidjson").encode(t)
end

-- html() -> the whole page, with the translated strings and the docs base in.
function PackPage.html()
    -- No "<" at all: neither "</script" nor "<!--" can reach the HTML parser.
    local json = encode(PackPage.STRINGS()):gsub("<", "\\u003c")
    local cfg = encode({ base = pageBase() }):gsub("<", "\\u003c")
    return PAGE_HEAD .. json .. PAGE_MID .. cfg .. PAGE_TAIL
end

return PackPage
