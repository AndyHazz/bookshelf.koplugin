-- Headless tests for issue 642: MangaDex handed out a token at sign-in and
-- its own API then refused it ("Invalid token sub format"). Bookshelf showed
-- the reader as signed in, every shelf failed, and crash.log had nothing.
--
-- Now:
--   * sign-in checks the token with /user/me and fails, with MangaDex's
--     reason, only on a definite refusal (a 403 may be an IP ban, a 5xx or
--     no answer passing trouble: those keep the sign-in as before);
--   * a signed-in call MangaDex refuses leaves one line for crash.log, via
--     the UI process: the endpoint (ids masked), MangaDex's reason, the HTTP
--     status, its request id, and the token's SHAPE (is `sub` there and a
--     UUID, is `auth_time`), never the token or any claim's value.
package.path = "./?.lua;./?/init.lua;" .. package.path

local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

local warned = {}
package.loaded["logger"] = { warn = function(...) warned[#warned + 1] = table.concat({ ... }, " ") end,
                             info = function() end, dbg = function() end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }

-- ── Net.tokenShape, on tokens built here ──────────────────────────────────

-- base64url without padding, as a JWT carries its parts.
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
local function b64url(s)
    local out = {}
    for i = 1, #s, 3 do
        local a, b, c = s:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local chars = 2 + (b and 1 or 0) + (c and 1 or 0)
        for k = 1, chars do
            local v = math.floor(n / 2 ^ (6 * (4 - k))) % 64
            out[#out + 1] = B64:sub(v + 1, v + 1)
        end
    end
    return table.concat(out)
end
-- The claims each payload decodes to: the JSON decoder is a stand-in that
-- knows only these strings, so a decode of the wrong bytes finds nothing.
local PAYLOADS = {}
local function jwt(json, claims)
    PAYLOADS[json] = claims
    return b64url('{"alg":"RS256"}') .. "." .. b64url(json) .. "." .. "c2lnbmF0dXJl"
end
package.loaded["json"] = {
    decode = function(s)
        if PAYLOADS[s] then return PAYLOADS[s] end
        if s:find('^{"result":"error"') then
            return { result = "error", errors = { { status = 400, title = "Bad Request",
                                                    detail = "Invalid token sub format" } } }
        end
        error("not JSON")
    end,
    encode = function() return "{}" end,
}

local Net = require("lib/bookshelf_mangadex_net")

t.test("tokenShape: a UUID sub and auth_time", function()
    local tok = jwt('{"sub":"0d1e2f3a-4b5c-6d7e-8f90-a1b2c3d4e5f6","auth_time":1,"typ":"Bearer"}',
        { sub = "0d1e2f3a-4b5c-6d7e-8f90-a1b2c3d4e5f6", auth_time = 1, typ = "Bearer" })
    eq(Net.tokenShape(tok), "token: typ Bearer, sub uuid, auth_time present")
end)

t.test("tokenShape: no sub", function()
    local tok = jwt('{"typ":"Bearer"}', { typ = "Bearer" })
    eq(Net.tokenShape(tok), "token: typ Bearer, sub missing, auth_time missing")
end)

t.test("tokenShape: a sub that is not a UUID says only its prefix", function()
    local tok = jwt('{"sub":"f:abc123:someone","auth_time":5}', { sub = "f:abc123:someone", auth_time = 5 })
    local shape = Net.tokenShape(tok)
    eq(shape, "token: sub other (f:), auth_time present")
    assert(not shape:find("someone", 1, true) and not shape:find("abc123", 1, true), "a claim's value was logged")
    tok = jwt('{"sub":"someone"}', { sub = "someone" })
    eq(Net.tokenShape(tok), "token: sub other, auth_time missing")
    tok = jwt('{"sub":""}', { sub = "" })
    eq(Net.tokenShape(tok), "token: sub empty, auth_time missing")
end)

t.test("tokenShape: a federated sub with a UUID inside is still not a UUID", function()
    -- Keycloak's federated users: f:<component uuid>:<external id>.
    local sub = "f:4a6c1e2b-8d3f-4b5a-9c7e-0d1f2a3b4c5d:1234567"
    local tok = jwt('{"sub":"' .. sub .. '","auth_time":5}', { sub = sub, auth_time = 5 })
    local shape = Net.tokenShape(tok)
    eq(shape, "token: sub other (f:), auth_time present")
    assert(not shape:find("4a6c1e2b", 1, true) and not shape:find("1234567", 1, true), "a claim's value was logged")
    -- ...and one whose external id is a UUID itself, at the end.
    sub = "f:4a6c1e2b-8d3f-4b5a-9c7e-0d1f2a3b4c5d:0d1e2f3a-4b5c-6d7e-8f90-a1b2c3d4e5f6"
    tok = jwt('{"sub":"' .. sub .. '"}', { sub = sub })
    eq(Net.tokenShape(tok), "token: sub other (f:), auth_time missing")
end)

t.test("tokenShape: base64url's own characters ('-' and '_') decode", function()
    -- A name with characters whose encoding needs them.
    local json = '{"sub":"0d1e2f3a-4b5c-6d7e-8f90-a1b2c3d4e5f6","name":"\195\191\195\191>>??~~","auth_time":1}'
    json = json:gsub("\\(%d+)", function(d) return string.char(tonumber(d)) end)
    local tok = jwt(json, { sub = "0d1e2f3a-4b5c-6d7e-8f90-a1b2c3d4e5f6", auth_time = 1 })
    local part = tok:match("^[^.]+%.([^.]+)%.")
    assert(part:find("[-_]"), "the test token has no '-' or '_' to decode: " .. part)
    eq(Net.tokenShape(tok), "token: sub uuid, auth_time present")
end)

t.test("tokenShape: no token, or one that is not a JWT", function()
    eq(Net.tokenShape(nil), "token: none")
    eq(Net.tokenShape("not-a-jwt"), "token: unreadable")
    eq(Net.tokenShape("a.%%%.c"), "token: unreadable")
end)

-- ── Work: sign-in and signed-in calls, against a stand-in Net ─────────────

local Work = require("lib/bookshelf_mangadex_work")
local A = require("lib/bookshelf_mangadex_api")

-- Every Net.api answer, by path: { data, err, code, request_id }.
local answers, asked
local real_api, real_token = Net.api, Net.token
local GOOD = jwt('{"sub":"0d1e2f3a-4b5c-6d7e-8f90-a1b2c3d4e5f6","auth_time":1}',
    { sub = "0d1e2f3a-4b5c-6d7e-8f90-a1b2c3d4e5f6", auth_time = 1 })
local SUBLESS = jwt('{"auth_time":2}', { auth_time = 2 })
local function stub(tok, by_path)
    answers, asked = by_path, {}
    Net.token = function() return { access_token = tok, refresh_token = "r", expires_in = 900 } end
    Net.api = function(url, opts)
        local path = url:match("^https://[^/]+(/[^?]*)")
        asked[#asked + 1] = { path = path, token = opts and opts.token }
        local a = answers[path] or { { data = {} } }
        return a[1], a[2], a[3], a[4]
    end
end
local LOGIN = { client_id = "personal-client-x", client_secret = "s", username = "typed", password = "p" }
local function login()
    local args = {}
    for k, v in pairs(LOGIN) do args[k] = v end
    local res, err = Work.login(args)
    return res, err, args
end

t.test("sign-in: /user/me answering MangaDex's own refusal fails the sign-in, with its reason", function()
    stub(SUBLESS, { ["/user/me"] = { nil, "Invalid token sub format", 400, "req-1" } })
    local res, err, args = login()
    eq(res, nil, "signed in with a token MangaDex refuses")
    eq(err, "refused: Invalid token sub format")
    eq(args._diag, "GET /user/me: Invalid token sub format, HTTP 400, request req-1, token: sub missing, auth_time present")
end)

t.test("sign-in: MangaDex's error on a 200 is a refusal as on a 400", function()
    stub(SUBLESS, { ["/user/me"] = { nil, "Invalid token sub format", 200, "req-x" } })
    local res, err = login()
    eq(res, nil)
    eq(err, "refused: Invalid token sub format")
end)

t.test("sign-in: a 401 there is a refusal too, not 'check your details'", function()
    stub(SUBLESS, { ["/user/me"] = { nil, "auth", 401, nil } })
    local res, err = login()
    eq(res, nil)
    eq(err, "refused: HTTP 401", "the details were accepted; the token was not")
end)

t.test("sign-in: a 403, a 5xx, no answer or a page that is not MangaDex's keep the sign-in", function()
    for _i, a in ipairs({
        { nil, "forbidden", 403 },        -- may be an IP ban
        { nil, "http 503", 503 },
        { nil, "Service unavailable", 503 },
        { nil, "offline" },
        { nil, "bad_response", 200 },     -- a captive portal's page, say
        { nil, "http 400", 400 },         -- a 400 that is not MangaDex's JSON
    }) do
        stub(GOOD, { ["/user/me"] = a })
        local res, err = login()
        assert(res and res.auth and res.auth.access == GOOD, "a sign-in was lost to " .. tostring(a[2]))
        eq(err, nil)
        eq(res.username, "typed", "the typed name, as before")
    end
end)

t.test("sign-in: a token MangaDex takes signs in under the account's own name", function()
    stub(GOOD, { ["/user/me"] = { { data = { attributes = { username = "RealName" } } } } })
    local res, err, args = login()
    eq(err, nil); eq(res.username, "RealName")
    eq(args._diag, nil, "a sign-in that worked left a note")
end)

t.test("a signed-in list MangaDex refuses leaves a note: endpoint, reason, status, request id, token shape", function()
    stub(SUBLESS, { ["/user/follows/manga"] = { nil, "Invalid token sub format", 400, "req-2" } })
    local args = { source = { list = "follows" },
                   auth = { client_id = "c", client_secret = "s", refresh = "r", access = SUBLESS, access_exp = os.time() + 600 } }
    local res, err = Work.list(args)
    eq(res, nil); eq(err, "Invalid token sub format")
    eq(args._diag, "GET /user/follows/manga: Invalid token sub format, HTTP 400, request req-2, token: sub missing, auth_time present")
end)

t.test("the note masks ids in the path, and passing trouble leaves none", function()
    local id = "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d"
    stub(GOOD, { ["/manga/" .. id .. "/status"] = { nil, "Invalid token sub format", 400, "req-3" } })
    local args = { manga_id = id, status = "reading",
                   auth = { client_id = "c", client_secret = "s", refresh = "r", access = GOOD, access_exp = os.time() + 600 } }
    Work.set_status(args)
    eq(args._diag, "POST /manga/:id/status: Invalid token sub format, HTTP 400, request req-3, token: sub uuid, auth_time present")
    assert(not args._diag:find(id, 1, true), "a title's id was logged")
    for _i, why in ipairs({ "offline", "ratelimited", "not_found" }) do
        stub(GOOD, { ["/manga/" .. id .. "/status"] = { nil, why } })
        args = { manga_id = id, status = "reading",
                 auth = { client_id = "c", client_secret = "s", refresh = "r", access = GOOD, access_exp = os.time() + 600 } }
        Work.set_status(args)
        eq(args._diag, nil, why .. " left a note")
    end
end)

-- Answers in order, one a call, whatever the path.
local function stubSeq(tok, seq)
    local n = 0
    asked = {}
    Net.token = function() return { access_token = tok, refresh_token = "r", expires_in = 900 } end
    Net.api = function(url, opts)
        n = n + 1
        asked[#asked + 1] = { path = url:match("^https://[^/]+(/[^?]*)"), token = opts and opts.token }
        local a = seq[math.min(n, #seq)]
        return a[1], a[2], a[3], a[4]
    end
end
local function followsArgs()
    return { source = { list = "follows" },
             auth = { client_id = "c", client_secret = "s", refresh = "r", access = GOOD, access_exp = os.time() + 600 } }
end
local EMPTY_PAGE = { result = "ok", data = {}, total = 0, limit = 100, offset = 0 }

t.test("a 401 put right by a refresh leaves no note", function()
    stubSeq(GOOD, { { nil, "auth", 401, "r1" }, { EMPTY_PAGE } })
    local args = followsArgs()
    local res, err = Work.list(args)
    assert(res and not err, tostring(err))
    eq(#asked, 2, "not retried after the refresh")
    eq(args._diag, nil, "a refusal the refresh put right was logged")
end)

t.test("after a refresh, the note is the second answer's", function()
    stubSeq(SUBLESS, { { nil, "auth", 401, "r1" }, { nil, "Invalid token sub format", 400, "r2" } })
    local args = followsArgs()
    Work.list(args)
    eq(args._diag, "GET /user/follows/manga: Invalid token sub format, HTTP 400, request r2, token: sub missing, auth_time present")
end)

t.test("a token refused even after a refresh, or a 403, leaves a note", function()
    stubSeq(SUBLESS, { { nil, "auth", 401, "r1" }, { nil, "auth", 401, "r2" } })
    local args = followsArgs()
    Work.list(args)
    eq(args._diag, "GET /user/follows/manga: auth, HTTP 401, request r2, token: sub missing, auth_time present")
    stubSeq(GOOD, { { nil, "forbidden", 403, "r4" } })
    args = followsArgs()
    Work.list(args)
    eq(args._diag, "GET /user/follows/manga: forbidden, HTTP 403, request r4, token: sub uuid, auth_time present")
end)

t.test("the hold after an IP ban sends nothing, so it leaves no note", function()
    stubSeq(GOOD, { { nil, "forbidden" } })   -- Net.api's hold: no status
    local args = followsArgs()
    local _r, err = Work.list(args)
    eq(err, "forbidden")
    eq(args._diag, nil, "a request never sent was logged as refused")
end)

Net.api, Net.token = real_api, real_token

-- ── Net.api hands back MangaDex's request id on a failure ─────────────────

t.test("Net.api: a refused call returns MangaDex's X-Request-ID with its status", function()
    package.loaded["socketutil"] = { set_timeout = function() end, reset_timeout = function() end }
    package.loaded["socket"] = { skip = function(_n, ...) return select(2, ...) end, gettime = function() return os.time() end }
    package.loaded["ltn12"] = {
        sink = { table = function(tb) return function(chunk) if chunk then tb[#tb + 1] = chunk end return 1 end end },
        source = { string = function(s) return function() local x = s; s = nil; return x end end },
    }
    package.loaded["socket.http"] = { request = function(req)
        if req.sink then req.sink('{"result":"error"}') end
        return 1, 400, { ["x-request-id"] = "req-9" }
    end }
    Net.transport = "socket"
    Net._now = function() return os.time() end
    Net._sleep = function() end
    local data, why, code, rid = Net.api(A.API .. "/user/me", { token = GOOD })
    eq(data, nil); eq(why, "Invalid token sub format"); eq(code, 400); eq(rid, "req-9")
    -- ...and on every other refusal: a 401, a 403 MangaDex explains, its
    -- error on a 200, a 200 that is not JSON.
    for _i, c in ipairs({
        { 401, '{"result":"error"}', "auth" },
        { 403, '{"result":"error"}', "forbidden" },
        { 200, '{"result":"error"}', "Invalid token sub format" },
        { 200, "<html>portal</html>", "bad_response" },
    }) do
        package.loaded["socket.http"] = { request = function(req)
            if req.sink then req.sink(c[2]) end
            return 1, c[1], { ["x-request-id"] = "req-" .. c[1] }
        end }
        local d2, w2, k2, r2 = Net.api(A.API .. "/user/me", { token = GOOD })
        eq(d2, nil); eq(w2, c[3]); eq(k2, c[1]); eq(r2, "req-" .. c[1], c[3] .. " lost its request id")
    end
end)

-- ── Jobs: the note crosses to the UI process and is logged there ──────────

t.test("jobs: a task's note reaches crash.log through the UI process", function()
    local Jobs = require("lib/bookshelf_mangadex_jobs")
    Work.noted = function(args) args._diag = "GET /x: why, HTTP 400, request r, token: none"; return nil, "why" end
    Jobs._reset(); Jobs._inline = true
    warned = {}
    local got
    Jobs.enqueue("meta", { kind = "noted", args = {}, on_done = function(_r, e) got = e end })
    eq(got, "why")
    local hit = false
    for _i, line in ipairs(warned) do
        if line:find("GET /x: why, HTTP 400, request r, token: none", 1, true) then hit = true end
    end
    assert(hit, "the note was not logged: " .. table.concat(warned, " | "))
end)

t.done()
