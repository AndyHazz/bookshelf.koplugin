-- Headless tests for lib/bookshelf_mangadex_net: what goes out to MangaDex
-- and how fast. MangaDex's rules for clients (api.mangadex.org/docs): an
-- honest User-Agent, no Via header, HTTPS only, about 5 requests a second,
-- 40 a minute to /at-home/server, back off on 429, and a 403 that is not an
-- API error is an IP ban: stop asking.
package.path = "./?.lua;./?/init.lua;" .. package.path

local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["lib/bookshelf_i18n"] = { gettext = function(s) return s end }
-- Only the answers these tests give: an "ok", an API error, anything else
-- not JSON.
package.loaded["json"] = {
    decode = function(s)
        if s == '{"result":"ok"}' then return { result = "ok" } end
        if s:find('^{"result":"error"') then
            return { result = "error", errors = { { status = 403, title = "Forbidden", detail = "private" } } }
        end
        error("not JSON")
    end,
    encode = function() return "{}" end,
}

-- LuaSocket stand-ins: each request is recorded, and answered from `answers`
-- (a list of { code, headers, body }), the last one repeating.
local sent, answers = {}, {}
package.loaded["socketutil"] = { set_timeout = function() end, reset_timeout = function() end }
package.loaded["socket"] = {
    skip = function(_n, ...) return select(2, ...) end,
    gettime = function() return os.time() end,
}
package.loaded["ltn12"] = {
    sink = { table = function(t) return function(chunk) if chunk then t[#t + 1] = chunk end return 1 end end,
             file = function(fh) return function(chunk) if chunk then fh:write(chunk) end return 1 end end },
    source = { string = function(s) return function() local x = s; s = nil; return x end end },
}
package.loaded["socket.http"] = {
    request = function(req)
        sent[#sent + 1] = req
        local a = answers[math.min(#sent, #answers)] or { 200, {}, "{}" }
        if a[3] and req.sink then req.sink(a[3]) end
        return 1, a[1], a[2] or {}
    end,
}

local Net = require("lib/bookshelf_mangadex_net")
local A = require("lib/bookshelf_mangadex_api")

-- A clock the tests move: sleeping moves it on.
local clock, slept = 1000, 0
Net._now = function() return clock end
Net._sleep = function(s) if s > 0 then clock = clock + s; slept = slept + s end end

local function reset(list)
    sent, answers = {}, list or { { 200, {}, '{"result":"ok"}' } }
    clock, slept = clock + 10000, 0
    Net.transport = "socket"
    Net._resetHolds()
end

local function headerOf(req, name)
    for k, v in pairs(req.headers or {}) do
        if k:lower() == name:lower() then return v end
    end
end

t.test("User-Agent: Bookshelf and its version, a KOReader plugin, not a browser", function()
    reset()
    local meta = dofile("_meta.lua")
    Net.api(A.API .. "/manga")
    local ua = headerOf(sent[1], "User-Agent")
    eq(ua, "Bookshelf/" .. meta.version .. " (KOReader plugin; MangaDex shelves)")
    assert(not ua:find("Mozilla", 1, true))
end)

t.test("no Via header, on any request", function()
    reset()
    Net.api(A.API .. "/manga")
    Net.fetchFile("https://uploads.mangadex.org/covers/x.jpg", os.tmpname(), { light = true })
    for _i, req in ipairs(sent) do eq(headerOf(req, "Via"), nil) end
end)

t.test("the curl leg sends the same User-Agent, HTTPS only, and no Via", function()
    reset()
    local cmd
    local real = io.popen
    io.popen = function(c) cmd = c; return { read = function() return "" end, close = function() end } end
    Net.transport = "curl"
    Net.api(A.API .. "/manga")
    io.popen = real
    assert(cmd:find("User-Agent: " .. Net.userAgent(), 1, true), cmd)
    assert(cmd:find("--proto =https", 1, true), cmd)
    assert(not cmd:find("Via", 1, true), cmd)
end)

t.test("HTTPS only: a plain http address is never asked", function()
    reset()
    local data, err = Net.api("http://api.mangadex.org/manga")
    eq(data, nil)
    eq(err, "offline")
    local ok = Net.fetchFile("http://example.org/page.jpg", os.tmpname())
    eq(ok, false)
    eq(#sent, 0)
end)

t.test("API requests are spaced to 4 a second", function()
    reset()
    for _i = 1, 5 do Net.api(A.API .. "/manga") end
    assert(slept >= 4 * Net.MIN_GAP_S - 1e-6, "slept " .. slept)
    assert(Net.MIN_GAP_S >= 0.2, "at most 5 a second")
end)

t.test("at-home server: spaced to under 40 a minute", function()
    reset()
    for _i = 1, 3 do Net.api(A.atHomeUrl("c1")) end
    assert(Net.AT_HOME_GAP_S * 40 > 60, "the gap keeps under 40 a minute")
    assert(slept >= 2 * Net.AT_HOME_GAP_S - 1e-6, "slept " .. slept)
end)

t.test("at-home server: the gap is shared between processes through a file", function()
    reset()
    local lfs_stub = { lock = function() return true end, unlock = function() end }
    package.loaded["libs/libkoreader-lfs"] = lfs_stub
    Net.pace_file = os.tmpname()
    Net.api(A.atHomeUrl("c1"))
    -- Another process: its own memory, the same file.
    Net._resetHolds()
    local before = slept
    Net.api(A.atHomeUrl("c2"))
    assert(slept - before >= Net.AT_HOME_GAP_S - 1e-6, "waited " .. (slept - before))
    os.remove(Net.pace_file); os.remove(Net.pace_file .. ".at-home")
    Net.pace_file = nil
    package.loaded["libs/libkoreader-lfs"] = nil
end)

local COVER = "https://uploads.mangadex.org/covers/x.jpg"

t.test("cover images are spaced to 4 a second", function()
    reset()
    for _i = 1, 5 do Net.fetchFile(COVER, os.tmpname(), { light = true }) end
    assert(Net.COVER_GAP_S >= 0.25, "at most 4 a second")
    assert(slept >= 4 * Net.COVER_GAP_S - 1e-6, "slept " .. slept)
end)

t.test("cover images: the gap is shared between processes through a file", function()
    reset()
    package.loaded["libs/libkoreader-lfs"] = { lock = function() return true end, unlock = function() end }
    Net.pace_file = os.tmpname()
    Net.fetchFile(COVER, os.tmpname(), { light = true })
    Net._resetHolds()   -- another process: its own memory, the same file
    local before = slept
    Net.fetchFile(COVER, os.tmpname(), { light = true })
    assert(slept - before >= Net.COVER_GAP_S - 1e-6, "waited " .. (slept - before))
    os.remove(Net.pace_file); os.remove(Net.pace_file .. ".covers")
    Net.pace_file = nil
    package.loaded["libs/libkoreader-lfs"] = nil
end)

t.test("429: waits out MangaDex's window, tries once more", function()
    reset({ { 429, { ["x-ratelimit-retry-after"] = tostring(os.time() + 5) }, "" },
            { 200, {}, '{"result":"ok"}' } })
    local data = Net.api(A.API .. "/manga")
    assert(data, "the second try answered")
    eq(#sent, 2)
    assert(slept >= 4, "held back before trying again: " .. slept)
end)

t.test("403 that is not an API error: an IP ban, nothing more is asked for a while", function()
    reset({ { 403, {}, "<html>Forbidden</html>" } })
    local data, err = Net.api(A.API .. "/manga")
    eq(data, nil)
    eq(err, "forbidden")
    eq(#sent, 1)
    local d2, e2 = Net.api(A.API .. "/manga")
    eq(d2, nil)
    eq(e2, "forbidden")
    eq(#sent, 1, "not asked again")
    local ok = Net.fetchFile("https://uploads.mangadex.org/covers/x.jpg", os.tmpname(), { light = true })
    eq(ok, false)
    eq(#sent, 1, "covers wait too")
    clock = clock + Net.BAN_HOLD_S + 1
    answers = { { 200, {}, '{"result":"ok"}' } }
    assert(Net.api(A.API .. "/manga"), "asked again once the hold is over")
end)

t.test("403 the API explains (a private list): just that request fails", function()
    reset({ { 403, {}, '{"result":"error","errors":[{"status":403,"title":"Forbidden","detail":"private"}]}' },
            { 200, {}, '{"result":"ok"}' } })
    local _d, err = Net.api(A.API .. "/list/x")
    eq(err, "forbidden")
    assert(Net.api(A.API .. "/manga"), "the next request goes")
    eq(#sent, 2)
end)

t.done()
