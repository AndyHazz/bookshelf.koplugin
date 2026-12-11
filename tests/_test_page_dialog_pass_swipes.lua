-- tests/_test_page_dialog_pass_swipes.lua
-- A side swipe off one of our windows turns the shelf's page behind it
-- (GestureZones.passSideSwipe, tested in _test_gesture_zones). The slider
-- pages get it from the shared handler, and the page turn under a window
-- must not draw over it.
-- Usage (from plugin root): lua tests/_test_page_dialog_pass_swipes.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = dofile("tests/_helpers.lua")
local t = H.runner()

t.test("the page dialog passes swipes through the shared handler, not its own", function()
    local src = io.open("lib/bookshelf_page_dialog.lua"):read("*a")
    local body = src:match("\n(function PageDialog:handleEvent%(.-\nend)\n")
    assert(body and body:find("return GZ.overlayEvent(", 1, true), "PageDialog bypasses overlayEvent")
    assert(not src:find("pass_swipes", 1, true), "a second, slider-only pass")
end)

-- The page-turn wipe draws the new page straight to the screen: under a
-- window it would draw over it. Covered, the turn repaints instead
-- (setDirty on the shelf repaints the windows above it too).
t.test("a page turn under another window skips the wipe", function()
    local w = io.open("lib/bookshelf_widget.lua"):read("*a")
    local a = w:find("local anim_steps = _wipe_dir and shelf_top and _pageAnimSteps()", 1, true)
    local run = w:find("PageWipe.run(Screen, new_bb, region", 1, true)
    assert(a and run, "the wipe moved")
    local between = w:sub(a, run)
    assert(between:find("UIManager:getTopmostVisibleWidget()", 1, true)
        and between:find("anim_steps = nil", 1, true), "the wipe draws over a window above the shelf")
end)

-- The turn without the wipe copies the shelf's offscreen page to the
-- screen: under a window it would draw over it too (the Arrange menu on
-- the turned page, a slider page). Covered, it takes the repaint.
t.test("a page turn under another window skips the offscreen copy too", function()
    local w = io.open("lib/bookshelf_widget.lua"):read("*a")
    local a = w:find("local anim_steps = _wipe_dir and shelf_top and _pageAnimSteps()", 1, true)
    local call = w:find("return self:_pageShowOffscreen(px_hit", 1, true)
    assert(a and call, "the turn moved")
    local between = w:sub(a, call)
    assert(between:find("local covered = top_window ~= nil and top_window ~= self and not top_window.toast", 1, true),
        "no one test of a window above the shelf")
    assert(between:find("if not wiped and shelf_top and pc_key and not covered then", 1, true),
        "the offscreen copy draws over a window above the shelf")
end)

t.done()
