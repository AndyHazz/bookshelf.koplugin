--[[
bookshelf_mangadex_net.lua -- talking to MangaDex. Blocking, so it only ever
runs inside a forked child (lib/bookshelf_mangadex_jobs), never on the UI
loop.

MangaDex's rules for clients, all kept here:
  * a User-Agent that says who we are, never a browser's; no Via header;
  * HTTPS only (_request refuses anything else);
  * about 5 requests a second to api.mangadex.org, so this keeps to 4 in
    ALL (every child process shares one budget through a locked file, see
    pace()), and an answer of 429 holds every process back until
    X-RateLimit-Retry-After (MangaDex applies it to all of *.mangadex.org,
    and carrying on earns an IP ban);
  * a 403 that is not an API error is that ban: nothing is asked for
    BAN_HOLD_S (banned());
  * /at-home/server 40 times a minute: paceAtHome() keeps under it;
  * cover images (uploads.mangadex.org) at most 4 a second in all, the same
    way (paceLight()), and never inside a hold;
  * the Authorization header goes to api.mangadex.org only: never to an image
    server, never to the @Home report endpoint;
  * every image fetched from a MangaDex@Home node is reported, success or
    not (report()).

LuaSocket first; curl when LuaSocket cannot be used (M.transport = "curl"),
as the shared JSON helper does for builds whose LuaSocket SSL crashes. In a
fork a crash only loses the child, and the jobs module then switches the
transport for the rest of the session.
]]

local M = {}

M.transport = "socket"
-- userAgent() -> "Bookshelf/6.6.1 (KOReader plugin; MangaDex shelves)":
-- who we are and which version, read once from the plugin's _meta.lua.
-- M.user_agent, when set, is sent instead.
M.user_agent = nil
local _ua
function M.userAgent()
    if M.user_agent then return M.user_agent end
    if not _ua then
        local version
        pcall(function()
            local src = debug.getinfo(1, "S").source:match("^@(.*)$") or ""
            local dir = src:match("^(.*)/lib/[^/]+$") or "."
            local meta = dofile(dir .. "/_meta.lua")
            if type(meta) == "table" and type(meta.version) == "string" then version = meta.version end
        end)
        _ua = "Bookshelf/" .. (version or "unknown") .. " (KOReader plugin; MangaDex shelves)"
    end
    return _ua
end
M.MIN_GAP_S = 0.25           -- 4 requests a second to the API, all processes
M.COVER_GAP_S = 0.25         -- 4 cover images a second (uploads.mangadex.org), all processes
-- The shared budget's file (set by the jobs module in each child); without
-- it a process paces itself alone (tests, a missing cache folder).
M.pace_file = nil
M.BLOCK_TIMEOUT, M.TOTAL_TIMEOUT = 15, 60
M.IMAGE_TOTAL_TIMEOUT = 90

local function now()
    local ok, socket = pcall(require, "socket")
    if ok and socket.gettime then return socket.gettime() end
    return os.time()
end
M._now = now

function M._sleep(s)
    if s <= 0 then return end
    local ok, socket = pcall(require, "socket")
    if ok and socket.sleep then socket.sleep(s) return end
    local ok2, ffiutil = pcall(require, "ffi/util")
    if ok2 and ffiutil.usleep then ffiutil.usleep(math.floor(s * 1e6)) end
end

-- withPaceFile(fn) -> fn(fh) under an exclusive lock on the shared file, or
-- false when there is none to use. The file holds one number: the earliest
-- time the next API request may go.
-- `path` names another such file (the at-home budget's).
local function withPaceFile(fn, path)
    path = path or M.pace_file
    if not path then return false end
    local ok_l, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok_l and lfs and lfs.lock) then return false end
    local fh = io.open(path, "r+") or io.open(path, "w+")
    if not fh then return false end
    local locked = false
    for _i = 1, 250 do
        if lfs.lock(fh, "w") then locked = true break end
        M._sleep(0.02)
    end
    fh:seek("set")
    local next_t = tonumber(fh:read("*l") or "") or 0
    local new_t, ret = fn(next_t)
    if new_t then
        fh:seek("set")
        fh:write(string.format("%017.3f\n", new_t))
        fh:flush()
    end
    if locked then pcall(lfs.unlock, fh) end
    fh:close()
    return true, ret
end

