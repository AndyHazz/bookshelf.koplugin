--[[
bookshelf_mangadex_account.lua -- the reader's MangaDex sign-in, for the
shelves only a signed-in reader has (followed titles, reading lists) and for
marking chapters read.

MangaDex signs third-party apps in through a "personal API client" each
reader makes for their own account (mangadex.org > Settings > API Clients).
Signing in takes its client id and secret plus the account's username and
password. All four are kept with the tokens MangaDex gives back, so when a
sign-in runs out the device can sign in again by itself instead of asking
for them to be typed on an e-reader once more. Signing out forgets them.

Kept in a file of its own (settings/bookshelf/mangadex_account.lua), not in
settings.lua, the file people attach to bug reports. Masked so it does not
read at a glance; that is not encryption, and anyone with the file can sign
in as the reader. (KOReader keeps Wi-Fi and OPDS passwords in plain text.)

The details can also be set up from a computer, in mangadex.txt in the
same folder (lib/bookshelf_mangadex_txt): they fill in the sign-in dialog,
and their lines are taken out of the file once signed in.
]]

local Serial = require("lib/bookshelf_mangadex_serial")

local M = {}

local _memo = nil   -- false: read, and nothing there

function M._path()
    return require("lib/bookshelf_paths").settingsDir() .. "/mangadex_account.lua"
end

-- A light, reversible mask (xor with a fixed key, hex): enough that a
-- glance at the file does not show the secret.
local KEY = "bookshelf-mangadex"
local function xor(a, b)
    local r, bit = 0, 1
    for _i = 1, 8 do
        local x, y = a % 2, b % 2
        if x ~= y then r = r + bit end
        a, b, bit = (a - x) / 2, (b - y) / 2, bit * 2
    end
    return r
end
local function mask(s)
    local out = {}
    for i = 1, #s do
        out[i] = string.format("%02x", xor(s:byte(i), KEY:byte((i - 1) % #KEY + 1)))
    end
    return table.concat(out)
end
local function unmask(h)
    if type(h) ~= "string" or #h % 2 ~= 0 or h:find("[^%x]") then return nil end
    local out = {}
    for i = 1, #h, 2 do
        local n = (i + 1) / 2
        out[n] = string.char(xor(tonumber(h:sub(i, i + 1), 16), KEY:byte((n - 1) % #KEY + 1)))
    end
    return table.concat(out)
end
M._mask, M._unmask = mask, unmask

local FIELDS = { "client_id", "client_secret", "refresh", "access", "access_exp", "username", "password" }
local LOGIN = { "client_id", "client_secret", "username", "password" }
local TOKENS = { refresh = true, access = true, access_exp = true }

local function read()
    if _memo ~= nil then return _memo or nil end
    local t = Serial.readFile(M._path())
    local a = false
    if type(t) == "table" and type(t.v) == "string" then
        local inner = Serial.decode(unmask(t.v) or "")
        if type(inner) == "table" and (type(inner.refresh) == "string" or type(inner.client_id) == "string") then
            a = inner
        end
    end
    _memo = a
    return a or nil
end

local function write(a)
    local plain = {}
    for _i, k in ipairs(FIELDS) do plain[k] = a[k] end
    local dir = M._path():match("^(.*)/[^/]+$")
    pcall(function() require("lib/bookshelf_mangadex_store")._mkdirs(dir) end)
    Serial.writeFile(M._path(), { v = mask(Serial.encode(plain)) })
    _memo = plain
end

-- signedIn() -> true when there are tokens to use.
function M.signedIn()
    local a = read()
    return a ~= nil and type(a.refresh) == "string"
end

-- username() -> the account's name, for the menu.
function M.username()
    local a = read()
    return a and a.username or nil
end

-- auth() -> the table a signed-in task carries (a copy), or nil.
function M.auth()
    local a = read()
    if not (a and type(a.refresh) == "string") then return nil end
    local c = {}
    for _i, k in ipairs(FIELDS) do c[k] = a[k] end
    return c
end

-- update(auth) -- a task refreshed the tokens.
function M.update(auth)
    if type(auth) ~= "table" or type(auth.refresh) ~= "string" then return end
    -- Signed out while the task ran: its tokens must not sign back in.
    local cur = read()
    if not (cur and type(cur.refresh) == "string") then return end
    local merged = {}
    for _i, k in ipairs(FIELDS) do merged[k] = auth[k] or cur[k] end
    merged.username = cur.username or auth.username
    write(merged)
end

-- save(result, login) -- after signing in: the tokens, and the details
-- typed (login: client_id, client_secret, username, password) to sign in
-- again with.
function M.save(res, login)
    if type(res) ~= "table" or type(res.auth) ~= "table" then return false end
    local a = {}
    for _i, k in ipairs(FIELDS) do a[k] = res.auth[k] end
    if type(login) == "table" then
        for _i, k in ipairs(LOGIN) do
            if type(login[k]) == "string" and login[k] ~= "" then a[k] = login[k] end
        end
    end
    a.username = res.username or a.username
    write(a)
    return true
end

-- dropTokens() -- MangaDex no longer takes this sign-in: signed out, but
-- the details stay, so signing in again is one tap.
function M.dropTokens()
    local a = read()
    if not a then return end
    local keep = {}
    for _i, k in ipairs(FIELDS) do if not TOKENS[k] then keep[k] = a[k] end end
    if keep.client_id then write(keep) else M.signOut() end
end

-- signOut() -- forget the sign-in and the details with it.
function M.signOut()
    os.remove(M._path())
    _memo = false
end

-- details() -> { client_id, client_secret, username, password, from_file }
-- to fill the sign-in dialog: what is saved, topped up from the login file.
function M.details()
    local d = {}
    local a = read()
    if a then for _i, k in ipairs(LOGIN) do d[k] = a[k] end end
    local f = M.loginFromFile()
    if f then
        for _i, k in ipairs(LOGIN) do
            if f[k] then d[k] = f[k]; d.from_file = true end
        end
    end
    return d
end

-- The sign-in lines of mangadex.txt (lib/bookshelf_mangadex_txt), for
-- setting it up from a computer: a secret is more than anyone wants to type
-- on an e-reader.
function M.loginFromFile()
    local t = require("lib/bookshelf_mangadex_txt").get()
    local d, any = {}, false
    for _i, k in ipairs(LOGIN) do
        if t[k] then d[k] = t[k]; any = true end
    end
    return any and d or nil
end

function M.forgetLoginFile() require("lib/bookshelf_mangadex_txt").dropLogin() end

function M._reset() _memo = nil end

return M
