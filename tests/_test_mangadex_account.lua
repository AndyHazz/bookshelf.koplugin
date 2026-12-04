-- Headless tests for lib/bookshelf_mangadex_account.lua: keeping the
-- MangaDex sign-in details on the device, the login file, and signing in
-- again by itself when a refresh token runs out (lib/bookshelf_mangadex_work).
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()

local TMP = os.tmpname()
os.remove(TMP)
os.execute("mkdir -p '" .. TMP .. "/settings'")
package.loaded["lib/bookshelf_paths"] = {
    cacheDir = function() return TMP .. "/cache" end,
    settingsDir = function() return TMP .. "/settings" end,
}
package.loaded["lib/bookshelf_mangadex_store"] = { _mkdirs = function() end }

local Txt = dofile("lib/bookshelf_mangadex_txt.lua")
package.loaded["lib/bookshelf_mangadex_txt"] = Txt
local Account = dofile("lib/bookshelf_mangadex_account.lua")
package.loaded["lib/bookshelf_mangadex_account"] = Account

local function slurp(p)
    local f = io.open(p, "rb"); if not f then return nil end
    local s = f:read("*a"); f:close(); return s
end
local function writeLogin(text)
    local f = assert(io.open(Txt.path(), "wb")); f:write(text); f:close()
    Txt._reset()
end
local function reset()
    Account.signOut()
    os.remove(Txt.path())
    Txt._reset()
    Account._reset()
end

local LOGIN = { client_id = "personal-client-abc", client_secret = "s3cret",
                username = "reader", password = "pass word" }
local RES = { auth = { client_id = "personal-client-abc", client_secret = "s3cret",
                       refresh = "R1", access = "A1", access_exp = os.time() + 600 },
              username = "Reader" }

t.test("signing in keeps the details, masked, in a file of their own", function()
    reset()
    assert(Account.save(RES, LOGIN))
    assert(Account.signedIn() and Account.username() == "Reader")
    local raw = assert(slurp(Account._path()))
    assert(not raw:find("pass word", 1, true) and not raw:find("s3cret", 1, true), "masked")
    Account._reset()   -- as after a restart
    local d = Account.details()
    assert(d.client_id == LOGIN.client_id and d.client_secret == "s3cret", "client")
    assert(d.username == "Reader" and d.password == "pass word", "account")
    assert(not d.from_file)
    assert(Account.auth().password == "pass word", "tasks carry it, to sign in again")
end)

t.test("MangaDex refusing the sign-in drops the tokens, not the details", function()
    reset()
    Account.save(RES, LOGIN)
    Account.dropTokens()
    assert(not Account.signedIn(), "signed out")
    assert(Account.auth() == nil, "no tokens for tasks")
    Account._reset()
    local d = Account.details()
    assert(d.client_id == LOGIN.client_id and d.password == "pass word", "one tap to sign in again")
end)

t.test("signing out forgets everything", function()
    reset()
    Account.save(RES, LOGIN)
    Account.signOut()
    assert(not Account.signedIn())
    assert(next(Account.details()) == nil)
    assert(slurp(Account._path()) == nil, "file gone")
end)

t.test("refreshed tokens are kept; after signing out they sign nothing back in", function()
    reset()
    Account.save(RES, LOGIN)
    Account.update({ client_id = "personal-client-abc", client_secret = "s3cret", refresh = "R2", access = "A2" })
    assert(Account.auth().refresh == "R2" and Account.auth().password == "pass word")
    Account.signOut()
    Account.update({ client_id = "personal-client-abc", refresh = "R3", access = "A3" })
    assert(not Account.signedIn(), "a late task does not sign back in")
end)

t.test("mangadex.txt: name = value lines, any order, notes, spaces in a password", function()
    local d = Txt.parse("\239\187\191username: reader\r\nclient_id = personal-client-x\n"
        .. "# a note = ignored\nClient_Secret=abc\npassword =  two words  \ncontent = Safe\n")
    assert(d.client_id == "personal-client-x" and d.client_secret == "abc")
    assert(d.username == "reader" and d.password == "two words" and d.content == "Safe")
end)

t.test("mangadex.txt: the client id and secret alone, on two lines", function()
    local d = Txt.parse("personal-client-x\n\nabc\n")
    assert(d.client_id == "personal-client-x" and d.client_secret == "abc" and not d.username)
    assert(Txt.parse("") == nil and Txt.parse("just one") == nil)
    assert(Txt.parse("content = safe\nstray\nline\n").client_id == nil, "named lines: no bare guessing")
end)

