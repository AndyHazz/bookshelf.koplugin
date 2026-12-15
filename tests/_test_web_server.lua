-- Unit test for lib/bookshelf_web_server.lua: the small LAN web server. Runs
-- against a fake LuaSocket and a fake UIManager, with tick() driven by hand
-- and a fake clock for the header and body timeouts.
package.path = "./?.lua;./?/init.lua;" .. package.path

local WebServer = dofile("lib/bookshelf_web_server.lua")
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

-- Fake clock --------------------------------------------------------------
local NOW = 1000
WebServer._now = function() return NOW end

-- Fake UIManager ----------------------------------------------------------
local ui = { scheduled = {} }
function ui:scheduleIn(secs, fn) self.scheduled[#self.scheduled + 1] = { secs = secs, fn = fn } end
function ui:unschedule(fn)
    for i = #self.scheduled, 1, -1 do
        if self.scheduled[i].fn == fn then table.remove(self.scheduled, i) end
    end
end
WebServer._ui = ui

-- Fake LuaSocket ----------------------------------------------------------
-- A client plays a script: strings are bytes that arrive, PAUSE ends what is
-- readable this tick (one "timeout"), CLOSE is the peer hanging up. Past the
-- end of the script the client is silent (timeouts forever).
local PAUSE, CLOSE = {}, {}

local function fakeClient(script)
    local c = { script = script or {}, pos = 1, buf = "", sent = {}, closed = false }
    local function fill()
        while true do
            local s = c.script[c.pos]
            if type(s) ~= "string" then return s end
            c.buf = c.buf .. s
            c.pos = c.pos + 1
        end
    end
    local function short()
        local partial = c.buf
        c.buf = ""
        local s = fill()
        if s == PAUSE then c.pos = c.pos + 1; return nil, "timeout", partial end
        if s == CLOSE then return nil, "closed", partial end
        return nil, "timeout", partial
    end
    function c:settimeout(v) self.timeout = v end
    function c:receive(pat)
        assert(not self.closed, "receive on a closed client")
        fill()
        if pat == "*l" then
            local nl = self.buf:find("\n", 1, true)
            if nl then
                local line = self.buf:sub(1, nl - 1):gsub("\r", "")
                self.buf = self.buf:sub(nl + 1)
                return line
            end
            return short()
        end
        assert(type(pat) == "number", "unexpected pattern " .. tostring(pat))
        self.reads = (self.reads or 0) + 1
        self.max_read = math.max(self.max_read or 0, pat)
        if #self.buf >= pat then
            local d = self.buf:sub(1, pat)
            self.buf = self.buf:sub(pat + 1)
            return d
        end
        return short()
    end
    function c:send(data, i)
        assert(not self.closed, "send on a closed client")
        i = i or 1
        local cap = self.send_cap or math.huge
        local last = math.min(#data, i + cap - 1)
        self.sent[#self.sent + 1] = data:sub(i, last)
        if last < #data then return nil, "timeout", last end
        return last
    end
    function c:shutdown() self.was_shutdown = true end
    function c:close() self.closed = true end
    function c:output() return table.concat(self.sent) end
    return c
end

local listener
local fakeSocket = {
    bind = function(host, port)
        listener = { queue = {}, host = host, port = port, closed = false }
        function listener:settimeout(v) self.timeout = v end
        function listener:accept()
            local c = table.remove(self.queue, 1)
            if c then return c end
            return nil, "timeout"
        end
        function listener:close() self.closed = true end
        return listener
    end,
}
WebServer._socket = fakeSocket

local function connect(script)
    local c = fakeClient(script)
    listener.queue[#listener.queue + 1] = c
    return c
end

-- Helpers -------------------------------------------------------------------
local function tmpdir()
    local d = os.tmpname()
    os.remove(d)
    assert(os.execute("mkdir '" .. d .. "'"))
    return d
end

local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

local function readFile(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
end

local function parse(out)
    local head, body = out:match("^(.-)\r\n\r\n(.*)$")
    assert(head, "no complete response in: " .. out)
    local status = tonumber(head:match("^HTTP/1%.1 (%d%d%d) "))
    local h = {}
    for line in head:gmatch("[^\r\n]+") do
        local k, v = line:match("^([^:]+):%s*(.*)$")
        if k then h[k:lower()] = v end
    end
    return status, h, body
end

local HOST = "192.168.1.5:8765"

local function request(method, path, extra, body)
    local lines = { method .. " " .. path .. " HTTP/1.1", "Host: " .. HOST }
    for _, l in ipairs(extra or {}) do lines[#lines + 1] = l end
    return table.concat(lines, "\r\n") .. "\r\n\r\n" .. (body or "")
end

local function newServer(over)
    ui.scheduled = {}    -- a failed test must not leak ticks into the next
    local calls = { activity = 0, lockout = 0, seen = {} }
    local opts = {
        port = 8765,
        code = "4821",
        body_dir = tmpdir(),
        host_ok = function(h) return h == HOST end,
        on_lockout = function() calls.lockout = calls.lockout + 1 end,
        on_activity = function() calls.activity = calls.activity + 1 end,
        routes = {
            ["GET /"] = { handler = function(req)
                calls.seen[#calls.seen + 1] = req
                return 200, "text/html; charset=utf-8", "<p>hi</p>"
            end },
            ["GET /status"] = { needs_code = true, handler = function(req)
                calls.seen[#calls.seen + 1] = req
                return 200, "application/json", "{}"
            end },
            ["POST /apply"] = { needs_code = true, max_body = 16 * 1024, handler = function(req)
                calls.seen[#calls.seen + 1] = req
                return 200, "application/json", '{"ok":true}'
            end },
            ["PUT /upload"] = { needs_code = true, to_file = true, max_body = 300 * 1024 * 1024,
                handler = function(req)
                    calls.seen[#calls.seen + 1] = req
                    calls.file_content = req.body_file and readFile(req.body_file)
                    return 200, "application/json", '{"ok":true}'
                end },
        },
    }
    for k, v in pairs(over or {}) do opts[k] = v end
    local s = WebServer.new(opts)
    assert(s:start())
    return s, calls, opts
end

local function ticks(s, n) for _ = 1, n or 1 do s:tick() end end

-- Tests -------------------------------------------------------------------
t.test("serves a GET route", function()
    local s, calls = newServer()
    assert(listener.host == "*" and listener.port == 8765 and listener.timeout == 0)
    local c = connect({ request("GET", "/") })
    ticks(s, 2)
    local status, h, body = parse(c:output())
    assert(status == 200, status)
    assert(body == "<p>hi</p>")
    assert(h["content-length"] == tostring(#body))
    assert(h["connection"] == "close")
    assert(h["content-type"] == "text/html; charset=utf-8")
    assert(h["content-security-policy"] == "default-src 'self'; script-src 'unsafe-inline'; "
        .. "style-src 'unsafe-inline'; connect-src 'self'", h["content-security-policy"])
    assert(c.closed and c.timeout == 0)
    assert(calls.seen[1].method == "GET" and calls.seen[1].path == "/")
    assert(calls.seen[1].headers.host == HOST)
    assert(calls.activity == 1)
    s:stop()
end)

t.test("an opts.csp replaces the default policy on HTML responses", function()
    local s = newServer({ csp = "default-src 'self'; img-src 'self' https://example.org" })
    local c = connect({ request("GET", "/") })
    ticks(s, 2)
    local _, h = parse(c:output())
    eq(h["content-security-policy"], "default-src 'self'; img-src 'self' https://example.org")
    s:stop()
end)

t.test("CR and LF in opts.csp cannot split the header", function()
    local s = newServer({ csp = "default-src 'self'\r\nX-Evil: 1" })
    local c = connect({ request("GET", "/") })
    ticks(s, 2)
    local out = c:output()
    assert(not out:find("\r\nX-Evil", 1, true), "header injected")
    s:stop()
end)

t.test("start schedules ticks: 0.05 s idle, short but never 0 while a body streams", function()
    local s = newServer()
    assert(#ui.scheduled == 1 and ui.scheduled[1].secs == 0.05)
    connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821", "Content-Length: 10" }, "abc"), PAUSE })
    ticks(s, 1)
    assert(#ui.scheduled == 1, "never more than one pending tick")
    -- 0 would make UIManager rerun the tick before ever polling input.
    local d = ui.scheduled[1].secs
    assert(d > 0 and d <= 0.02, "busy delay " .. d)
    s:stop()
    assert(#ui.scheduled == 0, "stop unschedules")
end)

t.test("a request split across ticks is reassembled", function()
    local s, calls = newServer()
    local c = connect({ "GET / HT", PAUSE, "TP/1.1\r\nHo", PAUSE, "st: " .. HOST .. "\r\n", PAUSE, "\r\n" })
    ticks(s, 5)
    assert(parse(c:output()) == 200)
    assert(#calls.seen == 1)
    s:stop()
end)

t.test("a large response is sent across partial sends", function()
    local big = string.rep("x", 100000)
    local s = newServer({ routes = { ["GET /"] = { handler = function() return 200, "text/plain", big end } } })
    local c = connect({ request("GET", "/") })
    c.send_cap = 7000
    ticks(s, 1)
    -- One tick may push as much as the socket takes; ours takes 7000 per call
    -- and never blocks, so the whole thing goes out over repeated sends.
    for _ = 1, 40 do if c.closed then break end s:tick() end
    local status, _h, body = parse(c:output())
    assert(status == 200 and body == big)
    assert(c.closed)
    s:stop()
end)

t.test("headers over 8 KB get 431", function()
    local s = newServer()
    local lines = {}
    for i = 1, 20 do lines[#lines + 1] = "X-Pad-" .. i .. ": " .. string.rep("a", 500) end
    local c = connect({ request("GET", "/", lines) })
    ticks(s, 2)
    assert(parse(c:output()) == 431)
    assert(c.closed)
    s:stop()
end)

t.test("an endless line without a newline gets 431", function()
    local s = newServer()
    local c = connect({ "GET /" .. string.rep("a", 5000), PAUSE, string.rep("b", 5000), PAUSE })
    ticks(s, 3)
    assert(parse(c:output()) == 431)
    s:stop()
end)

t.test("51 header lines get 431", function()
    local s = newServer()
    local lines = {}
    for i = 1, 50 do lines[#lines + 1] = "X-L" .. i .. ": v" end    -- 51 with Host
    local c = connect({ request("GET", "/", lines) })
    ticks(s, 2)
    assert(parse(c:output()) == 431)
    -- 50 header lines in all is still fine.
    lines[#lines] = nil
    local c2 = connect({ request("GET", "/", lines) })
    ticks(s, 2)
    assert(parse(c2:output()) == 200)
    s:stop()
end)

t.test("a silent client is dropped 5 s after its last byte", function()
    local s, calls = newServer()
    local c = connect({ "GET / HTTP/1.1\r\n", PAUSE })
    ticks(s, 2)
    NOW = NOW + 4
    ticks(s, 1)
    assert(not c.closed)
    NOW = NOW + 1.5
    ticks(s, 1)
    assert(c.closed and c:output() == "", "closed without a response")
    -- And the server takes the next one.
    local c2 = connect({ request("GET", "/") })
    ticks(s, 2)
    assert(parse(c2:output()) == 200)
    assert(#calls.seen == 1)
    s:stop()
end)

t.test("a bad request line gets 400", function()
    local s = newServer()
    for _, line in ipairs({ "GET /", "GET / HTTP/2.0", "get / HTTP/1.1", "GET x HTTP/1.1", "HELLO" }) do
        local c = connect({ line .. "\r\nHost: " .. HOST .. "\r\n\r\n" })
        ticks(s, 2)
        assert(parse(c:output()) == 400, line)
    end
    s:stop()
end)

t.test("a wrong Host gets 421; a cross Origin gets 403", function()
    local s, calls = newServer()
    local c = connect({ "GET / HTTP/1.1\r\nHost: evil.example:8765\r\n\r\n" })
    ticks(s, 2)
    assert(parse(c:output()) == 421)
    local c2 = connect({ "GET / HTTP/1.1\r\n\r\n" })      -- no Host at all
    ticks(s, 2)
    assert(parse(c2:output()) == 421)
    local c3 = connect({ request("GET", "/", { "Origin: http://evil.example" }) })
    ticks(s, 2)
    assert(parse(c3:output()) == 403)
    local c4 = connect({ request("GET", "/", { "Origin: http://" .. HOST }) })
    ticks(s, 2)
    assert(parse(c4:output()) == 200)
    assert(#calls.seen == 1, "handlers never ran for the rejected ones")
    s:stop()
end)

t.test("only requests past the Host, Origin and code checks count as activity", function()
    local s, calls = newServer()
    for _, req in ipairs({
        "GET / HTTP/1.1\r\nHost: evil.example:8765\r\n\r\n",
        request("GET", "/", { "Origin: http://evil.example" }),
        request("GET", "/status"),
        request("GET", "/status", { "X-Bookshelf-Code: 0000" }),
        request("GET", "/status", { "Sec-Fetch-Site: cross-site", "X-Bookshelf-Code: 4821" }),
        request("GET", "/nope"),
    }) do
        local c = connect({ req })
        ticks(s, 2)
        assert(parse(c:output()) ~= 200)
    end
    eq(calls.activity, 0, "LAN noise kept the idle timer alive")
    local c = connect({ request("GET", "/status", { "X-Bookshelf-Code: 4821" }) })
    ticks(s, 2)
    eq(parse(c:output()), 200)
    eq(calls.activity, 1)
    s:stop()
end)

t.test("OPTIONS gets 405 with no CORS headers", function()
    local s = newServer()
    local c = connect({ request("OPTIONS", "/upload", {
        "Origin: http://" .. HOST, "Access-Control-Request-Method: PUT" }) })
    ticks(s, 2)
    local status = parse(c:output())
    assert(status == 405)
    assert(not c:output():lower():find("access%-control"), "no CORS headers")
    s:stop()
end)

t.test("an unknown route gets 404", function()
    local s = newServer()
    local c = connect({ request("GET", "/etc/passwd") })
    ticks(s, 2)
    assert(parse(c:output()) == 404)
    local c2 = connect({ request("DELETE", "/") })
    ticks(s, 2)
    assert(parse(c2:output()) == 404)
    s:stop()
end)

t.test("a query string does not change the route", function()
    local s, calls = newServer()
    local c = connect({ request("GET", "/status?t=1", { "X-Bookshelf-Code: 4821" }) })
    ticks(s, 2)
    assert(parse(c:output()) == 200)
    assert(calls.seen[1].path == "/status")
    s:stop()
end)

t.test("a missing code gets 403 and five strikes lock out", function()
    local s, calls = newServer()
    local tries = {
        { "X-Bookshelf-Code: " }, { "X-Bookshelf-Code: 0000" }, { "X-Bookshelf-Code: 482" },
        { "X-Bookshelf-Code: 48210" }, { "X-Bookshelf-Code: 4822" },
    }
    for i, extra in ipairs(tries) do
        local c = connect({ request("GET", "/status", extra) })
        ticks(s, 2)
        assert(parse(c:output()) == 403, "try " .. i)
        assert(calls.lockout == (i == 5 and 1 or 0), "lockout after try " .. i .. ": " .. calls.lockout)
    end
    -- If the owner has not stopped yet, more strikes do not call it again.
    local c = connect({ request("GET", "/status", { "X-Bookshelf-Code: 1111" }) })
    ticks(s, 2)
    assert(parse(c:output()) == 403 and calls.lockout == 1)
    -- Locked: even the right code is refused, owner stopped or not.
    local cr = connect({ request("GET", "/status", { "X-Bookshelf-Code: 4821" }) })
    ticks(s, 2)
    assert(parse(cr:output()) == 403, "correct code refused after lockout")
    assert(#calls.seen == 0)
    -- The page itself needs no code; the right code gets through.
    local c2 = connect({ request("GET", "/") })
    ticks(s, 2)
    assert(parse(c2:output()) == 200)
    s:stop()
end)

t.test("five code-less requests do not lock out", function()
    -- What an <img src> on another site sends: no Origin, no code.
    local s, calls = newServer()
    for i = 1, 6 do
        local c = connect({ request("GET", "/status") })
        ticks(s, 2)
        assert(parse(c:output()) == 403, "try " .. i)
    end
    assert(calls.lockout == 0)
    local c = connect({ request("GET", "/status", { "X-Bookshelf-Code: 4821" }) })
    ticks(s, 2)
    assert(parse(c:output()) == 200)
    s:stop()
end)

t.test("Sec-Fetch-Site: cross-site gets 403 without a strike", function()
    local s, calls = newServer()
    for _, v in ipairs({ "cross-site", "same-site", "cross-site", "cross-site", "cross-site", "cross-site" }) do
        local c = connect({ request("GET", "/status", { "Sec-Fetch-Site: " .. v, "X-Bookshelf-Code: 0000" }) })
        ticks(s, 2)
        assert(parse(c:output()) == 403, v)
    end
    assert(calls.lockout == 0 and #calls.seen == 0)
    for _, v in ipairs({ "same-origin", "none" }) do
        local c = connect({ request("GET", "/status", { "Sec-Fetch-Site: " .. v, "X-Bookshelf-Code: 4821" }) })
        ticks(s, 2)
        assert(parse(c:output()) == 200, v)
    end
    s:stop()
end)

t.test("an owner that stops on lockout still gets the fifth 403 out", function()
    local s
    s = newServer({ on_lockout = function() s:stop() end })
    local last
    for _ = 1, 5 do
        last = connect({ request("GET", "/status", { "X-Bookshelf-Code: 9999" }) })
        s:tick()
    end
    assert(parse(last:output()) == 403 and last.closed)
    assert(listener.closed and #ui.scheduled == 0)
end)

t.test("the right code is accepted, and an empty configured code never matches", function()
    local s = newServer()
    local c = connect({ request("GET", "/status", { "X-Bookshelf-Code: 4821" }) })
    ticks(s, 2)
    assert(parse(c:output()) == 200)
    s:stop()
    local s2 = newServer({ code = "" })
    local c2 = connect({ request("GET", "/status", { "X-Bookshelf-Code: " }) })
    ticks(s2, 2)
    assert(parse(c2:output()) == 403)
    s2:stop()
end)

t.test("codeMatches compares every byte and fails different lengths", function()
    local m = WebServer._codeMatches
    assert(m("4821", "4821"))
    assert(not m("4820", "4821") and not m("482", "4821") and not m("48211", "4821"))
    assert(not m(nil, "4821") and not m("", "") and not m("4821", nil))
end)

t.test("a body without Content-Length gets 411; too big gets 413; chunked gets 501", function()
    local s, calls = newServer()
    local code = "X-Bookshelf-Code: 4821"
    local c1 = connect({ request("POST", "/apply", { code }, "{}") })
    ticks(s, 2)
    assert(parse(c1:output()) == 411)
    local c2 = connect({ request("POST", "/apply", { code, "Content-Length: 16385" }) })
    ticks(s, 2)
    assert(parse(c2:output()) == 413)
    local c3 = connect({ request("POST", "/apply", { code, "Transfer-Encoding: chunked" }) })
    ticks(s, 2)
    assert(parse(c3:output()) == 501)
    local c4 = connect({ request("POST", "/apply", { code, "Content-Length: -1" }) })
    ticks(s, 2)
    assert(parse(c4:output()) == 400)
    local c5 = connect({ request("PUT", "/upload", { code, "Content-Length: " .. (300 * 1024 * 1024 + 1) }) })
    ticks(s, 2)
    assert(parse(c5:output()) == 413)
    local c6 = connect({ request("GET", "/", { "Content-Length: 5" }, "hello") })
    ticks(s, 2)
    assert(parse(c6:output()) == 413, "a route without a body takes none")
    assert(#calls.seen == 0)
    s:stop()
end)

t.test("header edge cases: Host, Origin null, absolute form, odd lengths", function()
    local s, calls = newServer()
    local code = "X-Bookshelf-Code: 4821"
    local cases = {
        { "GET / HTTP/1.1\r\n\r\n", 421 },
        { request("GET", "/", { "Origin: null" }), 403 },
        { "GET http://" .. HOST .. "/ HTTP/1.1\r\nHost: " .. HOST .. "\r\n\r\n", 400 },
        { request("POST", "/apply", { code, "Content-Length: 2", "Content-Length: 2" }, "{}"), 400 },
        { request("POST", "/apply", { code, "Content-Length: +2" }, "{}"), 400 },
        { request("POST", "/apply", { code, "Content-Length: 2", "Transfer-Encoding: chunked" }, "{}"), 501 },
    }
    for i, case in ipairs(cases) do
        local c = connect({ case[1] })
        ticks(s, 2)
        assert(parse(c:output()) == case[2], "case " .. i .. " got " .. tostring(parse(c:output())))
    end
    assert(#calls.seen == 0)
    s:stop()
end)

t.test("a callback that throws drops the connection, the server keeps going", function()
    local boom = true
    local s = newServer({ host_ok = function(h)
        if boom then error("host_ok blew up") end
        return h == HOST
    end })
    local c = connect({ request("GET", "/") })
    ticks(s, 2)
    assert(c.closed and c:output() == "")
    boom = false
    local c2 = connect({ request("GET", "/") })
    ticks(s, 2)
    assert(parse(c2:output()) == 200)
    s:stop()
end)

t.test("route.accept can answer before the body: no part file", function()
    local seen
    local s, calls, opts = newServer()
    opts.routes["PUT /upload"].accept = function(req)
        seen = req
        if req.length > 50 then return 507, "application/json", '{"error":"space"}' end
    end
    local part = opts.body_dir .. "/upload.part"
    local c = connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821", "Content-Length: 100",
        "Expect: 100-continue" }), PAUSE, string.rep("z", 100) })
    ticks(s, 3)
    local out = c:output()
    assert(not out:find("100 Continue"), "no interim response")
    local status, _h, body = parse(out)
    assert(status == 507 and body == '{"error":"space"}')
    assert(not exists(part), "part file never opened")
    assert(seen.method == "PUT" and seen.path == "/upload" and seen.length == 100 and seen.headers.host == HOST)
    assert(s:progress() == nil and #calls.seen == 0)
    -- nil lets it through.
    local c2 = connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821", "Content-Length: 4" }, "abcd") })
    ticks(s, 3)
    assert(parse(c2:output()) == 200 and calls.file_content == "abcd")
    s:stop()
end)

t.test("a small body is read into memory", function()
    local s, calls = newServer()
    local body = '{"pack":"Autumn"}'
    local c = connect({ request("POST", "/apply", { "X-Bookshelf-Code: 4821",
        "Content-Length: " .. #body }, body:sub(1, 5)), PAUSE, body:sub(6) })
    ticks(s, 4)
    assert(parse(c:output()) == 200)
    assert(calls.seen[1].body == body and calls.seen[1].length == #body)
    assert(calls.seen[1].body_file == nil)
    s:stop()
end)

t.test("a streamed body arrives in 64 KB reads across ticks", function()
    local s, calls, opts = newServer()
    local parts, all = {}, {}
    for i = 1, 25 do
        local piece = string.rep(string.char(64 + i), 8192)   -- 200 KB in all
        all[#all + 1] = piece
        parts[#parts + 1] = piece
        if i % 3 == 0 then parts[#parts + 1] = PAUSE end
    end
    local whole = table.concat(all)
    local script = { request("PUT", "/upload", { "X-Bookshelf-Code: 4821",
        "Content-Length: " .. #whole }) }
    for _, p in ipairs(parts) do script[#script + 1] = p end
    local c = connect(script)
    ticks(s, 1)
    local saw_progress = false
    for _ = 1, 60 do
        local got, total = s:progress()
        if got then
            saw_progress = true
            assert(total == #whole and got <= total)
        end
        if c.closed then break end
        s:tick()
    end
    assert(saw_progress)
    assert(parse(c:output()) == 200)
    assert(c.max_read <= 65536, "reads at most 64 KB")
    local req = calls.seen[1]
    assert(req.body_file == opts.body_dir .. "/upload.part", tostring(req.body_file))
    assert(req.length == #whole and req.body == nil)
    assert(calls.file_content == whole, "written in order")
    assert(s:progress() == nil)
    s:stop()
end)

t.test("a fast body is read in several 64 KB reads per tick, within a budget", function()
    local s, calls = newServer()
    local total = 2 * 1024 * 1024
    local c = connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821",
        "Content-Length: " .. total }), string.rep("q", total) })   -- all there at once
    ticks(s, 1)                                  -- headers; body starts next tick
    c.reads = 0
    ticks(s, 1)
    local got = s:progress()
    assert(c.max_read <= 65536, "each read at most 64 KB")
    assert(c.reads > 1, "more than one read in a tick: " .. c.reads)
    assert(got == 512 * 1024, "stops at the byte budget: " .. tostring(got))
    for _ = 1, 10 do if c.closed then break end s:tick() end
    assert(parse(c:output()) == 200 and #calls.file_content == total)
    s:stop()
end)

t.test("body reading in one tick stops at the time budget", function()
    local s = newServer()
    local c = connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821",
        "Content-Length: 1000000" }), string.rep("q", 1000000) })
    ticks(s, 1)
    local receive = c.receive
    c.receive = function(self, n)
        if type(n) == "number" then NOW = NOW + 0.008 end   -- each read takes 8 ms
        return receive(self, n)
    end
    ticks(s, 1)
    local got = s:progress()
    assert(got == 3 * 65536, "three 8 ms reads fit in 20 ms, then the tick ends: " .. tostring(got))
    s:stop()
end)

t.test("Expect: 100-continue gets an interim response", function()
    local s, calls = newServer()
    local c = connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821", "Content-Length: 4",
        "Expect: 100-continue" }), PAUSE, "abcd" })
    ticks(s, 4)
    local out = c:output()
    assert(out:find("^HTTP/1%.1 100 Continue\r\n\r\nHTTP/1%.1 200 "), out)
    assert(calls.file_content == "abcd")
    s:stop()
end)

t.test("a client closing mid-body drops the partial upload and serves again", function()
    local s, calls, opts = newServer()
    local part = opts.body_dir .. "/upload.part"
    local c = connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821", "Content-Length: 100000" }),
        string.rep("z", 30000), PAUSE, CLOSE })
    ticks(s, 2)
    assert(exists(part), "streaming to the part file")
    ticks(s, 2)
    assert(c.closed)
    assert(not exists(part), "part file removed")
    assert(s:progress() == nil)
    assert(#calls.seen == 0)
    local c2 = connect({ request("GET", "/") })
    ticks(s, 2)
    assert(parse(c2:output()) == 200)
    s:stop()
end)

t.test("a stalled body is dropped after 30 s without bytes", function()
    local s, _calls, opts = newServer()
    local part = opts.body_dir .. "/upload.part"
    local c = connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821", "Content-Length: 100" }),
        string.rep("z", 10), PAUSE })
    ticks(s, 3)
    NOW = NOW + 29
    ticks(s, 1)
    assert(not c.closed and exists(part))
    NOW = NOW + 2
    ticks(s, 1)
    assert(c.closed and not exists(part))
    s:stop()
end)

t.test("a second client while busy gets 503", function()
    local s, calls = newServer()
    local c1 = connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821", "Content-Length: 10" }, "abc"), PAUSE })
    ticks(s, 1)
    local c2 = connect({ request("GET", "/") })
    ticks(s, 1)
    assert(parse(c2:output()) == 503)
    assert(c2.closed and not c1.closed)
    local got, total = s:progress()
    assert(got == 3 and total == 10)
    s:stop()
    assert(#calls.seen == 0)
end)

t.test("a client dripping header bytes is cut off 10 s after accept", function()
    local s = newServer()
    local script = {}
    for _ = 1, 20 do script[#script + 1] = "X"; script[#script + 1] = PAUSE end
    local c = connect(script)
    for _ = 1, 9 do ticks(s, 1); NOW = NOW + 1 end      -- a byte a second
    assert(not c.closed)
    ticks(s, 1); NOW = NOW + 1.5
    ticks(s, 1)
    assert(c.closed and c:output() == "")
    s:stop()
end)

t.test("a full set of waiting connections gives way to a new one", function()
    local s, calls = newServer()
    local idle = {}
    for i = 1, 4 do idle[i] = connect({}) end
    ticks(s, 1)
    local real = connect({ request("GET", "/") })
    ticks(s, 2)
    assert(parse(real:output()) == 200)
    assert(idle[1].closed and idle[1]:output() == "", "oldest evicted")
    assert(not idle[2].closed and not idle[3].closed and not idle[4].closed)
    assert(#calls.seen == 1)
    s:stop()
end)

t.test("an idle extra connection does not block a real request", function()
    -- Browsers open spare connections that may never carry a request.
    local s, calls = newServer()
    local idle = connect({})
    local real = connect({ request("GET", "/") })
    ticks(s, 2)
    assert(parse(real:output()) == 200)
    assert(not idle.closed)
    NOW = NOW + 6
    ticks(s, 1)
    assert(idle.closed and idle:output() == "")
    assert(#calls.seen == 1)
    s:stop()
end)

t.test("a handler error gets 500 and the server keeps serving", function()
    local s = newServer({ routes = {
        ["GET /boom"] = { handler = function() error("boom") end },
        ["GET /"] = { handler = function() return 200, "text/plain", "ok" end },
    } })
    local c = connect({ request("GET", "/boom") })
    ticks(s, 2)
    assert(parse(c:output()) == 500)
    assert(not c:output():find("boom"), "no error text leaks")
    local c2 = connect({ request("GET", "/") })
    ticks(s, 2)
    assert(parse(c2:output()) == 200)
    s:stop()
end)

t.test("stop() twice is safe and removes the part file", function()
    local s, _calls, opts = newServer()
    local part = opts.body_dir .. "/upload.part"
    local keep = opts.body_dir .. "/upload.zip"
    local f = assert(io.open(keep, "wb")); f:write("x"); f:close()
    local c = connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821", "Content-Length: 100" }),
        string.rep("z", 10), PAUSE })
    ticks(s, 2)
    assert(exists(part))
    s:stop()
    assert(not exists(part), "part file removed")
    assert(exists(keep), "nothing else in body_dir is touched")
    assert(c.closed and listener.closed)
    s:stop()
    s:tick()       -- a stray tick after stop does nothing
    assert(#ui.scheduled == 0)
    os.remove(keep)
end)

t.test("start fails cleanly when the port cannot be bound", function()
    local saved = WebServer._socket
    WebServer._socket = { bind = function() return nil, "address already in use" end }
    local s = WebServer.new({ port = 8765, routes = {}, host_ok = function() return true end })
    local ok, err = s:start()
    assert(not ok and err == "address already in use")
    s:stop()
    WebServer._socket = saved
end)

t.test("every response has no-store and nosniff", function()
    local s = newServer()
    local cases = {
        request("GET", "/"),
        request("GET", "/status", { "X-Bookshelf-Code: 4821" }),
        request("GET", "/status"),
        request("GET", "/nope"),
        request("OPTIONS", "/"),
        "GET / HTTP/1.1\r\nHost: evil\r\n\r\n",
        "BAD\r\n\r\n",
    }
    for _, raw in ipairs(cases) do
        local c = connect({ raw })
        ticks(s, 2)
        local status, h = parse(c:output())
        assert(h["cache-control"] == "no-store", raw)
        assert(h["x-content-type-options"] == "nosniff", raw)
        assert(h["connection"] == "close", raw)
        assert(h["content-length"], raw)
        assert(status)
    end
    -- And the 503 to a busy-time client.
    connect({ request("PUT", "/upload", { "X-Bookshelf-Code: 4821", "Content-Length: 10" }), PAUSE })
    ticks(s, 1)
    local c = connect({ request("GET", "/") })
    ticks(s, 1)
    local status, h = parse(c:output())
    assert(status == 503 and h["cache-control"] == "no-store" and h["x-content-type-options"] == "nosniff")
    s:stop()
end)

t.done()
