-- lib/bookshelf_guide.lua
-- The Bookshelf guide, offline: the docs site's own bundle (offline/guide.json
-- and offline/bookshelf-guide.zip, made by the site's hooks/offline.py),
-- downloaded only when the reader asks, kept in Bookshelf's cache folder and
-- shown by lib/bookshelf_guide_viewer.
--
-- guide.json at the site says which guide is there (an id, a hash of its
-- content), so "Check for a newer guide" costs one small request and the zip
-- is fetched only when the id differs. The new copy is unpacked beside the
-- old one and swapped in only once it reads back whole, so a failed update
-- leaves the guide that was there.

local _ = require("lib/bookshelf_i18n").gettext
local T = require("ffi/util").template

local M = {}

M.FORMAT = 1                -- the bundle format this viewer reads
M.MAX_ZIP = 64 * 1024 * 1024

function M.base()
    local ok, PackPage = pcall(require, "lib/bookshelf_pack_page")
    local b = ok and PackPage.docsBase and PackPage.docsBase() or nil
    return M._base or b or "https://andyhazz.github.io/bookshelf-docs/"
end

function M.dir() return require("lib/bookshelf_paths").cacheDir() .. "/guide" end

local function lfs() return require("libs/libkoreader-lfs") end

-- io.open, or a test's stand-in (a full disk, counted reads).
local function fopen(path, mode) return (M._fopen or io.open)(path, mode) end

