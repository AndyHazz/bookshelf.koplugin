-- Headless tests for lib/bookshelf_mangadex_serial.lua: what crosses from a
-- MangaDex child process to the UI process, and the disk cache.
package.path = "./?.lua;./?/init.lua;" .. package.path
local S = dofile("lib/bookshelf_mangadex_serial.lua")
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()

t.test("round trip: strings, numbers, booleans, nesting, sparse keys", function()
    local v = S.decode(S.encode({ "a", 2, true, { x = 1.5, ["y z"] = "q" }, [10] = "ten", k = false }))
    assert(v[1] == "a" and v[2] == 2 and v[3] == true and v[4].x == 1.5 and v[4]["y z"] == "q")
    assert(v[10] == "ten" and v.k == false)
end)

-- The rig caught this one: a title's description has line breaks, and the
-- child sends its result as ONE line. Lua's %q writes a newline as a
-- backslash and a real newline, which cut the result in half.
t.test("never a raw newline in the text, whatever the strings hold", function()
    local e = S.encode({ d = "one\ntwo\r\nthree\0four" })
    assert(not e:find("\n"), "no raw newline")
    assert(S.decode(e).d == "one\ntwo\r\nthree\0four", "same string back")
end)

t.test("functions and userdata are left out, not an error", function()
    local v = S.decode(S.encode({ a = 1, f = print, list = { 1, print, 3 } }))
    assert(v.a == 1 and v.f == nil)
    assert(v.list[1] == 1 and v.list[2] == false and v.list[3] == 3, "list keeps its shape")
end)

t.test("decode runs nothing: no globals in reach", function()
    assert(S.decode("os.exit(1)") == nil)
    assert(S.decode("{x = os}").x == nil)
    assert(S.decode("{x = (function() return 1 end)()}").x == 1, "pure code is still just data")
    assert(S.decode("not lua {") == nil)
end)

t.test("files: written whole, read back", function()
    local p = os.tmpname()
    assert(S.writeFile(p, { a = "b" }))
    assert(S.readFile(p).a == "b")
    os.remove(p)
    assert(S.readFile(p) == nil)
end)

t.done()
