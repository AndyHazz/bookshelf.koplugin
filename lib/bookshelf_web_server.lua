-- A small, non-blocking HTTP/1.1 server on LuaSocket for the local network.
--
-- It knows nothing about what it serves: the owner passes routes, a Host
-- check, a pairing code and callbacks. Everything runs from tick(), which the
-- UIManager calls every 50 ms while idle and every 10 ms while a body is
-- streaming (never at 0 s, which would starve input), so the UI never waits
-- on the network.
--
-- One request is served at a time. A few connections may sit in the header
-- phase together (browsers open spare connections that never carry a
-- request, and one of those must not hold up the real one), but while a
-- request body is streaming every new connection gets 503.
--
-- Hostile clients are expected: headers are capped in size and lines, silent
-- clients are dropped, bodies need an exact Content-Length within the route's
-- limit, the code is compared in constant time and five wrong codes call
-- on_lockout so the owner can stop (and lock every coded route meanwhile).
--
--   local server = WebServer.new({
--       port = 8765,
--       host_ok = function(host_header) return ... end,
--       code = "4821",
--       routes = { ["PUT /upload"] = {
--           handler = fn(req) -> status, content_type, body,
--           max_body = n, to_file = bool, needs_code = bool,
--           accept = fn(req) -> nil | status, content_type, body (optional:
--               a status answers before any body is read) } },
--       on_lockout = fn(), on_activity = fn(), on_error = fn(err) (optional;
--           on_activity: a request got past the Host, Origin and code checks),
--       body_dir = "/path/to/work/dir",
--   })
--   server:start() -> ok, err
--   server:stop()

local WebServer = {}
WebServer.__index = WebServer

WebServer.LIMITS = {
    header_bytes   = 8 * 1024,
    header_lines   = 50,       -- header fields, not counting the request line
    header_timeout = 5,        -- seconds since the last header byte
    header_deadline = 10,      -- seconds since accept, however the bytes drip in
    body_timeout   = 30,       -- seconds since the last body byte
    send_timeout   = 30,       -- seconds since the last byte of a response went out
    read_size      = 65536,    -- bytes per body read
    tick_bytes     = 512 * 1024, -- body bytes read in one tick, at most
    tick_time      = 0.02,     -- seconds of body reading in one tick, at most
    strikes        = 5,        -- wrong codes before on_lockout
    pending        = 4,        -- connections still sending headers; a new one evicts the oldest
    outgoing       = 8,        -- responses still being sent
    linger         = 4,        -- connections being drained after an early answer
    linger_time    = 2,
    linger_bytes   = 8 * 1024 * 1024,
}
local L = WebServer.LIMITS

-- Seams for tests: LuaSocket, UIManager and the clock.
WebServer._socket = nil
WebServer._ui = nil
WebServer._now = nil

local IDLE_DELAY = 0.05
-- Never 0: UIManager runs tasks due "now" in a loop before it polls input,
-- so a 0 s reschedule would starve taps (Stop included) until the body ends.
-- A positive delay lets each pass end in an input wait until the next tick.
local BUSY_DELAY = 0.01
local PART_NAME = "upload.part"
local CODE_HEADER = "x-bookshelf-code"
local CSP = "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'"

local REASONS = {
    [100] = "Continue", [200] = "OK", [201] = "Created", [204] = "No Content",
    [400] = "Bad Request", [403] = "Forbidden", [404] = "Not Found",
    [405] = "Method Not Allowed", [409] = "Conflict", [411] = "Length Required",
    [413] = "Payload Too Large", [415] = "Unsupported Media Type",
    [421] = "Misdirected Request", [422] = "Unprocessable Entity",
    [431] = "Request Header Fields Too Large", [500] = "Internal Server Error",
    [501] = "Not Implemented", [503] = "Service Unavailable", [507] = "Insufficient Storage",
}

local function socketLib()
    if not WebServer._socket then WebServer._socket = require("socket") end
    return WebServer._socket
end

local function uiManager()
    if not WebServer._ui then WebServer._ui = require("ui/uimanager") end
    return WebServer._ui