t.test("signing in takes the sign-in lines out and leaves the lock", function()
    reset()
    writeLogin("# Bookshelf MangaDex\ncontent = safe\nclient_id = c\nclient_secret = s\nusername = u\npassword = p\n")
    Txt.dropLogin()
    local text = assert(slurp(Txt.path()), "file kept: it has the lock")
    assert(text:find("content = safe", 1, true) and text:find("# Bookshelf", 1, true), text)
    assert(not text:find("password", 1, true) and not text:find("client", 1, true), text)
    assert(Txt.get().content == "safe" and not Txt.get().password)
    writeLogin("client_id = c\nclient_secret = s\n")
    Txt.dropLogin()
    assert(slurp(Txt.path()) == nil, "nothing else in it: the file goes")
    writeLogin("personal-client-x\nabc")
    Txt.dropLogin()
    assert(slurp(Txt.path()) == nil, "the bare form goes too")
end)

t.test("mangadex.txt is read again after a few seconds, not on every call", function()
    reset()
    writeLogin("content = safe\n")
    assert(Txt.get().content == "safe")
    local f = assert(io.open(Txt.path(), "wb")); f:write("content = erotica\n"); f:close()
    assert(Txt.get().content == "safe", "cached")
    local keep = Txt.RECHECK_S
    Txt.RECHECK_S = 0
    assert(Txt.get().content == "erotica", "picked up without a restart")
    Txt.RECHECK_S = keep
end)

t.test("login file fills the dialog over what is saved, and says so", function()
    reset()
    Account.save(RES, LOGIN)
    Account.dropTokens()
    writeLogin("password = newpass\n")
    local d = Account.details()
    assert(d.client_id == LOGIN.client_id, "saved")
    assert(d.password == "newpass" and d.from_file, "file wins")
    Account.forgetLoginFile()
    assert(not Account.details().from_file)
end)

-- The worker: a refresh token MangaDex no longer takes is replaced by signing
-- in with the saved details, and the new tokens come back to be kept.
t.test("worker signs in again when the refresh token ran out", function()
    local Net = { api = function(url, opts)
        if opts.token == "A9" then return { status = "reading" } end
        return nil, "auth"
    end }
    local grants = {}
    Net.token = function(fields)
        local g = {}
        for _i, kv in ipairs(fields) do g[kv[1]] = kv[2] end
        grants[#grants + 1] = g.grant_type
        if g.grant_type == "refresh_token" then return nil, "auth" end
        if g.grant_type == "password" and g.password == "pass word" then
            return { access_token = "A9", refresh_token = "R9", expires_in = 900 }
        end
        return nil, "auth"
    end
    package.loaded["lib/bookshelf_mangadex_net"] = Net
    local W = dofile("lib/bookshelf_mangadex_work.lua")
    local auth = { client_id = "c", client_secret = "s", refresh = "old", username = "reader", password = "pass word" }
    local res = W.manga_state({ manga_id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0", auth = auth })
    assert(grants[1] == "refresh_token" and grants[2] == "password", table.concat(grants, ","))
    assert(res.status == "reading", "the request went through")
    assert(res.auth and res.auth.refresh == "R9" and res.auth.access == "A9", "new tokens returned")
    -- Without a saved password it stays signed out.
    grants = {}
    local res2, err = W.set_status({ manga_id = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0", status = "reading",
        auth = { client_id = "c", client_secret = "s", refresh = "old" } })
    assert(res2 == nil and err == "auth" and #grants == 1, "no password, no second try")
end)

-- Everything MangaDex keeps lives in Bookshelf's own folders (settings/
-- bookshelf, cache/bookshelf), never in KOReader's settings.reader.lua.
t.test("no MangaDex module touches KOReader's own settings", function()
    local p = io.popen("ls lib/bookshelf_mangadex_*.lua")
    local n = 0
    for f in p:lines() do
        n = n + 1
        local src = assert(slurp(f))
        assert(not src:find("G_reader_settings", 1, true), f .. " uses G_reader_settings")
        assert(not src:find("settings.reader", 1, true), f .. " names settings.reader.lua")
    end
    p:close()
    assert(n >= 9, "found the modules")
end)

reset()
os.execute("rm -rf '" .. TMP .. "'")
t.done()