local _last_api = 0
-- pace() -- wait for this request's turn in the shared budget. The slot is
-- taken under the lock and slept for outside it, so one process waiting
-- never holds the others.
local function pace()
    local now = M._now()
    local used, wait = withPaceFile(function(next_t)
        local start = math.max(now, next_t)
        return start + M.MIN_GAP_S, start - now
    end)
    if not used then
        wait = _last_api + M.MIN_GAP_S - now
        _last_api = math.max(now, _last_api + M.MIN_GAP_S)
    end
    if wait and wait > 0 then M._sleep(wait) end
end
M._pace = pace

-- paceAtHome() -- GET /at-home/server/{id} is allowed 40 times a minute:
-- every call, in every process, at least AT_HOME_GAP_S after the last
-- (37.5 a minute at most), through a file of its own beside the pace file.
M.AT_HOME_GAP_S = 1.6
local _last_at_home = 0
local function paceAtHome()
    local now = M._now()
    local file = M.pace_file and (M.pace_file .. ".at-home")
    local used, wait = withPaceFile(function(next_t)
        local start = math.max(now, next_t)
        return start + M.AT_HOME_GAP_S, start - now
    end, file)
    if not used then
        local start = math.max(now, _last_at_home + M.AT_HOME_GAP_S)
        wait, _last_at_home = start - now, start
    end
    if wait and wait > 0 then M._sleep(wait) end
end

-- paceLight() -- a cover image: every one, in every process, at least
-- COVER_GAP_S after the last, through a file of its own beside the pace
-- file (as paceAtHome()), and never inside a hold on the API's.
local _last_light = 0
local function paceLight()
    local now = M._now()
    local _u, held = withPaceFile(function(next_t) return nil, next_t - now end)
    local earliest = now + math.max(0, held or 0)
    local file = M.pace_file and (M.pace_file .. ".covers")
    local used, wait = withPaceFile(function(next_t)
        local start = math.max(earliest, next_t)
        return start + M.COVER_GAP_S, start - now
    end, file)
    if not used then
        local start = math.max(earliest, _last_light + M.COVER_GAP_S)
        wait, _last_light = start - now, start
    end
    if wait and wait > 0 then M._sleep(wait) end
end

-- A 403 that is not one of the API's own error answers is an IP ban
-- (MangaDex bans an address that carries on past a 429): nothing is asked
-- for BAN_HOLD_S. While a hold that long is on, requests fail at once rather
-- than sleep it out; BAN_FAIL_S is longer than any 429 window (retryAfter
-- caps those at 120 s), so only a ban does that.
M.BAN_HOLD_S = 600
M.BAN_FAIL_S = 125

-- heldFor() -> seconds until the next API request may go, all processes.
local function heldFor()
    local now = M._now()
    local used, left = withPaceFile(function(next_t) return nil, next_t - now end)
    if not used then left = _last_api - now end
    return left or 0
end
M._heldFor = heldFor
local function banned() return heldFor() > M.BAN_FAIL_S end

-- holdOff(seconds) -- MangaDex said 429: nobody asks again before then.
function M.holdOff(seconds)
    local until_t = M._now() + seconds
    local used = withPaceFile(function(next_t) return math.max(next_t, until_t) end)
    if not used then _last_api = math.max(_last_api, until_t) end
end

local function decode(body)
    if type(body) ~= "string" or body == "" then return nil end
    local ok_r, rapidjson = pcall(require, "rapidjson")
    if ok_r and rapidjson and rapidjson.decode then
        local ok, data = pcall(rapidjson.decode, body)
        if ok and type(data) == "table" then return data end
    end
    local ok_j, json = pcall(require, "json")
    if ok_j and json and json.decode then
        local ok, data = pcall(json.decode, body)
        if ok and type(data) == "table" then return data end
    end
    return nil
end
M.decode = decode

local function encodeJSON(t)
    local ok_r, rapidjson = pcall(require, "rapidjson")
    if ok_r and rapidjson and rapidjson.encode then return rapidjson.encode(t) end
    return require("json").encode(t)
end
M.encodeJSON = encodeJSON

local function header(h, name)
    if type(h) ~= "table" then return nil end
    local want = name:lower()
    for k, v in pairs(h) do
        if type(k) == "string" and k:lower() == want then return v end
    end
end
M.header = header

-- ── transports ────────────────────────────────────────────────────────────
-- _request{ url, method, headers, body, file, total_timeout }
--   -> code (number or nil), headers (table), body (string or nil), err
-- With `file` the body is written there (and body is nil).