local function readFile(path)
    local f = fopen(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function decode(s)
    if type(s) ~= "string" or s == "" then return nil end
    local ok, data = pcall(function() return require("json").decode(s) end)
    return ok and type(data) == "table" and data or nil
end

-- A guide.json read from disk, checked enough to show: our format, a home
-- page, the nav and the pages.
local function valid(g)
    return type(g) == "table" and g.format == M.FORMAT and type(g.home) == "string"
        and type(g.nav) == "table" and type(g.pages) == "table" and type(g.id) == "string"
end

-- installed() -> the guide on this device (guide.json, parsed), or nil.
-- The menu asks for it once per row and on every redraw: parsed once while
-- the file's time and size stay the same.
function M.installed()
    local path = M.dir() .. "/guide.json"
    local a = lfs().attributes(path)
    if type(a) ~= "table" then
        M._cache = nil
        return nil
    end
    local stamp = tostring(a.modification) .. ":" .. tostring(a.size)
    local c = M._cache
    if c and c.path == path and c.stamp == stamp then return c.guide end
    local g = decode(readFile(path))
    if not valid(g) then g = nil end
    M._cache = { path = path, stamp = stamp, guide = g }
    return g
end

local function rmrf(path)
    local L = lfs()
    local mode = L.attributes(path, "mode")
    if mode == "directory" then
        for name in L.dir(path) do
            if name ~= "." and name ~= ".." then rmrf(path .. "/" .. name) end
        end
        return lfs().rmdir(path)
    elseif mode then
        return os.remove(path)
    end
    return true
end
M._rmrf = rmrf

-- Relative paths stay relative: on Kobo the data folder is ".".
local function mkdirp(path)
    local L = lfs()
    if L.attributes(path, "mode") == "directory" then return true end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" then mkdirp(parent) end
    L.mkdir(path)
    return L.attributes(path, "mode") == "directory"
end

function M.remove()
    M._cache = nil
    rmrf(M.dir() .. ".new")
    return rmrf(M.dir())
end

-- remote() -> the site's guide.json, or nil, reason. One small request.
function M.remote()
    local head = require("lib/bookshelf_http").getJSON(M.base() .. "offline/guide.json",
        { accept = "application/json" })
    if type(head) ~= "table" or type(head.id) ~= "string" then return nil, "unreachable" end
    if head.format ~= M.FORMAT then return nil, "format" end
    if type(head.size) ~= "number" or head.size <= 0 or head.size > M.MAX_ZIP then return nil, "size" end
    return head
end

M.MAX_ENTRIES = 4000
M.MAX_UNPACKED = 128 * 1024 * 1024

-- A bundle name this guide unpacks: guide.json, style.css, or a plain name
-- under pages/ or img/. Nothing else in a zip is written anywhere.
function M.safeName(p)
    if type(p) ~= "string" or #p > 200 or not p:match("^[%w%-_./]+$") then return false end
    if p:find("%.%.") or p:find("//") or p:find("^/") or p:find("/$") then return false end
    return p == "guide.json" or p == "style.css" or p:find("^pages/[%w%-_]") ~= nil
        or p:find("^img/[%w%-_]") ~= nil
end

-- The zip's files into `dest`, through the theme pack installer's reader:
-- entry bytes in chunks into files opened here at checked names, so the
-- archive's own metadata (links, modes) never reaches the disk.
local function unpack(zip_path, dest)
    local f = io.open(zip_path, "rb")
    local head = f and f:read(4)
    if f then f:close() end
    if head ~= "PK\3\4" then return false, "open" end
    local open = M._open or function(p) return require("lib/bookshelf_pack_zip").ZipReader.open(p) end
    local reader = open(zip_path)
    if not reader then return false, "open" end
    local n, total, err = 0, 0, nil
    local next_entry = reader:iterate()
    while true do
        local e = next_entry()
        if not e then break end
        n = n + 1
        if n > M.MAX_ENTRIES then err = "incomplete"; break end
        if e.mode == "file" and not e.link and M.safeName(e.path) then
            local target = dest .. "/" .. e.path
            mkdirp(target:match("^(.*)/[^/]+$"))
            local out = fopen(target, "wb")
            if not out then err = "write"; break end
            while true do
                local chunk = reader:read(64 * 1024)
                if chunk == nil then err = "incomplete"; break end
                if chunk == "" then break end
                total = total + #chunk
                if total > M.MAX_UNPACKED then err = "size"; break end
                -- A full disk writes short: the old guide stays.
                if not out:write(chunk) then err = "write"; break end
            end
            if not out:close() and not err then err = "write" end
            if err then break end
        end
    end
    if not err and reader.err then err = "incomplete" end
    reader:close()
    if err then return false, err end
    return true
end

-- install(head) -> true | false, reason. Downloads the zip `head` names,
-- unpacks it beside the current guide and swaps it in. Blocks for the
-- download: the caller shows a message first.
local function installNow(head)
    local dir = M.dir()
    local parent = dir:match("^(.*)/[^/]+$")
    if not mkdirp(parent) then return false, "folder" end
    local zip = parent .. "/guide-download.zip"
    local zip_name = type(head.zip) == "string" and head.zip:match("^[%w._-]+$") or "bookshelf-guide.zip"
    local ok, reason = require("lib/bookshelf_http").downloadFile(M.base() .. "offline/" .. zip_name, zip)
    if not ok then return false, reason end
    local size = lfs().attributes(zip, "size")
    if size ~= head.size then
        os.remove(zip)
        return false, "size"
    end
    local new = dir .. ".new"
    rmrf(new)
    mkdirp(new)
    local done, err = unpack(zip, new)
    os.remove(zip)
    local g = done and decode(readFile(new .. "/guide.json"))
    if not (done and valid(g) and lfs().attributes(new .. "/pages/" .. g.home, "mode") == "file") then
        rmrf(new)
        return false, err or "incomplete"
    end
    rmrf(dir .. ".old")
    if lfs().attributes(dir, "mode") then os.rename(dir, dir .. ".old") end
    if not os.rename(new, dir) then
        if lfs().attributes(dir .. ".old", "mode") then os.rename(dir .. ".old", dir) end
        rmrf(new)
        return false, "swap"
    end
    rmrf(dir .. ".old")
    M._cache = nil
    return true
end

-- An error on the way is a failed download, not a crash (issue 661): it runs
-- from a timer, where an error ends KOReader.
function M.install(head)
    local ok, done, reason = pcall(installNow, head)
    if ok then return done, reason end
    pcall(function() require("logger").warn("[bookshelf] guide download:", done) end)
    pcall(function()
        os.remove(M.dir():match("^(.*)/[^/]+$") .. "/guide-download.zip")
        rmrf(M.dir() .. ".new")
    end)
    return false, (tostring(done):gsub("^[^\n]-%.lua:%d+: ", ""):match("^[^\n]*"))
end

-- A guide's date as "15 Dec 2026", from its ISO date.
function M.dateText(g)
    if type(g) ~= "table" or type(g.date) ~= "string" then return nil end
    -- Not "a and s:match()": an and-chain keeps only match's first capture.
    local y, m, d = g.date:match("^(%d%d%d%d)-(%d%d)-(%d%d)")
    if not y then return nil end
    local months = { _("Jan"), _("Feb"), _("Mar"), _("Apr"), _("May"), _("Jun"),
                     _("Jul"), _("Aug"), _("Sep"), _("Oct"), _("Nov"), _("Dec") }
    return string.format("%d %s %s", tonumber(d), months[tonumber(m)] or m, y)
end

-- A no-break space: "12" and "MB" stay on one line in a message.
function M.sizeText(bytes)
    return string.format("%.0f\u{00A0}MB", math.max(1, (tonumber(bytes) or 0) / (1024 * 1024)))
end

-- The docs site is in English only: said before a download when KOReader is
-- set to another language, so nobody fetches it expecting their own.
function M._langNote()
    local ok, I = pcall(require, "lib/bookshelf_i18n")
    local lang = ok and type(I) == "table" and type(I.getLang) == "function" and I.getLang() or nil
    if type(lang) ~= "string" or lang == "" or lang:match("^en") then return nil end
    return _("The guide is in English.")
end

-- Why a download failed, for the message.
local function reasonText(reason)
    if reason == "timeout" then return _("the connection timed out") end
    if reason == "size" or reason == "incomplete" or reason == "open" then return _("the download was incomplete") end
    if reason == "format" then return _("this version of Bookshelf can't read it; update Bookshelf first") end
    if reason == "unreachable" or reason == "connection" then return _("the guide's website couldn't be reached") end
    if reason == "write" or reason == "folder" or reason == "rename" or reason == "swap" then return _("it couldn't be saved on this device") end
    return tostring(reason or "?")
end
M._reasonText = reasonText

local function UI() return require("ui/uimanager") end
local function info(text, timeout)
    local InfoMessage = require("ui/widget/infomessage")
    local m = InfoMessage:new{ text = text, timeout = timeout }
    UI():show(m)
    return m
end

-- The download itself, behind a message the screen shows first.
local function fetch(head, done)
    local msg = info(T(_("Downloading the guide (%1)\xE2\x80\xA6"), M.sizeText(head.size)))
    UI():forceRePaint()
    UI():scheduleIn(0.1, function()
        local ok, reason = M.install(head)
        UI():close(msg)
        if not ok then
            return info(T(_("Couldn't download the guide: %1."), reasonText(reason)))
        end
        if done then done() end
    end)
end

-- update(on_ready): asks the site which guide it has; offers it when it is
-- not the one on this device. Online only when called.
function M.update(on_ready)
    -- Wi-Fi on first if it is off (KOReader asks); never a silent connection.
    require("lib/bookshelf_cover_fetch").runWhenOnline(function() M._check(on_ready) end)
end

function M._check(on_ready)
    local msg = info(_("Checking for the guide\xE2\x80\xA6"))
    UI():forceRePaint()
    UI():scheduleIn(0.1, function()
        local head, reason = M.remote()
        UI():close(msg)
        if not head then
            return info(T(_("Couldn't check for the guide: %1."), reasonText(reason)))
        end
        local have = M.installed()
        if have and have.id == head.id then
            return info(T(_("The guide on this device is the latest (%1)."), M.dateText(have) or have.id), 4)
        end
        local ConfirmBox = require("ui/widget/confirmbox")
        local text = have
            and T(_("A newer guide is available (%1, %2). Download it?"), M.dateText(head) or head.id, M.sizeText(head.size))
            or T(_("Download the Bookshelf guide to read it on this device without a connection? It is %1."), M.sizeText(head.size))
        local note = M._langNote()
        if note then text = text .. "\n\n" .. note end
        UI():show(ConfirmBox:new{
            text = text,
            ok_text = _("Download"),
            ok_callback = function() fetch(head, on_ready) end,
        })
    end)
end

-- menuItems() -> Online tools > Bookshelf guide.
function M.menuItems()
    local function open()
        require("lib/bookshelf_guide_viewer").show()
    end
    local function readyThenOffer()
        local ConfirmBox = require("ui/widget/confirmbox")
        UI():show(ConfirmBox:new{
            text = _("The guide is on this device now. Read it?"),
            ok_text = _("Read"),
            ok_callback = open,
        })
    end
    return {
        {
            text_func = function()
                local g = M.installed()
                local d = g and M.dateText(g)
                return d and T(_("Read the guide (%1)"), d) or _("Read the guide")
            end,
            enabled_func = function() return M.installed() ~= nil end,
            help_text = _("The Bookshelf guide, from its website, on this device: no connection needed once it is downloaded."),
            callback = function(touchmenu_instance)
                if touchmenu_instance then UI():close(touchmenu_instance) end
                UI():nextTick(open)
            end,
        },
        {
            text_func = function()
                return M.installed() and _("Check for a newer guide") or _("Download the guide")
            end,
            help_text = _("Asks the guide's website which version it has, and downloads it when it is newer than the one here. Videos are left out; their steps are written out instead."),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                M.update(function()
                    if touchmenu_instance and touchmenu_instance.updateItems then touchmenu_instance:updateItems() end
                    readyThenOffer()
                end)
            end,
        },
        {
            text = _("Delete the guide"),
            enabled_func = function() return M.installed() ~= nil end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local ConfirmBox = require("ui/widget/confirmbox")
                UI():show(ConfirmBox:new{
                    text = _("Delete the guide from this device? You can download it again later."),
                    ok_text = _("Delete"),
                    ok_callback = function()
                        M.remove()
                        if touchmenu_instance and touchmenu_instance.updateItems then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
    }
end

return M
