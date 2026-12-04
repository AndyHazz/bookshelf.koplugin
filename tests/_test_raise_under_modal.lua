-- tests/_test_raise_under_modal.lua
-- Issue 635: the shelf raised by show() (v6.6.2) went to the very top of the
-- window stack, over modal windows too, though UIManager:show keeps every
-- ordinary window under them. A lock screen's PIN pad (screenlockpin) is
-- modal; the shelf must never be raised over it, nor over a toast.
-- Run from the plugin root: lua tests/_test_raise_under_modal.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq
local src = io.open("main.lua"):read("*a")
local body = assert(src:match("\n(function Bookshelf%._raiseSlot%(stack%)\n.-\nend)\n"), "_raiseSlot moved")
local Bookshelf = {}
local f = assert((loadstring or load)("local Bookshelf = ...\n" .. body))
f(Bookshelf)

local function w(name, o) o = o or {}; o.name = name; return { widget = o } end
local function names(stack)
    local out = {}
    for i, e in ipairs(stack) do out[i] = e.widget.name end
    return table.concat(out, ",")
end
local function raise(stack, name)
    local idx
    for i, e in ipairs(stack) do if e.widget.name == name then idx = i end end
    local entry = table.remove(stack, idx)
    table.insert(stack, Bookshelf._raiseSlot(stack), entry)
    return names(stack)
end

t.test("over ordinary windows, as before", function()
    eq(raise({ w("shelf"), w("filemanager"), w("home") }, "shelf"), "filemanager,home,shelf")
end)

t.test("never over a modal window: the PIN pad and the sleep screen stay on top", function()
    local s = { w("filemanager"), w("shelf"), w("screensaver", { modal = true }), w("pin", { modal = true }) }
    eq(raise(s, "shelf"), "filemanager,shelf,screensaver,pin")
    s = { w("shelf"), w("filemanager"), w("dialog", { modal = true }) }
    eq(raise(s, "shelf"), "filemanager,shelf,dialog")
end)

t.test("never over a toast either, nor screenlockpin's invisible helpers", function()
    local s = { w("shelf"), w("filemanager"), w("pin", { modal = true }),
                w("bg_widget", { toast = true, invisible = true }), w("keylistener", { toast = true }) }
    eq(raise(s, "shelf"), "filemanager,shelf,pin,bg_widget,keylistener")
end)

t.test("already in place: no move", function()
    eq(raise({ w("filemanager"), w("shelf"), w("pin", { modal = true }) }, "shelf"), "filemanager,shelf,pin")
    eq(raise({ w("shelf") }, "shelf"), "shelf")
end)

t.test("wiring: the raise uses it", function()
    assert(src:find("table.insert(stack, Bookshelf._raiseSlot(stack), entry)", 1, true))
end)

t.done()