local function socketRequest(req)
    local ok_req, http, ltn12, socket, socketutil = pcall(function()
        return require("socket.http"), require("ltn12"), require("socket"), require("socketutil")
    end)
    if not ok_req then return nil, {}, nil, "socket unavailable" end
    local chunks, fh = {}, nil
    local sink
    if req.file then
        fh = io.open(req.file, "wb")
        if not fh then return nil, {}, nil, "cannot write file" end
        sink = ltn12.sink.file(fh)
    else
        sink = ltn12.sink.table(chunks)
    end
    local headers = { ["User-Agent"] = M.userAgent() }
    for k, v in pairs(req.headers or {}) do headers[k] = v end
    local source
    if req.body then
        headers["Content-Length"] = tostring(#req.body)
        source = ltn12.source.string(req.body)
    end
    local ok, code, resp_headers = pcall(function()
        socketutil:set_timeout(M.BLOCK_TIMEOUT, req.total_timeout or M.TOTAL_TIMEOUT)
        local c, h = socket.skip(1, http.request{
            url = req.url, method = req.method or "GET", headers = headers,
            source = source, sink = sink, redirect = false,
        })
        return c, h
    end)
    pcall(function() socketutil:reset_timeout() end)
    if fh then pcall(function() fh:close() end) end
    if not ok then return nil, {}, nil, tostring(code) end
    if type(code) ~= "number" then return nil, {}, nil, tostring(code) end
    return code, resp_headers or {}, (not req.file) and table.concat(chunks) or nil
end

local function curlRequest(req)
    local Http = require("lib/bookshelf_http")
    local q = Http.shellQuote
    local hdr_file = os.tmpname()
    local args = { "curl -s -g -D", q(hdr_file), "--connect-timeout",
                   tostring(math.min(10, req.total_timeout or 10)), "--max-time",
                   tostring(req.total_timeout or M.TOTAL_TIMEOUT),
                   "-X", q(req.method or "GET"), "-H", q("User-Agent: " .. M.userAgent()) }
    for k, v in pairs(req.headers or {}) do
        args[#args + 1] = "-H"; args[#args + 1] = q(k .. ": " .. v)
    end
    local body_file
    if req.body then
        body_file = os.tmpname()
        local f = io.open(body_file, "wb")
        if f then f:write(req.body) f:close() end
        args[#args + 1] = "--data-binary"; args[#args + 1] = q("@" .. body_file)
    end
    if req.file then args[#args + 1] = "-o"; args[#args + 1] = q(req.file) end
    -- https only, and the URL after "--": a server-given address (an image
    -- server's baseUrl) can never be read as an option or a file:// path.
    args[#args + 1] = "--proto =https --"
    args[#args + 1] = q(req.url)
    local p = io.popen(table.concat(args, " "))
    local body = p and p:read("*a") or nil
    if p then p:close() end
    if body_file then os.remove(body_file) end
    local headers, code = {}, nil
    local hf = io.open(hdr_file, "rb")
    if hf then
        for line in hf:lines() do
            local c = line:match("^HTTP/%S+%s+(%d+)")
            if c then code = tonumber(c); headers = {} end
            local k, v = line:match("^([^:]+):%s*(.-)%s*$")
            if k and not c then headers[k:lower()] = v end
        end
        hf:close()
    end
    os.remove(hdr_file)
    if not code then return nil, {}, nil, "curl failed" end
    return code, headers, (not req.file) and body or nil
end

function M._request(req)
    -- HTTPS only, whichever leg: every MangaDex address is https, and a
    -- server-given one (an image node's baseUrl) that is not is never asked.
    if type(req.url) ~= "string" or not req.url:find("^https://") then
        return nil, {}, nil, "not https"
    end
    if M.transport == "curl" then return curlRequest(req) end
    return socketRequest(req)
end

-- ── API calls ─────────────────────────────────────────────────────────────

-- retryAfter(headers) -> seconds to wait after a 429 (the header is a UNIX
-- time for the end of the window), at least 1 and at most 120.
function M.retryAfter(headers, t)
    local at = tonumber(header(headers, "X-RateLimit-Retry-After") or "")
    local wait = at and (at - (t or os.time())) or 10
    if wait < 1 then wait = 1 end
    if wait > 120 then wait = 120 end
    return wait
end

-- api(url, opts) -> data, err, code, detail
--   opts.token   Bearer token (api.mangadex.org only)
--   opts.method, opts.json (table body), opts.form (string body)
-- err is "ratelimited", "auth", "offline", "not_found", the API's own error
-- text, or "http <code>". A 429 waits out the window once and tries again,
-- so a page of covers or a long feed survives a brief burst. detail is the
-- transport's error when offline, else MangaDex's X-Request-ID on a refusal
-- (what MangaDex asks for in a bug report).
function M.api(url, opts)
    opts = opts or {}
    local tries = 0
    while true do
        tries = tries + 1
        -- Held off after an IP ban: nothing is sent, so there is no status
        -- (and nothing for a refusal note to report, work.lua).
        if banned() then return nil, "forbidden" end
        if url:find("/at%-home/server/") then paceAtHome() end
        pace()
        local headers = { ["Accept"] = "application/json" }
        local body
        if opts.token and url:find("^https://api%.mangadex%.org/") then
            headers["Authorization"] = "Bearer " .. opts.token
        end
        if opts.json then
            body = encodeJSON(opts.json)
            headers["Content-Type"] = "application/json"
        elseif opts.form then
            body = opts.form
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        end
        local code, resp_headers, text, err = M._request{
            url = url, method = opts.method or (body and "POST" or "GET"),
            headers = headers, body = body,
        }
        if not code then return nil, "offline", nil, err end
        local rid = header(resp_headers, "X-Request-ID")
        if code == 429 then
            local wait = M.retryAfter(resp_headers)
            M.holdOff(wait)
            if tries >= 2 or wait > 30 then return nil, "ratelimited", code, rid end
        else
            local data = decode(text)
            if code == 200 or code == 201 or code == 204 then
                if code == 204 then return {}, nil, code end
                if not data then return nil, "bad_response", code, rid end
                local why = require("lib/bookshelf_mangadex_api").errorOf(data)
                if why then return nil, why, code, rid end
                return data, nil, code
            end
            -- 401 is a sign-in MangaDex no longer takes. A 403 is not: it is
            -- also what a temporary IP ban looks like, and treating that as
            -- a bad sign-in would sign the reader out for nothing.
            if code == 401 and opts.token then return nil, "auth", code, rid end
            if code == 403 and not (data and data.result == "error") then M.holdOff(M.BAN_HOLD_S) end
            if code == 401 or code == 403 then return nil, "forbidden", code, rid end
            if code == 404 then return nil, "not_found", code, rid end
            local why = data and require("lib/bookshelf_mangadex_api").errorOf(data)
            return nil, why or ("http " .. code), code, rid
        end
    end
end

-- b64url(s) -> the bytes a JWT part encodes (base64url, no padding), or nil.
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
local B64_VAL
local function b64url(s)
    if not B64_VAL then
        B64_VAL = {}
        for i = 1, 64 do B64_VAL[B64:sub(i, i)] = i - 1 end
    end
    local out, bits, nbits = {}, 0, 0
    for i = 1, #s do
        local v = B64_VAL[s:sub(i, i)]
        if not v then return nil end
        bits, nbits = bits * 64 + v, nbits + 6
        if nbits >= 8 then
            nbits = nbits - 8
            local p = 2 ^ nbits
            out[#out + 1] = string.char(math.floor(bits / p) % 256)
            bits = bits % p
        end
    end
    return table.concat(out)
end

local UUID = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"

-- tokenShape(tok) -> what an access token's claims look like, for a log line
-- a reader can share: is `sub` there and a UUID (MangaDex's user ids are),
-- and is `auth_time` there. Never a claim's value, the token or its
-- signature: a sub that is not a UUID is said only by its prefix ("f:" is a
-- federated Keycloak user). For comparison, a token MangaDex took on 6 Dec
-- 2026 read "typ Bearer, sub uuid, auth_time missing" (maintainer's PW5).
-- Issue 642: MangaDex refused its own token with "Invalid token sub format".
function M.tokenShape(tok)
    if type(tok) ~= "string" then return "token: none" end
    local part = tok:match("^[%w%-_]+%.([%w%-_]+)%.")
    local raw = part and b64url(part)
    local claims = raw and decode(raw)
    if type(claims) ~= "table" then return "token: unreadable" end
    local sub, kind = claims.sub, nil
    if sub == nil then kind = "missing"
    elseif type(sub) ~= "string" then kind = "not text"
    elseif sub == "" then kind = "empty"
    elseif sub:match(UUID) then kind = "uuid"
    else
        local prefix = sub:match("^(%a%a?%a?:)")
        kind = prefix and ("other (" .. prefix .. ")") or "other"
    end
    local typ = type(claims.typ) == "string" and claims.typ:match("^%a+$") and #claims.typ <= 12
                and ("typ " .. claims.typ .. ", ") or ""
    return "token: " .. typ .. "sub " .. kind .. ", auth_time "
           .. (claims.auth_time ~= nil and "present" or "missing")
end

-- token(fields) -> data, err. The sign-in server (auth.mangadex.org) takes a
-- form, not JSON. `fields` is a list of {key, value}.
function M.token(fields)
    local A = require("lib/bookshelf_mangadex_api")
    local parts = {}
    for _i, kv in ipairs(fields) do
        parts[#parts + 1] = A.urlEncode(kv[1]) .. "=" .. A.urlEncode(kv[2])
    end
    if banned() then return nil, "forbidden" end
    pace()
    local code, resp_headers, text = M._request{
        url = A.AUTH, method = "POST", body = table.concat(parts, "&"),
        headers = { ["Content-Type"] = "application/x-www-form-urlencoded",
                    ["Accept"] = "application/json" },
    }
    if not code then return nil, "offline" end
    if code == 429 then M.holdOff(M.retryAfter(resp_headers)) return nil, "ratelimited" end
    local data = decode(text)
    if code == 200 and data and type(data.access_token) == "string" then return data end
    if code == 400 or code == 401 then return nil, "auth" end
    return nil, "http " .. tostring(code)
end

-- fetchFile(url, path, opts) -> ok, info
-- info = { bytes, ms, cached, code, err }. Written to path..".part" and
-- renamed, so a half-fetched file never looks finished. Never sends the
-- Authorization header.
function M.fetchFile(url, path, opts)
    opts = opts or {}
    if banned() then return false, { err = "forbidden", bytes = 0, ms = 0 } end
    if opts.light then paceLight() end
    local tmp = path .. ".part"
    local t0 = M._now()
    local code, headers, _b, err = M._request{
        url = url, file = tmp, total_timeout = opts.total_timeout or M.IMAGE_TOTAL_TIMEOUT,
    }
    local ms = math.floor((M._now() - t0) * 1000 + 0.5)
    local info = { ms = ms, code = code, err = err, bytes = 0,
                   cached = tostring(header(headers, "X-Cache") or ""):sub(1, 3) == "HIT" }
    local f = io.open(tmp, "rb")
    if f then info.bytes = f:seek("end") or 0; f:close() end
    if code ~= 200 or info.bytes == 0 then
        os.remove(tmp)
        info.err = info.err or ("http " .. tostring(code))
        if code == 429 then
            info.err = "ratelimited"
            M.holdOff(M.retryAfter(headers))
        end
        return false, info
    end
    os.remove(path)
    if not os.rename(tmp, path) then
        os.remove(tmp)
        info.err = "rename failed"
        return false, info
    end
    return true, info
end

-- report(url, ok, info) -> sends one MangaDex@Home report. Best effort: a
-- failed report is not a failed page. A short timeout, and after
-- REPORT_GIVE_UP failures in a row this process stops reporting: the report
-- server has been seen hanging for 20 s and answering 522, and waiting on
-- it made every page of a chapter take 20 s.
-- A failed fetch is always reported (it is the report MangaDex most needs);
-- while the report server is failing, successes are tried only every
-- REPORT_RETRY_EVERY pages.
M.REPORT_TIMEOUT, M.REPORT_GIVE_UP, M.REPORT_RETRY_EVERY = 3, 2, 10
local _report_fails, _report_skipped = 0, 0
function M.report(url, ok, info)
    if ok and _report_fails >= M.REPORT_GIVE_UP then
        _report_skipped = _report_skipped + 1
        if _report_skipped % M.REPORT_RETRY_EVERY ~= 0 then return false end
    end
    local A = require("lib/bookshelf_mangadex_api")
    local body = encodeJSON{
        url = url, success = ok and true or false,
        cached = info and info.cached and true or false,
        bytes = ok and info and info.bytes or 0,
        duration = info and info.ms or 0,
    }
    local saved = M.BLOCK_TIMEOUT
    M.BLOCK_TIMEOUT = M.REPORT_TIMEOUT
    local okc, code = pcall(M._request, {
        url = A.REPORT, method = "POST", body = body, total_timeout = M.REPORT_TIMEOUT,
        headers = { ["Content-Type"] = "application/json" },
    })
    M.BLOCK_TIMEOUT = saved
    if okc and type(code) == "number" and code >= 200 and code < 300 then
        _report_fails = 0
        return true
    end
    _report_fails = _report_fails + 1
    return false
end
function M._resetReports() _report_fails, _report_skipped = 0, 0 end
-- Tests: forget this process's own pacing (another process starts with none).
function M._resetHolds() _last_api, _last_light, _last_at_home = 0, 0, 0 end

return M
