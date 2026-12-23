-- Unit test for the install session (lib/bookshelf_pack_install.lua): the
-- routes, apply, the Kindle firewall, and that every way out stops the same.
-- The web server, zip installer, theme and tab models, UIManager and the
-- device are stubs; nothing touches the network or the disk.
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t, eq = helpers.runner(), helpers.eq

package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end,
    ngettext = function(s, p, n) return n == 1 and s or p end }
package.loaded["lib/bookshelf_plural"] = { ngettext = function(s, p, n) return n == 1 and s or p end }
package.loaded["ffi/util"] = {
    template = function(s, ...)
        local a = { ... }
        return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
    end,
}

-- World state, reset per test ---------------------------------------------
local W
package.loaded["logger"] = { warn = function(...) if W then W.warns[#W.warns + 1] = table.concat({ ... }, " ") end end, info = function() end, dbg = function() end, err = function() end }

local UI = {}
function UI:scheduleIn(delay, fn) W.tasks[#W.tasks + 1] = { delay = delay, fn = fn } end
function UI:nextTick(fn) W.tasks[#W.tasks + 1] = { delay = 0, fn = fn } end
function UI:unschedule(fn)
    for i = #W.tasks, 1, -1 do if W.tasks[i].fn == fn then table.remove(W.tasks, i) end end
end
function UI:preventStandby() W.prevent = W.prevent + 1 end
function UI:allowStandby() W.allow = W.allow + 1 end
function UI:show(w) W.shown[#W.shown + 1] = w end
function UI:close(w)
    if w.closed then return end
    w.closed = true
    if w.o and w.o.on_close then w.o.on_close() end
end
function UI:setDirty() end
package.loaded["ui/uimanager"] = UI

package.loaded["device"] = { isKindle = function() return W.kindle end }
package.loaded["ui/network/manager"] = { runWhenConnected = function(_self, fn) fn() end }
package.loaded["ui/widget/infomessage"] = { new = function(_s, o) return { info = o.text } end }
package.loaded["lib/bookshelf_paths"] = { cacheDir = function() return "/c" end }
package.loaded["lib/bookshelf_ornaments"] = { dir = function() return "/d/ornaments" end }
package.loaded["datastorage"] = { getDataDir = function() return "." end,
    getFullDataDir = function() return "/d" end }
package.loaded["lib/bookshelf_settings_store"] = { flush = function() W.store_flush = W.store_flush + 1 end }
-- Widgets just enough for the panel's build to run.
local function widget(o) o = o or {}; o.getSize = function() return { w = 10, h = 10 } end; return o end
package.loaded["lib/bookshelf_fonts"] = { getFace = function() return "face", false end }
package.loaded["lib/bookshelf_space"] = { padding = { default = 1, large = 2 } }
package.loaded["ui/widget/textboxwidget"] = { new = function(_s, o)
    local w = widget(o)
    w.setText = function(self, text) self.text = text end
    return w
end }
package.loaded["ui/widget/verticalspan"] = { new = function(_s, o) return widget(o) end }
package.loaded["ui/widget/button"] = { new = function(_s, o) return widget(o) end }
package.loaded["lib/bookshelf_popup_kit"] = { headerButton = function(o)
    local w = widget(o)
    w.kit = "headerButton"
    return w
end }
package.loaded["lib/bookshelf_link_panel"] = {
    show = function(o)
        local d = { o = o, built = o.build(300) }
        W.panel = d
        return d
    end,
    qr = function() return nil end,
    qrSide = function() return 100 end,
}
package.loaded["rapidjson"] = {
    encode = function(v) W.encoded = v; return "<json>" end,
    decode = function(s) return W.decoded end,
    array = function(v) return v end,
}

local Server = {}
Server.__index = Server
function Server:start()
    if W.busy[self.opts.port] then return nil, "address already in use" end
    W.server = self
    return true
end
function Server:stop() self.stops = (self.stops or 0) + 1 end
function Server:progress() return W.progress_got, W.progress_total end
package.loaded["lib/bookshelf_web_server"] = {
    new = function(opts) return setmetatable({ opts = opts }, Server) end,
}

-- installSteps: a job of W.install_steps steps (1 by default) before it
-- finishes with W.install_result, W.install_reason.
package.loaded["lib/bookshelf_pack_zip"] = {
    installSteps = function(zip, opts)
        W.install_args = { zip = zip, opts = opts }
        local job = { done = 0, total = W.install_steps or 1, finished = false }
        function job.step()
            W.steps = W.steps + 1
            if W.step_hook then W.step_hook(job) end
            if W.step_error then
                job.partial = W.partial
                error(W.step_error)
            end
            if job.done < job.total then job.done = job.done + 1; return false end
            job.finished = true
            return true, W.install_result, W.install_reason
        end
        function job.cancel()
            W.cancels = W.cancels + 1
            job.finished = true
            return true, nil, "Cancelled"
        end
        W.job = job
        return job
    end,
}
package.loaded["lib/bookshelf_theme_pack"] = {
    setLibraryTheme = function(p) W.library = p end,
}
local TabModel = {}
function TabModel.load() return W.tabs end
function TabModel.getById(id)
    for _i, tab in ipairs(W.tabs) do if tab.id == id then return tab end end
end
function TabModel.getActive()
    local out = {}
    for _i, tab in ipairs(W.tabs) do if not tab.parent then out[#out + 1] = tab end end
    return out
end
function TabModel.save(tabs) W.tab_saves = W.tab_saves + 1; W.tabs = tabs end
package.loaded["lib/bookshelf_tab_model"] = TabModel

local PI = dofile("lib/bookshelf_pack_install.lua")

local function reset(opts)
    opts = opts or {}
    -- A session a failed test left running ends with the old world.
    if W then pcall(PI.stop) end
    W = {
        tasks = {}, prevent = 0, allow = 0, shown = {}, kindle = opts.kindle,
        busy = opts.busy or {}, cmds = {}, removed = {}, rmdirs = {}, renames = {},
        store_flush = 0, tab_saves = 0, settings = {}, gflush = 0, rebuilds = 0,
        steps = 0, cancels = 0, warns = {},
        tabs = {
            { id = "home", label = "Home" },
            { id = "manga", label = "Manga", theme = "Old" },
            { id = "sub", label = "Sub", parent = "manga", theme = "Other" },
        },
        install_result = { installed = { "Autumn" }, replaced = {}, bad = {}, sleep = { "Autumn screensaver.png" },
            sleep_bad = {}, skipped = {}, skipped_files = 0 },
    }
    W.clock = 1000
    PI._now = function() return W.clock end
    PI._execute = function(cmd) W.cmds[#W.cmds + 1] = cmd; return 0 end
    PI._random = function(n) return W.random or "\0\42" end
    PI._df = function() return 1e12, W.free or 1e12 end
    PI._rebuild = function() W.rebuilds = W.rebuilds + 1 end
    W.painted = {}
    PI._painted = function(text) W.painted[#W.painted + 1] = text end
    PI._rename = function(a, b) W.renames[#W.renames + 1] = { a, b }; return true end
    PI._remove = function(p) W.removed[#W.removed + 1] = p; return true end
    PI._fs = {
        attributes = function(p, what)
            if p:match("/staging$") or p:match("/sleep$") or p == "/c/upload" or p == "/c" then
                return what == "mode" and "directory" or {}
            end
            return nil
        end,
        mkdir = function() return true end,
        dir = function() return function() return nil end, {} end,
        rmdir = function(p) W.rmdirs[#W.rmdirs + 1] = p; return true end,
    }
    PI.localIp = function() if W.no_ip then return nil end return "192.168.1.23" end
    _G.G_reader_settings = {
        saveSetting = function(_s, k, v) W.settings[k] = v end,
        flush = function() W.gflush = W.gflush + 1 end,
    }
end

local function started(opts)
    reset(opts)
    PI.start()
    assert(W.server, "no server started")
    return W.server
end

local function runTasks()
    local tasks = W.tasks
    W.tasks = {}
    for _i, task in ipairs(tasks) do task.fn() end
end

-- Uploads a zip through the routes and lets the scheduled install run.
local function upload(srv)
    local r = srv.opts.routes["PUT /upload"]
    assert(r.accept({ length = 1000, headers = { ["x-file-name"] = "Autumn.zip" } }) == nil)
    local status = r.handler({ length = 1000, headers = {}, body_file = "/c/upload/upload.part" })
    eq(status, 202, "the upload is not answered with 202")
    runTasks()
    for _i = 1, 50 do
        if not (W.job and not W.job.finished) then break end
        runTasks()
    end
end

local function contains(list, v)
    for _i, x in ipairs(list) do if x == v then return true end end
    return false
end

local IN = "iptables -A INPUT -p tcp --dport %d -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT"
local OUT = "iptables -A OUTPUT -p tcp --sport %d -m conntrack --ctstate ESTABLISHED -j ACCEPT"
local function cmd(fmt, port, op) return (fmt:format(port):gsub("%-A", op)) end

t.test("start opens the Kindle firewall after clearing a stale rule", function()
    local srv = started({ kindle = true, busy = { [8765] = true } })
    eq(srv.opts.port, 8766, "the first free port was not chosen")
    eq(W.cmds, {
        cmd(IN, 8766, "-D"), cmd(OUT, 8766, "-D"),
        cmd(IN, 8766, "-A"), cmd(OUT, 8766, "-A"),
    })
    eq(W.prevent, 1, "standby is not held off")
    assert(W.panel, "no device screen")
end)

t.test("not a Kindle: no iptables", function()
    started()
    eq(#W.cmds, 0)
    PI.stop()
    eq(#W.cmds, 0)
end)

t.test("no address, no server", function()
    reset({})
    W.no_ip = true
    PI.start()
    eq(W.server, nil)
    assert(W.shown[1] and W.shown[1].info:find("network address", 1, true), "no message")
end)

t.test("host_ok takes only IP:PORT exactly", function()
    local srv = started()
    local ok = srv.opts.host_ok
    eq(ok("192.168.1.23:8765"), true)
    eq(ok("192.168.1.23"), false)
    eq(ok("evil.example:8765"), false)
    eq(ok("192.168.1.23:8765, 192.168.1.23:8765"), false)
    PI.stop()
end)

t.test("start clears only the upload's own leftovers", function()
    started()
    for _i, p in ipairs({ "/c/upload/upload.part", "/c/upload/upload.zip" }) do
        assert(contains(W.removed, p), p .. " was not removed")
    end
    for _i, p in ipairs({ "/c/upload/staging", "/c/upload/sleep" }) do
        assert(contains(W.rmdirs, p), p .. " was not removed")
    end
    for _i, list in ipairs({ W.removed, W.rmdirs }) do
        for _j, p in ipairs(list) do
            assert(not p:find("/old"), "a kept copy was removed: " .. p)
            assert(p ~= "/c/upload", "the whole work dir was removed")
        end
    end
    eq(W.server.opts.body_dir, "/c/upload")
    PI.stop()
end)

local exits = {
    { "panel close", function() UI:close(W.panel) end },
    { "Stop", function() PI.stop() end },
    { "idle timeout", function()
        W.clock = W.clock + 601
        runTasks()
    end },
    { "lockout", function() W.server.opts.on_lockout() end },
    { "suspend", function() W.panel:onSuspend() end },
    { "server error", function() W.server.opts.on_error("boom") end },
}

t.test("every way out runs the same stop", function()
    for _i, exit in ipairs(exits) do
        for _j, second in ipairs({ false, true }) do
            local srv = started({ kindle = true })
            W.cmds, W.removed, W.rmdirs = {}, {}, {}
            exit[2]()
            if second then
                -- Two exits together: the panel closes as the lockout fires.
                W.server.opts.on_lockout()
                UI:close(W.panel)
                PI.stop()
            end
            local name = exit[1] .. (second and " + others" or "")
            eq(srv.stops, 1, name .. ": server:stop")
            eq(W.cmds, { cmd(IN, 8765, "-D"), cmd(OUT, 8765, "-D") }, name .. ": firewall")
            assert(contains(W.removed, "/c/upload/upload.part"), name .. ": part file")
            assert(contains(W.removed, "/c/upload/upload.zip"), name .. ": zip")
            assert(contains(W.rmdirs, "/c/upload/staging"), name .. ": staging")
            assert(contains(W.rmdirs, "/c/upload/sleep"), name .. ": sleep staging")
            eq(W.allow, 1, name .. ": allowStandby")
            eq(W.panel.closed, true, name .. ": the panel is still open")
            eq(#W.tasks, 0, name .. ": a timer is still scheduled")
        end
    end
end)

t.test("the stop reason is shown for lockout and idle", function()
    started()
    W.server.opts.on_lockout()
    assert(W.shown[#W.shown].info:find("5 wrong codes", 1, true), "no lockout reason")
    started()
    W.clock = W.clock + 601
    runTasks()
    assert(W.shown[#W.shown].info:find("10 minutes", 1, true), "no idle reason")
end)

t.test("a streaming body keeps the session alive", function()
    started()
    W.server.opts.routes["PUT /upload"].accept({ length = 100, headers = {} })
    for _i = 1, 20 do
        W.clock = W.clock + 60
        W.progress_got, W.progress_total = 10, 100
        runTasks()
    end
    eq(W.server.stops, nil, "stopped while a body was streaming")
    eq(PI.status().state, "receiving")
    W.progress_got, W.progress_total = nil, nil
    runTasks()
    eq(PI.status().state, "waiting", "a dropped upload did not go back to waiting")
    PI.stop()
end)

t.test("while receiving, the status repaints at most once a second; state changes at once", function()
    local srv = started()
    local r = srv.opts.routes["PUT /upload"]
    W.painted = {}
    r.accept({ length = 100 * 1024 * 1024, headers = {} })
    eq(#W.painted, 1, "the change to receiving was not painted at once")
    -- Ten ticks within the same second, each with another MB in.
    for i = 1, 10 do
        W.progress_got, W.progress_total = i * 1024 * 1024, 100 * 1024 * 1024
        W.clock = W.clock + 0.09
        runTasks()
    end
    eq(#W.painted, 1, "repainted within the second")
    W.clock = W.clock + 0.2
    runTasks()
    eq(#W.painted, 2, "not repainted after a second")
    eq(W.painted[2], "Receiving 10 MB of 100 MB")
    W.progress_got = 300 * 1024
    W.clock = W.clock + 1.5
    runTasks()
    eq(W.painted[3], "Receiving 0.3 MB of 100 MB", "a small count reads 0 MB")
    -- The body completes: unpacking is painted at once, inside the second.
    W.progress_got, W.progress_total = nil, nil
    W.clock = W.clock + 0.1
    r.handler({ length = 100 * 1024 * 1024, headers = {}, body_file = "/c/upload/upload.part" })
    eq(W.painted[#W.painted], "Unpacking\xE2\x80\xA6", "unpacking was not painted at once")
    runTasks()
    runTasks()
    eq(W.painted[#W.painted], "Installed 1 theme pack and 1 sleep screen", "done was not painted at once")
    PI.stop()
end)

t.test("an /apply body is not upload progress", function()
    local srv = started()
    upload(srv)
    eq(PI.status().state, "done")
    W.progress_got, W.progress_total = 0, 40
    runTasks()
    W.progress_got, W.progress_total = nil, nil
    runTasks()
    local st = PI.status()
    eq(st.state, "done", "an /apply body changed the state")
    eq(st.total, 1000, "an /apply body overwrote the counts")
    eq(st.received, 1000)
    PI.stop()
end)

t.test("a failure while starting leaves nothing behind", function()
    local LP = package.loaded["lib/bookshelf_link_panel"]
    local real_show = LP.show
    LP.show = function() error("panel broke") end
    reset({ kindle = true })
    PI.start()
    LP.show = real_show
    local srv = W.server
    assert(srv, "no server started")
    eq(srv.stops, 1, "the server is still listening")
    eq(W.cmds, {
        cmd(IN, 8765, "-D"), cmd(OUT, 8765, "-D"),
        cmd(IN, 8765, "-A"), cmd(OUT, 8765, "-A"),
        cmd(IN, 8765, "-D"), cmd(OUT, 8765, "-D"),
    }, "the firewall was left open")
    eq(W.prevent, 1)
    eq(W.allow, 1, "standby is unbalanced")
    eq(#W.tasks, 0, "a timer is still scheduled")
    assert(W.shown[#W.shown].info:find("Couldn't start the install screen", 1, true), "no message")
    -- A later start works.
    W.server = nil
    PI.start()
    assert(W.server and W.server ~= srv, "a later start did nothing")
    assert(W.panel, "no panel on the later start")
    PI.stop()
    eq(W.allow, 2)
end)

t.test("standby is released only if it was held", function()
    reset()
    local real = UI.preventStandby
    UI.preventStandby = function() error("no standby control") end
    PI.start()
    UI.preventStandby = real
    eq(W.server.stops, 1)
    eq(W.allow, 0, "allowStandby without a preventStandby")
end)

t.test("upload: renamed to upload.zip, installed after the answer, then deleted", function()
    local srv = started()
    local r = srv.opts.routes["PUT /upload"]
    eq(r.max_body, 300 * 1024 * 1024)
    eq(r.to_file, true)
    assert(r.accept({ length = 1000, headers = {} }) == nil)
    local status, ctype = r.handler({ length = 1000, headers = {}, body_file = "/c/upload/upload.part" })
    eq(status, 202)
    assert(ctype:find("json"), "not JSON")
    eq(W.renames[1], { "/c/upload/upload.part", "/c/upload/upload.zip" })
    eq(PI.status().state, "unpacking")
    eq(W.install_args, nil, "installed before the answer went out")
    W.removed = {}
    runTasks()
    runTasks()
    eq(W.install_args.zip, "/c/upload/upload.zip")
    eq(W.install_args.opts.work_dir, "/c/upload")
    eq(W.install_args.opts.packs_dir, "/d/ornaments")
    eq(W.install_args.opts.sleep_dir, "/d/screensavers")
    assert(contains(W.removed, "/c/upload/upload.zip"), "the zip was kept")
    local st = PI.status()
    eq(st.state, "done")
    eq(st.packs, { "Autumn" })
    eq(st.sleep, { "Autumn screensaver.png" })
    eq(st.result.installed, { "Autumn" })
    eq(st.shelves, { { id = "home", label = "Home" }, { id = "manga", label = "Manga" } })
    PI.stop()
end)

t.test("a zip that fails the checks reports why", function()
    local srv = started()
    W.install_result, W.install_reason = nil, "Not a zip file"
    upload(srv)
    local st = PI.status()
    eq(st.state, "error")
    assert(st.error:find("This zip can't be installed:", 1, true), "no prefix")
    assert(st.error:find("Not a zip file", 1, true), "no detail")
    PI.stop()
end)

t.test("a second upload while unpacking is refused", function()
    local srv = started()
    local r = srv.opts.routes["PUT /upload"]
    r.accept({ length = 10, headers = {} })
    r.handler({ length = 10, headers = {}, body_file = "/c/upload/upload.part" })
    eq((r.accept({ length = 10, headers = {} })), 409)
    PI.stop()
end)

t.test("/status serves the JSON shape", function()
    local srv = started()
    local status, ctype = srv.opts.routes["GET /status"].handler({ headers = {} })
    eq(status, 200)
    assert(ctype:find("application/json", 1, true))
    eq(W.encoded.state, "waiting")
    eq(W.encoded.received, 0)
    eq(W.encoded.total, 0)
    eq(W.encoded.max, 300 * 1024 * 1024)
    eq(W.encoded.free, 1e12)
    eq(type(W.encoded.shelves), "table")
    eq(type(W.encoded.packs), "table")
    eq(type(W.encoded.sleep), "table")
    PI.stop()
end)

t.test("apply default", function()
    local srv = started()
    upload(srv)
    local ok, msg = PI.apply({ pack = "Autumn", mode = "default" })
    assert(ok, msg)
    eq(W.library, "Autumn")
    eq(W.rebuilds, 1, "the shelf was not rebuilt")
    PI.stop()
end)

t.test("apply to selected shelves", function()
    local srv = started()
    upload(srv)
    local ok, msg = PI.apply({ pack = "Autumn", mode = "shelves", shelves = { "home" } })
    assert(ok, msg)
    eq(W.tabs[1].theme, "Autumn")
    eq(W.tabs[2].theme, "Old", "a shelf not chosen changed")
    eq(W.library, nil)
    eq(W.tab_saves, 1)
    local ok2, why = PI.apply({ pack = "Autumn", mode = "shelves", shelves = { "home", "nope" } })
    eq(ok2, nil, "an unknown shelf was accepted")
    assert(type(why) == "string")
    eq(W.tab_saves, 1, "saved despite an unknown shelf")
    PI.stop()
end)

t.test("apply default and clear", function()
    local srv = started()
    upload(srv)
    local ok, msg = PI.apply({ pack = "Autumn", mode = "default_clear" })
    assert(ok, msg)
    eq(W.library, "Autumn")
    for _i, tab in ipairs(W.tabs) do eq(tab.theme, nil, tab.id .. " kept its theme") end
    eq(W.tab_saves, 1)
    PI.stop()
end)

t.test("apply refuses a pack not installed this session", function()
    local srv = started()
    upload(srv)
    local ok = PI.apply({ pack = "Macabre", mode = "default" })
    eq(ok, nil)
    eq(W.library, nil)
    eq(PI.apply({ pack = "Autumn", mode = "sideways" }), nil, "an unknown mode was accepted")
    PI.stop()
end)

t.test("apply sleep sets the three KOReader settings and flushes", function()
    local srv = started()
    upload(srv)
    local ok, msg = PI.apply({ mode = "none", sleep = "Autumn screensaver.png" })
    assert(ok, msg)
    eq(W.settings.screensaver_type, "document_cover")
    eq(W.settings.screensaver_document_cover, "/d/screensavers/Autumn screensaver.png")
    eq(W.settings.screensaver_img_background, "none")
    eq(W.gflush, 1)
    eq(W.library, nil)
    PI.stop()
end)

t.test("apply refuses a sleep screen not installed this session", function()
    local srv = started()
    upload(srv)
    eq(PI.apply({ mode = "none", sleep = "Other.png" }), nil)
    eq(PI.apply({ mode = "none", sleep = "../../etc/passwd" }), nil)
    eq(W.settings.screensaver_type, nil)
    eq(W.gflush, 0)
    PI.stop()
end)

t.test("POST /apply decodes the body and answers JSON", function()
    local srv = started()
    upload(srv)
    local r = srv.opts.routes["POST /apply"]
    eq(r.max_body, 16 * 1024)
    W.decoded = { pack = "Autumn", mode = "default" }
    local status = r.handler({ body = "{}", headers = {} })
    eq(status, 200)
    eq(W.library, "Autumn")
    W.decoded = nil
    eq((r.handler({ body = "junk", headers = {} })), 400)
    W.decoded = { pack = "Nope", mode = "default" }
    eq((r.handler({ body = "{}", headers = {} })), 422)
    PI.stop()
end)

t.test("routes: / needs no code, the rest do", function()
    local srv = started()
    local routes = srv.opts.routes
    eq(not routes["GET /"].needs_code, true)
    eq(not routes["GET /favicon.svg"].needs_code, true)
    local fs, fct, fbody = routes["GET /favicon.svg"].handler({ headers = {} })
    eq(fs, 200)
    eq(fct, "image/svg+xml")
    eq(fbody, require("lib/bookshelf_pack_page").FAVICON)
    for _i, k in ipairs({ "GET /status", "PUT /upload", "POST /apply" }) do
        assert(routes[k], k .. " missing")
        eq(routes[k].needs_code, true, k .. " is served without the code")
    end
    local status, ctype, body = routes["GET /"].handler({ headers = {} })
    eq(status, 200)
    assert(ctype:find("text/html", 1, true))
    assert(type(body) == "string" and #body > 0)
    eq(srv.opts.code, "0042")
    PI.stop()
end)

t.test("upload is refused without free space", function()
    local srv = started()
    local r = srv.opts.routes["PUT /upload"]
    W.free = 2199
    W.painted = {}
    local status, ctype, body = r.accept({ length = 1000, headers = {} })
    eq(status, 507)
    assert(ctype:find("json"), "not JSON")
    assert(type(W.encoded.error) == "string", "no message for the page")
    -- The panel says so too: the browser may see only a dropped connection.
    local st = PI.status()
    eq(st.state, "error")
    eq(st.error, W.encoded.error)
    assert(W.painted[#W.painted]:find("Not enough free space", 1, true), "not on the panel")
    W.free = 2200
    eq(r.accept({ length = 1000, headers = {} }), nil, "refused with enough space")
    PI.stop()
end)

t.test("newCode is four digits from the random seam", function()
    reset()
    W.random = "\0\7"
    eq(PI.newCode(), "0007")
    W.random = "\39\15"   -- 9999
    eq(PI.newCode(), "9999")
    W.random = "\39\16"   -- 10000
    eq(PI.newCode(), "0000")
end)

t.test("the Add theme pack panel offers the button only when available", function()
    local saved_tp = package.loaded["lib/bookshelf_theme_pack"]
    local saved_pi = package.loaded["lib/bookshelf_pack_install"]
    local saved_lp = package.loaded["lib/bookshelf_link_panel"]
    package.loaded["lib/bookshelf_theme_pack"] = nil
    local TP = dofile("lib/bookshelf_theme_pack.lua")
    local panel, starts = nil, 0
    package.loaded["lib/bookshelf_link_panel"] = { showShop = function(o) panel = o end }
    local befores = 0
    local function before() befores = befores + 1 end
    for _i, avail in ipairs({ true, false }) do
        package.loaded["lib/bookshelf_pack_install"] = {
            available = function() return avail end,
            start = function(b, a) starts = starts + 1; if b then b() end; W.after_passed = a end,
        }
        panel = nil
        local function after() end
        W = W or {}
        TP.showAddThemeInfo({ before_install = before, after_install = after })
        assert(panel, "no panel")
        if avail then
            assert(panel.extra, "no button when available")
            eq(panel.extra.text, "Install from phone or computer")
            panel.extra.callback()
            eq(starts, 1)
            eq(befores, 1, "the Theme library's close was not passed on")
            assert(W.after_passed == after, "after_install was not passed on")
        else
            eq(panel.extra, nil, "a button while not available")
        end
    end
    package.loaded["lib/bookshelf_theme_pack"] = saved_tp
    package.loaded["lib/bookshelf_pack_install"] = saved_pi
    package.loaded["lib/bookshelf_link_panel"] = saved_lp
end)

t.test("the server is built with the page's CSP naming the docs origin", function()
    local srv = started()
    local csp = srv.opts.csp
    assert(type(csp) == "string", "no csp passed to the server")
    assert(csp:find("img-src 'self' https://andyhazz.github.io;", 1, true), csp)
    assert(csp:find("connect-src 'self' https://andyhazz.github.io", 1, true), csp)
end)

t.test("before runs once connected, with the server up, not before the Wi-Fi prompt", function()
    reset()
    local NM = package.loaded["ui/network/manager"]
    local saved = NM.runWhenConnected
    local pending
    NM.runWhenConnected = function(_self, fn) pending = fn end
    local order = {}
    PI.start(function() order[#order + 1] = "before"; assert(W.server, "before ran before the server") end)
    eq(order, {}, "before ran while the Wi-Fi prompt was up")
    NM.runWhenConnected = saved
    pending()
    eq(order, { "before" })
    assert(W.panel, "no panel")
    PI.stop()
    -- A session that cannot start leaves what before would close alone.
    reset()
    W.no_ip = true
    PI.start(function() order[#order + 1] = "again" end)
    eq(order, { "before" })
end)

t.test("after runs as the session ends, however, once; an error in it is contained", function()
    reset()
    local n = 0
    PI.start(nil, function() n = n + 1 end)
    eq(n, 0)
    PI.stop()
    eq(n, 1)
    PI.stop()
    eq(n, 1, "ran twice")
    reset()
    PI.start(nil, function() error("boom") end)
    PI.stop()   -- must not raise
    reset()
    local m = 0
    PI.start(nil, function() m = m + 1 end)
    W.panel.o.on_close()
    eq(m, 1, "not run when the panel closed")
end)

t.test("the unpack runs in steps from a timer, with progress on the panel", function()
    local srv = started()
    W.install_steps = 4
    local r = srv.opts.routes["PUT /upload"]
    r.accept({ length = 10, headers = {} })
    r.handler({ length = 10, headers = {}, body_file = "/c/upload/upload.part" })
    runTasks()   -- runInstall: the job made, one step
    eq(W.steps, 1, "more than one step per turn")
    local again
    for _i, task in ipairs(W.tasks) do
        if task.delay < 1 then again = task end
    end
    assert(again, "the next step was not scheduled")
    assert(again.delay > 0, "the next step must leave the UI a turn (positive delay)")
    eq(PI.status().state, "unpacking")
    W.job.done = 2
    W.clock = W.clock + 2
    runTasks()
    -- The tick or the step paints, whichever runs first in the second.
    assert(W.painted[#W.painted]:match("^Unpacking [123] of 4 files$"), W.painted[#W.painted])
    -- Within the same second: no repaint for the next file.
    local n = #W.painted
    runTasks()
    eq(#W.painted, n, "repainted within the second")
    runTasks(); runTasks()
    eq(PI.status().state, "done")
    PI.stop()
    eq(W.cancels, 0, "a finished job was cancelled")
end)

t.test("Stop mid-unpack cancels the job and stops the steps", function()
    local srv = started()
    W.install_steps = 10
    local r = srv.opts.routes["PUT /upload"]
    r.accept({ length = 10, headers = {} })
    r.handler({ length = 10, headers = {}, body_file = "/c/upload/upload.part" })
    runTasks(); runTasks()
    local steps = W.steps
    PI.stop()
    eq(W.cancels, 1, "the job was not cancelled")
    for _i, task in ipairs(W.tasks) do task.fn() end
    eq(W.steps, steps, "a step ran after Stop")
end)

t.test("an error in a step ends as Unpacking failed", function()
    local srv = started()
    W.install_steps = 3
    W.step_error = "boom"
    upload(srv)
    eq(PI.status().state, "error")
    eq(PI.status().error, "Unpacking failed.")
    assert(contains(W.removed, "/c/upload/upload.zip"), "the zip was kept")
    PI.stop()
end)

t.test("a tap outside is held while receiving or unpacking", function()
    local srv = started()
    local hold = W.panel.o.hold
    assert(hold, "no hold for the panel")
    eq(hold(), false)
    local r = srv.opts.routes["PUT /upload"]
    r.accept({ length = 10, headers = {} })
    eq(hold(), true, "receiving")
    W.install_steps = 5
    r.handler({ length = 10, headers = {}, body_file = "/c/upload/upload.part" })
    eq(hold(), true, "unpacking")
    for _i = 1, 10 do runTasks() end
    eq(PI.status().state, "done")
    eq(hold(), false, "done")
    PI.stop()
end)

t.test("showShop puts an extra button under the shop link", function()
    local src = io.open("lib/bookshelf_link_panel.lua"):read("*a")
    assert(src:find("o.extra", 1, true), "showShop ignores extra")
    assert(src:find("on_close", 1, true), "show has no on_close")
end)

t.test("the check phase has its own count on the panel", function()
    local srv = started()
    W.install_steps = 3
    W.step_hook = function(job)
        if job.done >= 2 then job.phase, job.checked, job.check_total = "check", 5, 40 end
    end
    local r = srv.opts.routes["PUT /upload"]
    r.accept({ length = 10, headers = {} })
    r.handler({ length = 10, headers = {}, body_file = "/c/upload/upload.part" })
    for _i = 1, 3 do W.clock = W.clock + 2; runTasks() end
    assert(contains(W.painted, "Checking packs 5 of 40"), table.concat(W.painted, " | "))
    PI.stop()
end)

t.test("a new upload never shows the last one's unpack counts", function()
    local srv = started()
    W.install_steps = 20
    upload(srv)
    eq(PI.status().state, "done")
    W.painted = {}
    W.install_steps = 381
    local r = srv.opts.routes["PUT /upload"]
    W.clock = W.clock + 5
    r.accept({ length = 10, headers = {} })
    r.handler({ length = 10, headers = {}, body_file = "/c/upload/upload.part" })
    for _i, text in ipairs(W.painted) do
        assert(not text:find("20 of 20", 1, true), "stale count painted: " .. text)
    end
    eq(W.painted[#W.painted], "Unpacking\xE2\x80\xA6")
    PI.stop()
end)

t.test("packs in place before a failed step are listed for /apply", function()
    local srv = started()
    W.install_steps = 2
    W.step_error = "boom"
    W.partial = { installed = { "Autumn" }, replaced = {}, bad = {}, sleep = {}, sleep_bad = {},
        skipped = {}, skipped_files = 0 }
    upload(srv)
    local st = PI.status()
    eq(st.state, "error")
    eq(st.packs, { "Autumn" })
    eq(st.result.installed, { "Autumn" })
    PI.stop()
end)

t.test("POST /apply answers 409 while an upload is receiving or unpacking", function()
    local srv = started()
    local up = srv.opts.routes["PUT /upload"]
    local ap = srv.opts.routes["POST /apply"]
    W.decoded = { mode = "none" }
    up.accept({ length = 10, headers = {} })
    eq((ap.handler({ body = "{}" })), 409, "while receiving")
    W.install_steps = 5
    up.handler({ length = 10, headers = {}, body_file = "/c/upload/upload.part" })
    eq((ap.handler({ body = "{}" })), 409, "while unpacking")
    for _i = 1, 10 do runTasks() end
    eq((ap.handler({ body = "{}" })), 200, "after")
    PI.stop()
end)

t.test("a slow unpack step is logged with its phase", function()
    local srv = started()
    W.install_steps = 2
    local tclock = 0
    PI._wall = function() return tclock end
    W.step_hook = function(job) tclock = tclock + 0.8; job.phase = "list" end
    upload(srv)
    PI._wall = nil
    local found
    for _i, w in ipairs(W.warns) do if w:find("slow unpack step: list", 1, true) then found = true end end
    assert(found, table.concat(W.warns, " | "))
    PI.stop()
end)

t.test("a sleep screen is set by its absolute path, not KOReader's relative data dir", function()
    local srv = started()
    upload(srv)
    eq(W.install_args.opts.sleep_dir, "/d/screensavers")
    assert(PI.apply({ mode = "none", sleep = "Autumn screensaver.png" }))
    eq(W.settings.screensaver_document_cover, "/d/screensavers/Autumn screensaver.png")
    assert(not W.settings.screensaver_document_cover:find("^%./"), "relative path stored")
    PI.stop()
end)

t.test("a second start brings the running panel to the front, no second session", function()
    started()
    local panel = W.panel
    local other = { "another window" }
    UI._window_stack = { { widget = panel }, { widget = other } }
    W.shown = {}
    local servers = W.server
    PI.start()
    eq(W.server, servers, "a second server")
    eq(#UI._window_stack, 1, "the panel is not out of the stack before the show")
    eq(UI._window_stack[1].widget, other)
    eq(W.shown[#W.shown], panel, "the panel was not shown again")
    assert(not panel.closed, "the panel was closed, ending the session")
    eq(PI.status().state, "waiting")
    UI._window_stack = nil
    PI.stop()
end)

t.test("the panel's Stop is Bookshelf's own rounded button, and stops", function()
    started()
    local stop
    for _i, w in ipairs(W.panel.built) do
        if w.text == "Stop" then stop = w end
    end
    assert(stop, "no Stop")
    eq(stop.kit, "headerButton", "a stock square Button")
    eq(stop.font_size, 16, "not the Theme library's size")
    stop.on_tap()
    assert(W.panel.closed, "Stop did not end the session")
end)

t.done()
