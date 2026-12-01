-- tests/_test_show_raises_buried.lua
-- Reddit report (2026-11-30): with Simple UI's home as the start screen, its
-- "Plugin: Bookshelf" quick action (which calls show()) landed on Simple UI's
-- library once a book had been read. Since issue 422 the shelf survives a
-- book's close, so after "Home" the stack is shelf < file browser < Simple UI
-- home. show()'s warm branch refreshed the buried shelf and evicted the home
-- overlay, leaving the file browser on top. Every route of our own pairs
-- _raiseInPlace() with show(); a caller from outside could not know to.
-- Run from the plugin root: lua tests/_test_show_raises_buried.lua
package.path = "./?.lua;" .. package.path
local t = dofile("tests/_helpers.lua").runner()
local src = io.open("main.lua"):read("*a")
local body = src:match("\nfunction Bookshelf:show%(%)\n(.-)\nend\n")

t.test("show() raises a shelf that is on the stack but buried", function()
    assert(body, "Bookshelf:show moved")
    local warm = body:find("if self._widget then", 1, true)
    assert(warm, "the warm branch moved")
    local branch = body:sub(warm, warm + 2500)
    assert(branch:find("self:_raiseInPlace()", 1, true),
        "the warm branch never raises: a launcher's show() leaves the shelf under the file browser")
end)

t.test("...but never over an open book", function()
    local warm = body:find("if self._widget then", 1, true)
    local branch = body:sub(warm, warm + 2500)
    local raise = branch:find("self:_raiseInPlace()", 1, true)
    local before = branch:sub(1, raise)
    assert(before:find("ReaderUI", 1, true) and before:find("isParked", 1, true),
        "the raise must stand down for an active (unparked) reader, as the overlay eviction does (#82)")
end)

t.test("show() counts only a full-screen widget as burying the shelf", function()
    local warm = body:find("if self._widget then", 1, true)
    local branch = body:sub(warm, warm + 2500)
    assert(branch:find("_shelfIsFront", 1, true),
        "a popup over the shelf would be pushed behind it by the raise")
end)

-- The system actions read "on the stack" as "showing". Buried, the shelf is
-- on the stack and out of sight: "Bookshelf: open" did nothing, and "open or
-- close" closed what the reader could not see (rig, Simple UI home, master).
local function handler(name)
    return src:match("\nfunction Bookshelf:" .. name .. "%(.-%)\n(.-)\nend\n")
end

t.test("Bookshelf: open raises a buried shelf", function()
    local b = assert(handler("onSetBookshelf"), "onSetBookshelf moved")
    local vis = b:find("if visible then", 1, true)
    local part = b:sub(vis, vis + 600)
    assert(part:find("_shelfIsFront", 1, true) and part:find("self:show()", 1, true),
        "open leaves a buried shelf where it is")
end)

t.test("Bookshelf: open or close opens a buried shelf rather than closing it", function()
    local b = assert(handler("onToggleBookshelf"), "onToggleBookshelf moved")
    local close = b:find("UIManager:close(_live_widget)", 1, true)
    assert(close, "the toggle no longer closes")
    local guard = b:sub(1, close)
    assert(guard:find("_shelfIsFront", 1, true),
        "the toggle closes the shelf even when it is out of sight")
    assert(b:find("self:show()", close, true), "a buried shelf is not raised")
end)

t.done()
