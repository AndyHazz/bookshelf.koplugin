-- tests/_test_remote_no_sidecar.lua
-- Issue 658: a 15,000-book source shown as spines looked for a sidecar for
-- every record and wrote a facts row for each, though the source had said its
-- records are not files on the device (remote_prefix). A remote record has no
-- sidecar to read and nothing of it is kept.
--
-- Usage (from plugin root): lua tests/_test_remote_no_sidecar.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local ss = io.open("lib/bookshelf_spine_shelf.lua"):read("*a")
local rp = io.open("lib/bookshelf_book_repository.lua"):read("*a")

local Sources = {
    isRemotePath = function(fp) return fp:sub(1, 6) == "big://" end,
}
package.loaded["lib/bookshelf_sources"] = Sources

local remote_body = ss:match("\nlocal function _remote%(fp%)\n(.-)\nend\n")
assert(remote_body, "_remote moved")
local _remote = assert(load("return function(fp)\n" .. remote_body .. "\nend", "_remote", "t",
    { type = type, package = package }))()

local function fn(name, args, env)
    local body = ss:match("\nfunction SpineShelf%." .. name .. "%(" .. args:gsub("%p", "%%%0")
                          .. "%)\n(.-)\nend\n")
    assert(body, name .. " moved")
    return assert(load("return function(" .. args .. ")\n" .. body .. "\nend", name, "t", env))()
end

local rows, stats = {}, 0
local F = {
    get = function(fp) return rows[fp] end,
    put = function(fp, facts) rows[fp] = facts end,
}
local env = {
    _remote = _remote, _facts = function() return F end,
    _sidecarMtime = function() stats = stats + 1; return 0 end,
    _progress_validated = {}, SCAN_TAGS = {}, tonumber = tonumber,
}
local cached  = fn("cachedProgress", "fp", env)
local persist = fn("persistProgress", "fp, pages, status, src", env)

t.test("a remote record is never stored", function()
    persist("big://book/1", 300, "reading", "render")
    eq(rows["big://book/1"], nil, "a facts row was written")
    eq(stats, 0, "its sidecar was looked for")
end)

t.test("a remote record's progress is known: nothing to read", function()
    local pp, ps, known = cached("big://book/1")
    eq(pp, nil); eq(ps, nil); eq(known, true)
end)

t.test("a book on the device is stored as before", function()
    persist("/books/a.epub", 300, "reading", "render")
    assert(rows["/books/a.epub"], "a local book lost its row")
    eq(stats, 1)
end)

t.test("an OPDS entry is remote without the registry", function()
    package.loaded["lib/bookshelf_sources"] = nil
    eq(_remote("OPDS://x"), true)
    eq(_remote("big://book/1"), false)
    eq(_remote("/books/a.epub"), false)
    package.loaded["lib/bookshelf_sources"] = Sources
end)

t.test("readProgress opens no sidecar for a remote record", function()
    local body = rp:match("\nfunction Repo%.readProgress%(filepath%)\n(.-)\nend\n")
    assert(body, "readProgress moved")
    local guard = body:find("if _isRemotePath(filepath) then return", 1, true)
    local open = body:find("getDocSettings():open", 1, true)
    assert(guard and open and guard < open, "no remote guard before the sidecar is opened")
end)

t.done()