end

local function now()
    if not WebServer._now then
        local ok, s = pcall(require, "socket")
        WebServer._now = (ok and type(s) == "table" and s.gettime) or os.time
    end
    return WebServer._now()
end

local function logWarn(...)
    local ok, logger = pcall(require, "logger")
    if ok and type(logger) == "table" and logger.warn then logger.warn("Bookshelf web:", ...) end
end

local function closeSock(s)
    if s then pcall(s.close, s) end
end

-- True when given equals expected. Every byte of the expected code is looked
-- at whatever the input, so the time taken does not say how much matched.
-- An empty or missing expected code never matches.
function WebServer._codeMatches(given, expected)
    if type(expected) ~= "string" or expected == "" or type(given) ~= "string" then
        return false
    end
    local diff = (#given == #expected) and 0 or 1
    for i = 1, #expected do
        local a, b = given:byte(i) or 0, expected:byte(i)
        diff = diff + ((a == b) and 0 or 1)
    end
    return diff == 0
end

local function buildResponse(status, ctype, body, csp)
    ctype = tostring(ctype or "text/plain; charset=utf-8"):gsub("[\r\n]", "")
    local head = {
        "HTTP/1.1 " .. status .. " " .. (REASONS[status] or "Status"),
        "Content-Type: " .. ctype,
        "Content-Length: " .. #body,
        "Connection: close",
        "Cache-Control: no-store",
        "X-Content-Type-Options: nosniff",
    }
    if ctype:lower():find("^text/html") then
        head[#head + 1] = "Content-Security-Policy: " .. (csp and csp:gsub("[\r\n]", "") or CSP)
    end
    return table.concat(head, "\r\n") .. "\r\n\r\n" .. body
end

function WebServer.new(opts)
    local self = setmetatable({}, WebServer)
    self.opts = opts or {}
    self.routes = self.opts.routes or {}
    self.pending = {}      -- connections still sending their request headers
    self.outgoing = {}     -- responses not fully sent yet
    self.lingering = {}    -- answered early; reading and dropping what is left
    self.active = nil      -- the one request whose body is streaming
    self.strikes = 0
    self.locked = false
    self.running = false
    self._queued = false
    self._tick_cb = function()
        self._queued = false
        self:tick()
    end
    return self
end

function WebServer:_partPath()
    local dir = self.opts.body_dir
    if type(dir) ~= "string" or dir == "" then return nil end
    return dir .. "/" .. PART_NAME
end

function WebServer:start()
    if self.running then return true end
    local listener, err = socketLib().bind("*", self.opts.port)
    if not listener then return nil, err end
    listener:settimeout(0)
    self.listener = listener
    self.running = true
    self.strikes, self.locked = 0, false
    self:_schedule()
    return true
end

function WebServer:stop()
    self.running = false
    if self._queued then
        self._queued = false
        pcall(function() uiManager():unschedule(self._tick_cb) end)
    end
    if self.active then self:_abortBody() end
    for _, list in ipairs({ self.pending, self.outgoing, self.lingering }) do
        for i = #list, 1, -1 do
            closeSock(list[i].sock)
            list[i] = nil
        end
    end
    if self.listener then
        closeSock(self.listener)
        self.listener = nil
    end
    local part = self:_partPath()
    if part then os.remove(part) end
end

-- received, total while a body is streaming; nil otherwise.
function WebServer:progress()
    local a = self.active
    if a then return a.got, a.total end
    return nil
end

function WebServer:_schedule()
    local ui = uiManager()
    if self._queued then ui:unschedule(self._tick_cb) end
    local busy = self.active ~= nil or #self.outgoing > 0
    self._queued = true
    ui:scheduleIn(busy and BUSY_DELAY or IDLE_DELAY, self._tick_cb)
end

function WebServer:tick()
    if not self.running then return end
    local ok, err = pcall(self._step, self)
    if not ok then
        logWarn("tick failed:", err)
        if self.active then self:_abortBody() end
        if self.opts.on_error then pcall(self.opts.on_error, err) end
    end
    if self.running then self:_schedule() end
end

function WebServer:_step()
    local t = now()
    self:_accept(t)
    if self.active then self:_readBody(t) end
    if not self.running then return end
    self:_readHeaders(t)
    if not self.running then return end
    self:_flush(t)
    self:_drain(t)
end

-- Accepting ----------------------------------------------------------------

function WebServer:_accept(t)
    for _ = 1, 8 do
        local c = self.listener and self.listener:accept()
        if not c then return end
        c:settimeout(0)
        if self.active then
            self:_respond(c, 503)
        else
            -- The newest connection is the likeliest to be a real request;
            -- the oldest waiting one is the likeliest to be a stalling client.
            if #self.pending >= L.pending then
                closeSock(table.remove(self.pending, 1).sock)
            end
            self.pending[#self.pending + 1] = { sock = c, lines = {}, partial = "", bytes = 0,
                last = t, accepted = t }
        end
    end
end

-- Headers ----------------------------------------------------------------

-- Reads what is available of one connection's headers. Returns nil while
-- more is needed, "done" at the blank line, "closed" when the peer went away,
-- or "error", status.
local function readHeaderLines(p, t)
    while true do
        local line, err, partial = p.sock:receive("*l")
        if line then
            line = (p.partial .. line):gsub("\r$", "")
            p.partial = ""
            p.last = t
            p.bytes = p.bytes + #line + 2
            if p.bytes > L.header_bytes then return "error", 431 end
            if line == "" then
                -- Stray blank lines before the request line are allowed;
                -- the byte cap still counts them.
                if #p.lines > 0 then return "done" end
            else
                p.lines[#p.lines + 1] = line
                if #p.lines > L.header_lines + 1 then return "error", 431 end
            end
        else
            if partial and partial ~= "" then
                p.partial = p.partial .. partial
                p.last = t
            end
            if p.bytes + #p.partial > L.header_bytes then return "error", 431 end
            if err == "timeout" then return nil end
            return "closed"
        end
    end
end

function WebServer:_readHeaders(t)
    local i = 1
    while i <= #self.pending do
        local p = self.pending[i]
        local state, status = readHeaderLines(p, t)
        if state == nil then
            if t - p.last > L.header_timeout or t - p.accepted > L.header_deadline then
                closeSock(p.sock)
                table.remove(self.pending, i)
            else
                i = i + 1
            end
        else
            table.remove(self.pending, i)
            if state == "done" then
                local ok, err = pcall(self._dispatch, self, p, t)
                if not ok then
                    -- A callback (host_ok, on_activity, accept) threw: drop
                    -- this connection, keep serving.
                    logWarn("dispatch failed:", err)
                    if self.active and self.active.sock == p.sock then
                        self:_abortBody()
                    else
                        closeSock(p.sock)
                    end
                end
            elseif state == "error" then
                self:_respond(p.sock, status)
            else
                closeSock(p.sock)
            end
            if not self.running then return end
        end
    end
end

-- Routing ----------------------------------------------------------------

function WebServer:_activity()
    if self.opts.on_activity then self.opts.on_activity() end
end

function WebServer:_dispatch(p, t)
    local sock = p.sock
    if self.active then return self:_respond(sock, 503) end

    local method, target = p.lines[1]:match("^(%u+) (/%S*) HTTP/1%.[01]$")
    if not method then return self:_respond(sock, 400) end
    local headers = {}
    for k = 2, #p.lines do
        local name, value = p.lines[k]:match("^([%w!#$%%&'*+%-.^_`|~]+):[ \t]*(.-)[ \t]*$")
        if not name then return self:_respond(sock, 400) end
        name = name:lower()
        headers[name] = headers[name] and (headers[name] .. ", " .. value) or value
    end

    local cl = headers["content-length"]
    local te = headers["transfer-encoding"]
    -- A body is on its way: answers given before reading it drain it first,
    -- so the client sees the answer instead of a reset connection.
    local has_body = te ~= nil or (cl ~= nil and cl ~= "0")
    local function reject(status) return self:_respond(sock, status, nil, nil, has_body) end

    local host = headers.host
    local host_ok = self.opts.host_ok
    if not host or not host_ok or not host_ok(host) then return reject(421) end
    if headers.origin and headers.origin ~= "http://" .. host then return reject(403) end
    if method == "OPTIONS" then return reject(405) end

    local path = target:match("^[^?#]*")
    local route = self.routes[method .. " " .. path]
    if not route then return reject(404) end

    -- Browsers label cross-site requests; a page elsewhere (an <img> tag
    -- needs no CORS) is turned away here without counting a strike.
    local site = headers["sec-fetch-site"]
    if site and site ~= "same-origin" and site ~= "none" then return reject(403) end

    if route.needs_code then
        -- After lockout nothing that needs the code is served, even with the
        -- right one, whether or not the owner has stopped yet.
        if self.locked then return reject(403) end
        local given = headers[CODE_HEADER]
        -- A missing code is what a stray cross-site request looks like, so it
        -- is refused without a strike; only a wrong code counts.
        if given == nil then return reject(403) end
        if not WebServer._codeMatches(given, self.opts.code) then
            self.strikes = self.strikes + 1
            reject(403)
            if self.strikes >= L.strikes and not self.locked then
                self.locked = true
                if self.opts.on_lockout then self.opts.on_lockout() end
            end
            return
        end
    end
    -- Activity only past the Host, Origin and code checks: stray requests on
    -- the network must not keep the owner's idle timer from running out.
    self:_activity()
    if not self.running then return closeSock(sock) end

    if te then return reject(501) end
    local length = 0
    if cl then
        if not cl:match("^%d+$") or #cl > 15 then return reject(400) end
        length = tonumber(cl)
    elseif route.max_body then
        return reject(411)
    end
    if length > (route.max_body or 0) then return reject(413) end

    local req = { method = method, path = path, headers = headers, length = length }
    -- The owner's last word before any body is read or written, e.g. not
    -- enough free space for this length.
    if route.accept then
        local status, ctype, body = route.accept(req)
        if status ~= nil then
            if type(status) ~= "number" or status < 100 or status > 599 then
                status, ctype, body = 500, nil, nil
            end
            if body ~= nil then body = tostring(body) end
            return self:_respond(sock, status, ctype, body, has_body)
        end
    end
    if not route.max_body then return self:_serve(sock, route, req) end

    local a = { sock = sock, route = route, req = req, total = length, got = 0, last = t }
    if route.to_file then
        local part = self:_partPath()
        local f = part and io.open(part, "wb")
        if not f then
            logWarn("cannot write", tostring(part))
            return reject(500)
        end
        a.file, a.path = f, part
    else
        a.chunks = {}
    end
    self.active = a
    if length > 0 and headers.expect and headers.expect:lower() == "100-continue" then
        local interim = "HTTP/1.1 100 Continue\r\n\r\n"
        local sent = sock:send(interim)
        if sent ~= #interim then return self:_abortBody() end
    end
    if length == 0 then self:_completeBody() end
end

function WebServer:_serve(sock, route, req)
    local ok, status, ctype, body = pcall(route.handler, req)
    if not ok then logWarn("handler failed:", status) end
    if not ok or type(status) ~= "number" or status < 100 or status > 599 then
        status, ctype, body = 500, nil, nil
    end
    if body ~= nil then body = tostring(body) end
    self:_respond(sock, status, ctype, body)
end

-- Bodies -------------------------------------------------------------------

-- Reads body chunks while full ones keep coming, within this tick's byte and
-- time budget, so a fast link is not held to one 64 KB read per tick.
function WebServer:_readBody(t)
    local got0, start = self.active.got, now()
    while self:_readBodyOnce(t) == "more" do
        local a = self.active
        if not a or a.got - got0 >= L.tick_bytes or now() - start >= L.tick_time then return end
    end
end

-- One read. Returns "more" when a full read came back and body remains.
function WebServer:_readBodyOnce(t)
    local a = self.active
    local want = math.min(L.read_size, a.total - a.got)
    local data, err, partial = a.sock:receive(want)
    local chunk = data or partial
    if chunk and #chunk > 0 then
        a.last = t
        a.got = a.got + #chunk
        if a.file then
            local ok, werr = a.file:write(chunk)
            if not ok then
                logWarn("write failed:", werr)
                local sock = a.sock
                a.sock = nil
                self:_abortBody()
                return self:_respond(sock, 500, nil, nil, true)
            end
        else
            a.chunks[#a.chunks + 1] = chunk
        end
    end
    if a.got >= a.total then return self:_completeBody() end
    if (err and err ~= "timeout") or t - a.last > L.body_timeout then
        return self:_abortBody()
    end
    if data then return "more" end
end

function WebServer:_completeBody()
    local a = self.active
    self.active = nil
    local req = a.req
    req.length = a.total
    if a.file then
        -- Timed: on some e-reader storage the close waits for the data to
        -- reach flash, seconds for a big upload.
        local t0 = now()
        a.file:close()
        local dt = now() - t0
        if dt > 0.5 then logWarn(string.format("closing the upload took %d ms", math.floor(dt * 1000))) end
        req.body_file = a.path
    else
        req.body = table.concat(a.chunks)
    end
    self:_serve(a.sock, a.route, req)
end

-- Drops the streaming request: closes the connection and removes the part file.
function WebServer:_abortBody()
    local a = self.active
    self.active = nil
    if not a then return end
    if a.file then
        pcall(a.file.close, a.file)
        os.remove(a.path)
    end
    closeSock(a.sock)
end

-- Responses ------------------------------------------------------------------

-- Pushes out as much of o as the socket takes now. True when finished (sent
-- or the peer is gone), false when the rest must wait for a later tick.
local function sendSome(o, t)
    while o.i <= #o.out do
        local last, err, partial_last = o.sock:send(o.out, o.i)
        if last then
            o.i = last + 1
            o.last = t
        else
            if partial_last and partial_last >= o.i then
                o.i = partial_last + 1
                o.last = t
            end
            if err ~= "timeout" then
                o.dead = true
                return true
            end
            return false
        end
    end
    return true
end

function WebServer:_finish(o)
    if o.linger and not o.dead then
        if o.sock.shutdown then pcall(o.sock.shutdown, o.sock, "send") end
        if #self.lingering >= L.linger then
            closeSock(table.remove(self.lingering, 1).sock)
        end
        self.lingering[#self.lingering + 1] = { sock = o.sock, start = now(), bytes = 0 }
    else
        closeSock(o.sock)
    end
end

function WebServer:_respond(sock, status, ctype, body, linger)
    if body == nil then
        body = (REASONS[status] or "Error") .. "\n"
        ctype = "text/plain; charset=utf-8"
    end
    local t = now()
    local o = { sock = sock, out = buildResponse(status, ctype, body, self.opts.csp), i = 1, last = t, linger = linger }
    if sendSome(o, t) or not self.running then
        self:_finish(o)
        return
    end
    if #self.outgoing >= L.outgoing then
        closeSock(table.remove(self.outgoing, 1).sock)
    end
    self.outgoing[#self.outgoing + 1] = o
end

function WebServer:_flush(t)
    local i = 1
    while i <= #self.outgoing do
        local o = self.outgoing[i]
        if sendSome(o, t) then
            table.remove(self.outgoing, i)
            self:_finish(o)
        elseif t - o.last > L.send_timeout then
            table.remove(self.outgoing, i)
            closeSock(o.sock)
        else
            i = i + 1
        end
    end
end

function WebServer:_drain(t)
    local i = 1
    while i <= #self.lingering do
        local g = self.lingering[i]
        local done = false
        for _ = 1, 4 do
            local data, err, partial = g.sock:receive(L.read_size)
            g.bytes = g.bytes + #(data or partial or "")
            if not data then
                done = err ~= "timeout"
                break
            end
        end
        if done or t - g.start > L.linger_time or g.bytes > L.linger_bytes then
            closeSock(g.sock)
            table.remove(self.lingering, i)
        else
            i = i + 1
        end
    end
end

return WebServer
