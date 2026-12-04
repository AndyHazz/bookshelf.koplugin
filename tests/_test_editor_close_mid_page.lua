-- tests/_test_editor_close_mid_page.lua
-- Closing the shelf editor (X, or a tap outside it) while one of its pages is
-- open leaves that page as its Back would, before anything is saved. A
-- source's list page (MangaDex) holds the shelf's source cleared until it
-- hears back; closing over it saved the shelf with no list, and the shelf
-- name dialog's Default then read "MangaDex".
-- Run from the plugin root: lua tests/_test_editor_close_mid_page.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t, eq = H.runner(), H.eq

local src = io.open("lib/bookshelf_chip_editor.lua"):read("*a")

t.test("finish unwinds open pages before it saves", function()
    local body = src:match("\n    local function finish%(%)\n(.-)\n    end\n")
    assert(body, "finish() is missing")
    local unwind = body:find("unwindPages()", 1, true)
    local commit = body:find("commit()", 1, true)
    local discard = body:find("discardNew()", 1, true)
    assert(unwind, "finish no longer unwinds the open pages")
    assert(unwind < commit and unwind < discard, "pages must be unwound before saving or discarding")
end)

t.test("unwinding calls each page's Back, newest first, and is bounded", function()
    local body = src:match("\n    unwindPages = function%(%)\n(.-)\n    end\n")
    assert(body, "unwindPages is missing")
    local calls = {}
    local pages
    local f = assert(load("return function()\n" .. body .. "\nend", "unwind", "t",
        setmetatable({ pages = nil }, { __index = function(_t, k)
            if k == "pages" then return pages end
            return _G[k]
        end })))()
    pages = {
        { back = function() calls[#calls + 1] = "source" end, spec = {} },
        { spec = { tap_close_callback = function() calls[#calls + 1] = "list" end } },
    }
    f()
    eq(table.concat(calls, ","), "list,source")
    eq(#pages, 0)
    -- A Back that keeps opening a page cannot loop forever.
    local n = 0
    pages = {}
    local function again() n = n + 1; pages[#pages + 1] = { back = again, spec = {} } end
    pages[1] = { back = again, spec = {} }
    f()
    assert(n <= 20, "unbounded")
end)

t.done()
