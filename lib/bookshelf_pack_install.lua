-- The install session: a device screen that serves a small web page on the
-- local network, so a theme pack zip bought on a phone or computer can be
-- uploaded, unpacked into the ornaments folder and applied from there.
--
-- It owns one session at a time: the web server (bookshelf_web_server), the
-- pairing code, the Kindle firewall hole, the work folder and the device
-- panel. Every way out (the panel closing by Back or a tap outside, Stop,
-- ten minutes idle, five wrong codes, a server error, suspend) goes through
-- stopSession(), which runs once however many of them fire together. A tap
-- outside is ignored while an upload is receiving or unpacking (Back and
-- Stop still end it). The unpack runs in small steps from a timer
-- (PackZip.installSteps), so the panel and its Stop answer throughout; a
-- stop mid-unpack cancels it cleanly.
--
-- Routes:
--   GET  /        the page (no code needed)
--   GET  /status  the status JSON below
--   PUT  /upload  the zip as the raw body (Content-Length, at most 300 MB).
--                 Optional X-File-Name: the file's name, for display only
--                 (send it encodeURIComponent'ed). Answers 202 at once with
--                 { state = "unpacking" }; the install runs a moment later,
--                 so the device panel shows "Unpacking" first. Poll /status
--                 until state is "done" or "error". 409 while unpacking, 507
--                 (with { error }) when free space is short. Browsers send
--                 the body without waiting for an early answer, so a 507 or
--                 413 often reads as a dropped connection: the page checks
--                 max and free from /status before it sends.
--   POST /apply   { pack, mode, shelves, sleep } as JSON (at most 16 KB).
--                 200 { ok = true, message } or 400/422 { ok = false, error };
--                 409 while an upload is receiving or unpacking.
--
-- Status JSON (GET /status):
--   {
--     state    = "waiting" | "receiving" | "unpacking" | "done" | "error",
--     received = bytes of the current or last upload received,
--     total    = that upload's Content-Length (0 before any),
--     max      = the largest upload taken, in bytes (MAX_UPLOAD),
--     free     = free bytes where the upload is kept, or null when unknown
--                (an upload needs SPACE_FACTOR times its size free),
--     file     = the X-File-Name of the current or last upload, or absent,
--     result   = absent until an install finished, else {
--         installed     = [names],   -- packs installed by that upload
--         replaced      = [names],   -- of those, the ones that replaced a copy
--         bad           = [{ name, reason }],   -- packs not installed
--         sleep         = [file names],         -- sleep screens installed
--         sleep_bad     = [{ name, reason }],
--         skipped       = [{ name, reason }],   -- top-level items not used
--         skipped_files = n,                     -- disallowed files in packs
--     },
--     error    = a message for the reader when state is "error", else absent,
--     shelves  = [{ id, label }],   -- the shelf menu's shelves, for "Default for"
--     packs    = [names],           -- every pack installed this session
--     sleep    = [file names],      -- every sleep screen installed this session
--   }
-- Lists are always JSON arrays, even when empty.
--
-- apply modes: "none" (just install), "default" (the default theme),
-- "shelves" (each listed shelf's own theme), "default_clear" (the default,
-- and every shelf's own theme cleared). pack must be one installed this
-- session; sleep, when given, a sleep screen installed this session.

local _ = require("lib/bookshelf_i18n").gettext

local PackInstall = {}

PackInstall.PORTS = { 8765, 8766, 8767, 8768, 8769 }
PackInstall.IDLE = 600
PackInstall.MAX_UPLOAD = 300 * 1024 * 1024
PackInstall.MAX_APPLY = 16 * 1024
PackInstall.SPACE_FACTOR = 2.2
PackInstall.PAINT_EVERY = 1   -- seconds between status repaints while receiving or unpacking
PackInstall.STEP_DELAY = 0.01 -- seconds between unpack steps: input is handled in between
PackInstall.SLOW_STEP = 0.5   -- an unpack step longer than this is logged, with its phase

-- Seams for tests.
PackInstall._now = nil      -- clock in seconds
PackInstall._wall = nil     -- fine clock in seconds, for timing steps
PackInstall._execute = nil  -- os.execute
PackInstall._random = nil   -- fn(n) -> n random bytes
PackInstall._df = nil       -- fn(dir) -> total, free bytes
PackInstall._rebuild = nil  -- rebuilds the shelf on screen
PackInstall._rename = nil   -- os.rename
PackInstall._remove = nil   -- os.remove
PackInstall._fs = nil       -- lfs-like: attributes, mkdir, dir, rmdir
PackInstall._socket = nil   -- LuaSocket
PackInstall._painted = nil  -- fn(text): told of each status repaint

local session = nil

local function logWarn(...)
    local ok, logger = pcall(require, "logger")
    if ok and type(logger) == "table" and logger.warn then logger.warn("Bookshelf packs:", ...) end
end

local function T(...) return require("ffi/util").template(...) end
local function UI() return require("ui/uimanager") end
local function now() return (PackInstall._now or os.time)() end
local function wall()
    if not PackInstall._wall then
        local ok, socket = pcall(require, "socket")
        PackInstall._wall = (ok and type(socket) == "table" and socket.gettime) or os.time
    end
    return PackInstall._wall()
end
local function execute(c) return (PackInstall._execute or os.execute)(c) end
local function fsys() return PackInstall._fs or require("libs/libkoreader-lfs") end
local function removeFile(p) return (PackInstall._remove or os.remove)(p) end
local function rename(a, b) return (PackInstall._rename or os.rename)(a, b) end
local function json() return require("rapidjson") end

-- KOReader's data folder as an absolute path: getDataDir() is "." on Kindle
-- and Kobo, and a sleep screen setting must name the file wherever
-- KOReader runs from (the reader's own read /mnt/us/koreader/...).
local function fullDataDir()
    local DataStorage = require("datastorage")
    if DataStorage.getFullDataDir then return DataStorage:getFullDataDir() end
    return DataStorage:getDataDir()
end

local function showInfo(text)
    local InfoMessage = require("ui/widget/infomessage")
    UI():show(InfoMessage:new{ text = text })
end

function PackInstall.available()
    for _i, m in ipairs({ "socket", "ffi/archiver", "rapidjson" }) do
        local ok, mod = pcall(require, m)
        if not ok or mod == nil then return false end
    end
    return true
end

-- localIp() -> the address this device uses on its network, or nil. Naming a
-- UDP peer picks the outgoing interface; no packet is sent.
function PackInstall.localIp()
    local ok, ip = pcall(function()
        local socket = PackInstall._socket or require("socket")
        local udp = socket.udp()
        if not udp then return nil end
        local good = udp:setpeername("192.0.2.1", 9)
        local addr = good and udp:getsockname()
        udp:close()
        return addr
    end)
    if ok and type(ip) == "string" and ip ~= "" and ip ~= "0.0.0.0" then return ip end
    return nil
end

local function randomBytes(n)
    if PackInstall._random then return PackInstall._random(n) end
    local f = io.open("/dev/urandom", "rb")
    if not f then return nil end
    local s = f:read(n)
    f:close()
    return s
end

-- newCode() -> "NNNN" from /dev/urandom (never math.random), or nil.
-- Values from 60000 up are drawn again, so every code is equally likely.
function PackInstall.newCode()
    for _try = 1, 10 do
        local s = randomBytes(2)
        if type(s) ~= "string" or #s < 2 then return nil end
        local n = s:byte(1) * 256 + s:byte(2)
        if n < 60000 then return string.format("%04d", n % 10000) end
    end
    return nil
end

-- The work folder ------------------------------------------------------------

local function workDir() return require("lib/bookshelf_paths").cacheDir() .. "/upload" end

local function mkdirp(p)
    local fs = fsys()
    if fs.attributes(p, "mode") == "directory" then return true end
    local parent = p:match("^(.*)/[^/]+$")
    if parent and parent ~= "" then mkdirp(parent) end
    pcall(fs.mkdir, p)
    return fs.attributes(p, "mode") == "directory"
end

local function removeTree(p)
    local fs = fsys()
    local attr = fs.symlinkattributes or fs.attributes
    local mode = attr(p, "mode")
    if mode == nil then return end
    if mode == "directory" then
        local names = {}
        for n in fs.dir(p) do
            if n ~= "." and n ~= ".." then names[#names + 1] = n end
        end
        for _i, n in ipairs(names) do removeTree(p .. "/" .. n) end
        fs.rmdir(p)
    else
        removeFile(p)
    end
end

-- Only the upload's own leftovers. old/ and old_sleep/ hold copies of packs a
-- failed swap could not put back, so they are never removed here, and nor is
-- the work folder as a whole.
local function cleanWork(work)
    removeFile(work .. "/upload.part")
    removeFile(work .. "/upload.zip")
    pcall(removeTree, work .. "/staging")
    pcall(removeTree, work .. "/sleep")
end

-- The Kindle firewall, exactly as KOReader's HTTP Inspector opens it.
local function firewall(op, port)
    execute(string.format("%s %s %s",
        "iptables " .. op .. " INPUT -p tcp --dport", port,
        "-m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT"))
    execute(string.format("%s %s %s",
        "iptables " .. op .. " OUTPUT -p tcp --sport", port,
        "-m conntrack --ctstate ESTABLISHED -j ACCEPT"))
end

local function isKindle()
    local Device = require("device")
    return Device.isKindle and Device:isKindle() and true or false
end

-- JSON helpers -----------------------------------------------------------------

local function arr(t)
    local rj = json()
    if rj.array then return rj.array(t) end
    return setmetatable(t, { __jsontype = "array" })
end

local function copyList(l)
    local out = {}
    for _i, v in ipairs(l or {}) do out[#out + 1] = v end
    return arr(out)
end

local function pairsList(m)
    local names = {}
    for k in pairs(m or {}) do names[#names + 1] = k end
    table.sort(names)
    local out = {}
    for _i, k in ipairs(names) do out[#out + 1] = { name = k, reason = m[k] } end
    return arr(out)
end

local function jsonResult(r)
    if type(r) ~= "table" then return nil end
    return {
        installed = copyList(r.installed), replaced = copyList(r.replaced),
        bad = pairsList(r.bad), sleep = copyList(r.sleep),
        sleep_bad = pairsList(r.sleep_bad), skipped = pairsList(r.skipped),
        skipped_files = r.skipped_files or 0,
    }
end

local function jsonReply(status, v)
    return status, "application/json; charset=utf-8", json().encode(v)
end

-- Status -------------------------------------------------------------------------

local function shelves()
    local out = {}
    local ok, TabModel = pcall(require, "lib/bookshelf_tab_model")
    if ok and TabModel then
        for _i, tab in ipairs(TabModel.getActive() or {}) do
            out[#out + 1] = { id = tab.id, label = tab.label or tab.id }
        end
    end
    return arr(out)
end

-- freeBytes(dir) -> free bytes there, or nil when df cannot tell.
local function freeBytes(dir)
    local df = PackInstall._df or function(d) return require("ffi/util").df(d) end
    local ok, _total, free = pcall(df, dir)
    if ok and type(free) == "number" and free == free and free >= 0 then return free end
    return nil
end

local function jsonNull()
    local ok, rj = pcall(json)
    return ok and type(rj) == "table" and rj.null or nil
end

function PackInstall.status()
    local s = session
    if not s then return { state = "waiting", received = 0, total = 0,
        max = PackInstall.MAX_UPLOAD, free = jsonNull(),
        shelves = arr({}), packs = arr({}), sleep = arr({}) } end
    local free = freeBytes(s.work)
    if free == nil then free = jsonNull() end
    return {
        state = s.state, received = s.received, total = s.total, file = s.file,
        max = PackInstall.MAX_UPLOAD, free = free,
        result = jsonResult(s.result), error = s.error, shelves = shelves(),
        packs = copyList(s.packs), sleep = copyList(s.sleep),
    }
end

-- One decimal under 10 MB, as the page shows it: never "0 MB of 0 MB".
local function mb(n)
    local v = (n or 0) / (1024 * 1024)
    if v < 10 then return string.format("%.1f", v) end
    return string.format("%.0f", v)
end

local function statusText(s)
    if s.state == "receiving" then
        return T(_("Receiving %1 MB of %2 MB"), mb(s.received), mb(s.total))
    elseif s.state == "unpacking" then
        if s.unpack_phase == "check" and (s.check_total or 0) > 0 then
            return T(_("Checking packs %1 of %2"), s.check_done or 0, s.check_total)
        end
        if (s.unpack_total or 0) > 0 then
            return T(_("Unpacking %1 of %2 files"), s.unpack_done or 0, s.unpack_total)
        end
        return _("Unpacking\xE2\x80\xA6")
    elseif s.state == "done" then
        local N_ = require("lib/bookshelf_plural").ngettext
        local r = s.result or {}
        local np, ns = #(r.installed or {}), #(r.sleep or {})
        if np == 0 and ns == 0 then return _("Nothing in that zip could be installed.") end
        if ns == 0 then return T(N_("Installed %1 pack", "Installed %1 packs", np), np) end
        if np == 0 then return T(N_("Installed %1 sleep screen", "Installed %1 sleep screens", ns), ns) end
        return T(_("Installed %1 and %2"),
            T(N_("%1 theme pack", "%1 theme packs", np), np), T(N_("%1 sleep screen", "%1 sleep screens", ns), ns))
    elseif s.state == "error" then
        return s.error or _("Couldn't install that zip.")
    end
    return _("Waiting for a zip\xE2\x80\xA6")
end

-- Repaints the panel's status line when its text changed.
-- While receiving the count changes every MB, while unpacking every file:
-- on e-ink each repaint costs a refresh and slows the work, so the line is
-- painted at most once a PAINT_EVERY whoever asks. A change of state (to
-- unpacking, done, error, waiting) is painted at once.
local function updatePanel(s)
    if not s.status_widget then return end
    local text = statusText(s)
    if text == s.status_shown then return end
    local t = now()
    if (s.state == "receiving" or s.state == "unpacking") and s.painted_state == s.state
            and s.painted_at and t - s.painted_at < PackInstall.PAINT_EVERY then
        return
    end
    s.status_shown, s.painted_state, s.painted_at = text, s.state, t
    if PackInstall._painted then PackInstall._painted(text) end
    pcall(function()
        local panel = s.panel
        local frame = panel and panel.frame
        local old = frame and frame.dimen and frame.dimen:copy()
        local old_h = s.status_widget:getSize().h
        s.status_widget:setText(text)
        if not panel then return end
        if s.status_widget:getSize().h == old_h then
            -- Same size: the panel alone, a ui refresh of its frame.
            UI():setDirty(panel, function() return "ui", frame and frame.dimen end)
        else
            -- A line more or less moves the frame: what was under the old
            -- frame is painted again too.
            if panel.column and panel.column.resetLayout then panel.column:resetLayout() end
            UI():setDirty("all", function()
                local now_d = frame and frame.dimen
                if old and now_d then return "ui", old:combine(now_d) end
                return "ui", now_d or old
            end)
        end
    end)
end

-- Stop -----------------------------------------------------------------------------

local function stopSession(reason)
    local s = session
    if not s then return end
    session = nil
    local ui = UI()
    if s.tick_cb then ui:unschedule(s.tick_cb) end
    if s.install_cb then ui:unschedule(s.install_cb) end
    -- An unpack under way stops between two steps: the reader closed,
    -- staging cleared, packs already swapped in kept whole.
    if s.job and not s.job.finished then
        local ok, err = pcall(s.job.cancel)
        if not ok then logWarn("cancel failed:", err) end
    end
    if s.server then pcall(s.server.stop, s.server) end
    if s.kindle and s.port then pcall(firewall, "-D", s.port) end
    pcall(cleanWork, s.work)
    if s.standby then pcall(ui.allowStandby, ui) end
    if s.panel and not s.panel_closed then
        s.panel_closed = true
        pcall(ui.close, ui, s.panel)
    end
    if reason then showInfo(reason) end
    if s.after then
        local ok, err = pcall(s.after)
        if not ok then logWarn("after hook failed:", err) end
    end
end

function PackInstall.stop() stopSession() end

-- raise(): the running session's panel back on top. UIManager has no call
-- for it: the panel is taken out of the window stack as it is (no close,
-- so the session goes on) and shown again.
function PackInstall.raise()
    local s = session
    if not s or not s.panel or s.panel_closed then return end
    pcall(function()
        local ui = UI()
        local stack = ui._window_stack
        if type(stack) == "table" then
            for i = #stack, 1, -1 do
                if stack[i].widget == s.panel then table.remove(stack, i) end
            end
        end
        ui:show(s.panel)
        ui:setDirty("all", "ui")
    end)
end

-- Upload and install ---------------------------------------------------------------

local function displayName(v)
    if type(v) ~= "string" then return nil end
    v = v:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    v = v:gsub("%c", "")
    if #v > 80 then
        v = v:sub(1, 80):gsub("[\128-\191]+$", ""):gsub("[\192-\255]$", "")
    end
    return v ~= "" and v or nil
end

-- What a result put in place, added to the session's lists for /apply.
local function listInstalled(s, res)
    for _i, name in ipairs(res.installed or {}) do
        if not s.packs_set[name] then
            s.packs_set[name] = true
            s.packs[#s.packs + 1] = name
        end
    end
    for _i, name in ipairs(res.sleep or {}) do
        if not s.sleep_set[name] then
            s.sleep_set[name] = true
            s.sleep[#s.sleep + 1] = name
        end
    end
end

local function finishInstall(s, ok, res, why)
    local partial = s.job and s.job.partial
    s.install_cb, s.job = nil, nil
    removeFile(s.work .. "/upload.zip")
    s.last = now()
    if not ok then
        logWarn("install failed:", res)
        s.state, s.error = "error", _("Unpacking failed.")
        -- Packs swapped in before the failure are whole: listed, so they can
        -- still be applied.
        if type(partial) == "table" then
            s.result = partial
            listInstalled(s, partial)
        end
    elseif not res then
        s.state, s.error = "error", _("This zip can't be installed:") .. " " .. tostring(why)
    else
        s.state, s.result = "done", res
        listInstalled(s, res)
    end
    updatePanel(s)
end

-- One step of the unpack, then the next from a timer, so taps (Stop, Back)
-- and the server's tick are handled between files.
local function installStep(s)
    s.install_cb = nil
    if session ~= s or not s.job then return end
    local job = s.job
    local t0 = wall()
    local ok, finished, res, why = pcall(job.step)
    local dt = wall() - t0
    if dt > PackInstall.SLOW_STEP then
        logWarn(string.format("slow unpack step: %s, file %d of %d, check %d of %d, %d ms",
            tostring(job.phase), job.done or 0, job.total or 0,
            job.checked or 0, job.check_total or 0, math.floor(dt * 1000)))
    end
    if session ~= s then return end
    if not ok then return finishInstall(s, false, finished) end
    if finished then return finishInstall(s, true, res, why) end
    s.unpack_phase = job.phase
    s.unpack_done, s.unpack_total = job.done, job.total
    s.check_done, s.check_total = job.checked, job.check_total
    s.last = now()
    updatePanel(s)
    s.install_cb = function() installStep(s) end
    UI():scheduleIn(PackInstall.STEP_DELAY, s.install_cb)
end

local function runInstall(s)
    s.install_cb = nil
    if session ~= s then return end
    local ok, job = pcall(require("lib/bookshelf_pack_zip").installSteps, s.work .. "/upload.zip", {
        packs_dir = require("lib/bookshelf_ornaments").dir(),
        sleep_dir = fullDataDir() .. "/screensavers",
        work_dir = s.work,
    })
    if not ok then return finishInstall(s, false, job) end
    s.job = job
    installStep(s)
end

local function uploadAccept(s, req)
    if s.state == "unpacking" then
        return jsonReply(409, { error = _("Still unpacking the last zip. Try again in a moment.") })
    end
    local free = freeBytes(s.work)
    if free and free < req.length * PackInstall.SPACE_FACTOR then
        -- On the panel too: the browser may only see a dropped connection.
        s.state = "error"
        s.error = T(_("Not enough free space on the device. This zip needs about %1 MB free."),
            mb(req.length * PackInstall.SPACE_FACTOR))
        updatePanel(s)
        return jsonReply(507, { error = s.error })
    end
    s.state, s.received, s.total = "receiving", 0, req.length
    s.result, s.error = nil, nil
    -- The last upload's unpack counts must never show for this one.
    s.unpack_phase, s.unpack_done, s.unpack_total, s.check_done, s.check_total = nil, 0, 0, 0, 0
    s.file = displayName(req.headers and req.headers["x-file-name"])
    updatePanel(s)
    return nil
end

local function uploadHandler(s, req)
    s.received = req.length
    local zip = s.work .. "/upload.zip"
    removeFile(zip)
    local t0 = wall()
    local moved = req.body_file and rename(req.body_file, zip)
    if wall() - t0 > PackInstall.SLOW_STEP then
        logWarn(string.format("slow rename of the upload: %d ms", math.floor((wall() - t0) * 1000)))
    end
    if not moved then
        if req.body_file then removeFile(req.body_file) end
        s.state, s.error = "error", _("Couldn't save the upload.")
        updatePanel(s)
        return jsonReply(500, { state = s.state, error = s.error })
    end
    s.state = "unpacking"
    updatePanel(s)
    -- After the answer has gone out and the panel has repainted; from there
    -- the unpack runs in steps (installStep).
    s.install_cb = function() runInstall(s) end
    UI():scheduleIn(0.1, s.install_cb)
    return jsonReply(202, { state = s.state })
end

-- Apply ------------------------------------------------------------------------------

local MODES = { none = true, default = true, shelves = true, default_clear = true }

local function rebuildShelf()
    if PackInstall._rebuild then return PackInstall._rebuild() end
    -- The same path the Theme menu takes after a Default theme choice
    -- (bookshelf_theme_menu openLibrary: opts.apply = S:_markDirty()): the
    -- shelf rebuilt, whose _syncShelfTheme picks up the new look.
    local ok, UIManager = pcall(require, "ui/uimanager")
    local stack = ok and UIManager and UIManager._window_stack
    for i = #(stack or {}), 1, -1 do
        local w = stack[i].widget
        if type(w) == "table" and w.name == "bookshelf" then
            local Settings = require("lib/bookshelf_settings")
            Settings._markDirty({ _bw = w })
            return
        end
    end
end

function PackInstall.apply(body)
    local s = session
    if not s then return nil, _("The install session has ended.") end
    if type(body) ~= "table" then return nil, _("Nothing to apply.") end
    local mode = body.mode == nil and "none" or body.mode
    if not MODES[mode] then return nil, _("Unknown choice.") end
    local pack = body.pack
    if pack ~= nil and (type(pack) ~= "string" or not s.packs_set[pack]) then
        return nil, _("That theme pack wasn't installed in this session.")
    end
    if mode ~= "none" and pack == nil then return nil, _("Choose a theme pack first.") end
    local TabModel = require("lib/bookshelf_tab_model")
    local ids = {}
    if mode == "shelves" then
        if type(body.shelves) ~= "table" or #body.shelves == 0 then
            return nil, _("Choose at least one shelf.")
        end
        for _i, id in ipairs(body.shelves) do
            if type(id) ~= "string" or not TabModel.getById(id) then
                return nil, _("One of those shelves no longer exists.")
            end
            ids[id] = true
        end
    end
    local sleep = body.sleep
    if sleep ~= nil and (type(sleep) ~= "string" or not s.sleep_set[sleep]) then
        return nil, _("That sleep screen wasn't installed in this session.")
    end

    local TP = require("lib/bookshelf_theme_pack")
    local function saveTabs(tabs)
        -- As the Theme menu's setShelfTheme: deferred while the Theme
        -- library holds the settings writes.
        local Orn = package.loaded["lib/bookshelf_ornaments"]
        if type(Orn) == "table" and Orn._defer and TabModel.saveDeferred then
            TabModel.saveDeferred(tabs)
        else
            TabModel.save(tabs)
        end
    end
    if mode == "default" or mode == "default_clear" then TP.setLibraryTheme(pack) end
    if mode == "shelves" or mode == "default_clear" then
        local tabs = TabModel.load()
        local changed = false
        for _i, tab in ipairs(tabs or {}) do
            if mode == "shelves" and ids[tab.id] then
                tab.theme, changed = pack, true
            elseif mode == "default_clear" and tab.theme ~= nil then
                tab.theme, changed = nil, true
            end
        end
        if changed then saveTabs(tabs) end
    end
    if sleep then
        local path = fullDataDir() .. "/screensavers/" .. sleep
        G_reader_settings:saveSetting("screensaver_type", "document_cover")
        G_reader_settings:saveSetting("screensaver_document_cover", path)
        G_reader_settings:saveSetting("screensaver_img_background", "none")
        G_reader_settings:flush()
    end
    pcall(function() require("lib/bookshelf_settings_store").flush() end)
    if mode ~= "none" then
        local ok, err = pcall(rebuildShelf)
        if not ok then logWarn("rebuild failed:", err) end
    end
    s.last = now()
    local msgs = {}
    if mode == "default" or mode == "default_clear" then
        msgs[#msgs + 1] = T(_("%1 is now the default theme."), pack)
    elseif mode == "shelves" then
        msgs[#msgs + 1] = T(_("%1 is now the theme of the chosen shelves."), pack)
    end
    -- A sleep screen's note (what changed and where to undo it) is the
    -- page's own line, shown after any message here.
    if #msgs == 0 and not sleep then msgs[1] = _("Nothing was changed.") end
    return true, table.concat(msgs, " ")
end

-- The page ---------------------------------------------------------------------------

local FALLBACK_PAGE = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>Bookshelf</title></head>"
    .. "<body><p>Bookshelf</p></body></html>"

local function pageHtml()
    local ok, PackPage = pcall(require, "lib/bookshelf_pack_page")
    if ok and type(PackPage) == "table" and PackPage.html then
        local ok2, html = pcall(PackPage.html)
        if ok2 and type(html) == "string" then return html end
    end
    return FALLBACK_PAGE
end

-- The page's own policy: the generic server's plus the docs origin, which
-- only the phone's browser fetches from (previews). Nothing else opens up.
local function pageCsp()
    local ok, PackPage = pcall(require, "lib/bookshelf_pack_page")
    if ok and type(PackPage) == "table" and PackPage.csp then
        local ok2, csp = pcall(PackPage.csp)
        if ok2 and type(csp) == "string" then return csp end
    end
    return nil
end

local function routes(s)
    return {
        ["GET /"] = { needs_code = false, handler = function()
            return 200, "text/html; charset=utf-8", pageHtml()
        end },
        ["GET /favicon.svg"] = { needs_code = false, handler = function()
            return 200, "image/svg+xml", require("lib/bookshelf_pack_page").FAVICON
        end },
        ["GET /status"] = { needs_code = true, handler = function()
            return jsonReply(200, PackInstall.status())
        end },
        ["PUT /upload"] = {
            needs_code = true, to_file = true, max_body = PackInstall.MAX_UPLOAD,
            accept = function(req) return uploadAccept(s, req) end,
            handler = function(req) return uploadHandler(s, req) end,
        },
        ["POST /apply"] = {
            needs_code = true, max_body = PackInstall.MAX_APPLY,
            handler = function(req)
                -- An upload under way may replace the very packs named.
                if s.state == "receiving" or s.state == "unpacking" then
                    return jsonReply(409, { ok = false,
                        error = _("Wait until the upload has finished, then apply.") })
                end
                local ok, body = pcall(json().decode, req.body or "")
                if not ok or type(body) ~= "table" then
                    return jsonReply(400, { ok = false, error = _("That request couldn't be read.") })
                end
                local done, msg = PackInstall.apply(body)
                if not done then return jsonReply(422, { ok = false, error = msg }) end
                return jsonReply(200, { ok = true, message = msg })
            end,
        },
    }
end

-- The device panel ---------------------------------------------------------------------

local function showPanel(s)
    local LinkPanel = require("lib/bookshelf_link_panel")
    local url = "http://" .. s.ip .. ":" .. s.port
    local panel = LinkPanel.show{
        build = function(content_w)
            local BFont         = require("lib/bookshelf_fonts")
            local TextBoxWidget = require("ui/widget/textboxwidget")
            local VerticalSpan  = require("ui/widget/verticalspan")
            local Space         = require("lib/bookshelf_space")
            local tface, tbold = BFont:getFace("cfont", 22, { bold = true })
            local face, bold = BFont:getFace("cfont", 16)
            local function box(text, f, b, align)
                return TextBoxWidget:new{ text = text, face = f, bold = b,
                    width = content_w, alignment = align or "center" }
            end
            local out = {
                box(_("Install from phone or computer"), tface, tbold),
                VerticalSpan:new{ width = Space.padding.large },
                box(_("On a phone or computer on the same Wi-Fi, open:"), face, bold),
                VerticalSpan:new{ width = Space.padding.default },
                box(url, face, true),
                VerticalSpan:new{ width = Space.padding.default },
            }
            local qr = LinkPanel.qr(url .. "/#" .. s.code, math.min(content_w, LinkPanel.qrSide()))
            if qr then
                out[#out + 1] = qr
                out[#out + 1] = VerticalSpan:new{ width = Space.padding.default }
            end
            out[#out + 1] = box(T(_("Code: %1"), s.code), face, true)
            out[#out + 1] = VerticalSpan:new{ width = Space.padding.large }
            s.status_shown = statusText(s)
            s.status_widget = box(s.status_shown, face, bold)
            out[#out + 1] = s.status_widget
            out[#out + 1] = VerticalSpan:new{ width = Space.padding.large }
            -- Bookshelf's own small rounded button, as the Theme library's
            -- Add theme pack and Reset (a stock Button is square and heavier).
            out[#out + 1] = require("lib/bookshelf_popup_kit").headerButton{
                text = _("Stop"), font_size = 16,
                on_tap = function() PackInstall.stop() end,
            }
            return out
        end,
        -- A tap outside is a slip while an upload is under way: ignored then.
        hold = function()
            return session == s and (s.state == "receiving" or s.state == "unpacking")
        end,
        -- Back, a tap outside, or Stop: the session ends with the panel.
        on_close = function()
            if session == s then
                s.panel_closed = true
                stopSession()
            end
        end,
    }
    -- The panel hears Suspend (and power off) as every shown widget does:
    -- the session never outlives it, so this is the one place it is heard.
    -- Returns nothing, so the event still reaches everything else.
    local function onSleep()
        if session == s then stopSession() end
    end
    panel.onSuspend, panel.onPowerOff, panel.onReboot = onSleep, onSleep, onSleep
    return panel
end

-- One tick a second: progress on the panel, a dropped upload back to
-- waiting, and the idle timeout. A body streaming counts as activity (the
-- server only reports activity per request).
local function tick(s)
    if session ~= s then return end
    local got, total = s.server:progress()
    local t = now()
    -- Any body streaming is activity, but only the upload's (state set by
    -- its accept hook) is progress: a POST /apply body must not overwrite
    -- the counts or the last result's state.
    if got then s.last = t end
    if s.state == "receiving" then
        if got then
            s.received, s.total = got, total
        else
            -- The client went away mid-body; the server already dropped the part.
            s.state = "waiting"
        end
    end
    if s.state == "unpacking" then s.last = t end
    if t - s.last >= PackInstall.IDLE then
        return stopSession(_("Stopped after 10 minutes without use."))
    end
    updatePanel(s)
    UI():scheduleIn(1, s.tick_cb)
end

local function begin(before, after)
    if session then return end
    local ip = PackInstall.localIp()
    if not ip then
        return showInfo(_("Couldn't find this device's network address."))
    end
    local code = PackInstall.newCode()
    if not code then
        return showInfo(_("Couldn't make a pairing code on this device."))
    end
    local work = workDir()
    cleanWork(work)
    if not mkdirp(work) then
        return showInfo(_("Couldn't make a folder for the upload."))
    end

    local s = {
        ip = ip, code = code, work = work, state = "waiting", received = 0, total = 0,
        packs = {}, packs_set = {}, sleep = {}, sleep_set = {}, last = now(),
    }
    local WebServer = require("lib/bookshelf_web_server")
    for _i, port in ipairs(PackInstall.PORTS) do
        local server = WebServer.new({
            port = port,
            code = code,
            body_dir = work,
            host_ok = function(host) return host == ip .. ":" .. port end,
            routes = routes(s),
            csp = pageCsp(),
            on_activity = function() s.last = now() end,
            on_lockout = function()
                if session == s then stopSession(_("Stopped after 5 wrong codes.")) end
            end,
            on_error = function(err)
                logWarn("server error:", err)
                if session == s then stopSession(_("Stopped: the web server failed.")) end
            end,
        })
        if server:start() then
            s.server, s.port = server, port
            break
        end
    end
    if not s.server then
        return showInfo(T(_("Couldn't start: ports %1 to %2 are all in use."),
            PackInstall.PORTS[1], PackInstall.PORTS[#PackInstall.PORTS]))
    end
    -- Only now, past the Wi-Fi prompt and with a server running: what the
    -- caller closes (the Theme library) stays if the session never starts.
    if before then
        local ok, err = pcall(before)
        if not ok then logWarn("before hook failed:", err) end
    end
    s.after = after
    session = s
    local ui = UI()
    -- The ticker first: from here on, whatever fails, stopSession can undo
    -- it all and the idle timeout still runs.
    s.tick_cb = function() tick(s) end
    ui:scheduleIn(1, s.tick_cb)
    local ok, err = pcall(function()
        s.kindle = isKindle()
        if s.kindle then
            -- A crash may have left the rule behind: cleared first, failures
            -- ignored. Stop always runs -D on a Kindle, even if -A failed
            -- partway: deleting a rule that isn't there is harmless.
            firewall("-D", s.port)
            firewall("-A", s.port)
        end
        ui:preventStandby()
        s.standby = true   -- allowStandby only balances a preventStandby that ran
        s.panel = showPanel(s)
    end)
    if not ok then
        logWarn("start failed:", err)
        if session == s then stopSession(_("Couldn't start the install screen.")) end
    end
end

-- start(before, after): from a tap only. With a session running, its panel
-- is brought to the front instead (raise). KOReader's usual Wi-Fi prompt runs
-- first when the network is off; the local network is enough, not the
-- internet.
-- before (optional): runs once connected, as the session starts, e.g. the
-- Theme library closing itself, so the reader comes back to a library
-- opened fresh, listing the new packs.
-- after (optional): runs as the session ends, however it ends (in pcall),
-- e.g. the shelf editor reading back a theme /apply set on its shelf.
function PackInstall.start(before, after)
    -- A session already running: its panel may have ended up under another
    -- window, so it is brought back to the front. The new hooks are not
    -- taken; the running session keeps its own.
    if session then return PackInstall.raise() end
    local NetworkMgr = require("ui/network/manager")
    NetworkMgr:runWhenConnected(function() begin(before, after) end)
end

return PackInstall
