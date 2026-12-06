-- tests/_test_underlay.lua
-- The shelf's pixels under a window shown over it are kept, and put back
-- when the window closes, instead of the shelf repainting itself whole
-- (lib/bookshelf_underlay).
--
-- Usage (from plugin root): lua tests/_test_underlay.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local t  = dofile("tests/_helpers.lua").runner()
local eq = dofile("tests/_helpers.lua").eq

-- A screen of W x H "pixels" (a 2-D table), and buffers the same shape.
local W, H = 100, 100
local function newBB(w, h)
    local b = { w = w, h = h, px = {} }
    for y = 0, h - 1 do b.px[y] = {} end
    function b:getType() return 1 end
    function b:getWidth() return self.w end
    function b:getHeight() return self.h end
    function b:blitFrom(src, dx, dy, ox, oy, cw, ch)
        for yy = 0, ch - 1 do for xx = 0, cw - 1 do
            self.px[dy + yy][dx + xx] = src.px[oy + yy][ox + xx]
        end end
    end
    function b:fillRect(x, y, w2, h2, v)
        for yy = y, y + h2 - 1 do for xx = x, x + w2 - 1 do self.px[yy][xx] = v end end
    end
    b.paintRect = b.fillRect
    function b:free() self.freed = true end
    return b
end
local Screen = { bb = newBB(W, H), getWidth = function() return W end, getHeight = function() return H end }
-- What KOReader's sleep screen can do to the screen before it shows itself.
function Screen:clear() self.bb:fillRect(0, 0, W, H, "white") end
function Screen:setRotationMode(mode) self.mode = mode end
package.loaded["device"] = { screen = Screen }
package.loaded["logger"] = { dbg = function() end, warn = function() end, info = function() end }
package.loaded["ffi/blitbuffer"] = { new = function(w, h) return newBB(w, h) end }

package.loaded["ui/uimanager"] = { show = function() end, close = function() end,
                                   isWidgetShown = function() return true end }
local U = dofile("lib/bookshelf_underlay.lua")
U.TILE = 10

local function window(name, x, y, w, h)
    local win = { name = name }
    function win:getSize() return { w = w, h = h } end
    -- Drawn the way a widget draws: a fill on the buffer it is handed.
    function win.paintTo(self, bb) bb:paintRect(x, y, w, h, "dialog:" .. name) end
    return win, x, y
end

t.test("a window's close puts the shelf back where it painted", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})                 -- no UIManager here: only shown/closing are driven
    local menu, x, y = window("menu", 10, 10, 20, 20)
    local own = menu.paintTo
    U.shown(menu)
    menu:paintTo(Screen.bb, x, y)
    eq(Screen.bb.px[15][15], "dialog:menu")
    assert(U.closing(menu), "nothing was put back")
    eq(Screen.bb.px[15][15], "shelf")
    assert(rawget(menu, "paintTo") == own, "the window kept the wrapper, or lost its own paintTo")
end)

t.test("overlapping windows: the oldest copy wins, so no dialog pixels come back", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    local a, ax, ay = window("a", 10, 10, 30, 30)
    local b, bx, by = window("b", 20, 20, 30, 30)
    U.shown(a); a:paintTo(Screen.bb, ax, ay)
    U.shown(b); b:paintTo(Screen.bb, bx, by)     -- copies a's pixels at 20..40
    U.closing(b)
    -- Every covered pixel is the shelf again; a repaints itself (UIManager
    -- marks the windows still up as dirty).
    eq(Screen.bb.px[25][25], "shelf"); eq(Screen.bb.px[45][45], "shelf")
    U.closing(a)
    eq(Screen.bb.px[15][15], "shelf")
end)

t.test("a shelf paint under a window drops the copies; a big window isn't copied", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    local m, x, y = window("m", 0, 0, 10, 10)
    U.shown(m); m:paintTo(Screen.bb, x, y)
    U.invalidate()
    assert(not U.closing(m), "put back a stale copy")
    local big, bx, by = window("reader", 0, 0, 90, 90)
    U.shown(big); big:paintTo(Screen.bb, bx, by)
    assert(not U.closing(big), "a large window was copied")
    -- ...but the sleep screen is, whole.
    local ss, sx, sy = window("ScreenSaver", 0, 0, W, H)
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.shown(ss); ss:paintTo(Screen.bb, sx, sy)
    assert(U.closing(ss), "the sleep screen wasn't put back")
    eq(Screen.bb.px[50][50], "shelf")
end)

t.test("only the tiles a window draws on are copied, each once", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    local m, x, y = window("m", 5, 5, 10, 10)        -- tiles (0,0)-(1,1)
    U.shown(m); m:paintTo(Screen.bb, x, y); m:paintTo(Screen.bb, x, y)
    -- 4 tiles, copied as two row runs.
    local n = 0
    for _k in pairs(U._debugPieces()) do n = n + 1 end
    eq(n, 2)
    assert(U.closing(m)); eq(Screen.bb.px[6][6], "shelf")
end)

t.test("a window that reads the screen back is painted directly, and not kept", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    local m = { name = "reader-back" }
    function m:getSize() return { w = 10, h = 10 } end
    local direct = false
    function m.paintTo(self, bb)
        if rawget(bb, "_is_cow") then error("cannot convert table") end
        direct = true
        bb:paintRect(0, 0, 10, 10, "dialog")
    end
    U.shown(m); m:paintTo(Screen.bb, 0, 0)
    assert(direct, "not painted at all")
    assert(not U.closing(m), "kept what it couldn't copy")
end)

t.test("a window covering the whole screen (the reader) isn't tracked or copied", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    local r, x, y = window("ReaderUI", 0, 0, W, H)
    r.covers_fullscreen = true
    local own = r.paintTo
    U.shown(r)
    assert(rawget(r, "paintTo") == own, "the reader paints through the stand-in")
    assert(not U.covered())
    local ss = window("ScreenSaver", 0, 0, W, H)
    ss.covers_fullscreen = true
    U.shown(ss)
    assert(U.covered(), "the sleep screen isn't tracked")
end)

t.test("a draw that would pass the limit copies nothing", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    local big, x, y = window("popup", 0, 0, 90, 90)
    U.shown(big); big:paintTo(Screen.bb, x, y)
    eq(#U._debugPieces(), 0, "copied tiles it then threw away")
    assert(not U.closing(big))
end)

-- Issue 551: an image sleep screen on e-ink clears the screen to white (and a
-- landscape one turns it upright) BEFORE it shows itself, so its first paint
-- found no shelf to copy, the wake put a white screen back, and only the
-- status line was drawn again.
local function sleepOver()
    local ss, x, y = window("ScreenSaver", 0, 0, W, H)
    ss.covers_fullscreen = true
    U.shown(ss); ss:paintTo(Screen.bb, x, y)
    return ss
end

-- A lock screen (a PIN lock plugin, issue 641) shows its PIN pad over the sleep
-- screen and closes both on unlock. The sleep screen kept the whole shelf;
-- the pad's draws copied the tiles under it again, which by then showed the
-- sleep screen, and the closes put those back last: a PIN pad sized patch of
-- the sleep screen stayed on the shelf until something repainted it.
t.test("a window over the sleep screen keeps nothing of the sleep screen", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    local ss = sleepOver()
    local pad, px, py = window("pin", 30, 30, 40, 40)
    pad.modal = true
    U.shown(pad); pad:paintTo(Screen.bb, px, py)
    eq(Screen.bb.px[50][50], "dialog:pin")
    -- Unlock: the sleep screen goes first, then the pad.
    assert(U.closing(ss), "the sleep screen's close put nothing back")
    assert(U.closing(pad), "the pad's close put nothing back")
    for _i, p in ipairs({ { 50, 50 }, { 31, 31 }, { 69, 69 }, { 10, 10 } }) do
        eq(Screen.bb.px[p[2]][p[1]], "shelf", "at " .. p[1] .. "," .. p[2])
    end
    -- And the other way round.
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    ss = sleepOver()
    U.shown(pad); pad:paintTo(Screen.bb, px, py)
    assert(U.closing(pad)); assert(U.closing(ss))
    eq(Screen.bb.px[50][50], "shelf")
end)

t.test("a sleep screen shown after the screen was cleared isn't kept", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    Screen:clear()
    local ss = sleepOver()
    assert(not U.closing(ss), "put a cleared screen back as the shelf")
end)

t.test("a sleep screen shown after the screen turned isn't kept", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    Screen:setRotationMode(0)
    local ss = sleepOver()
    assert(not U.closing(ss), "put the shelf back in the other orientation")
end)

t.test("once the shelf paints whole again, the sleep screen is kept", function()
    U._reset()
    U.install({})
    Screen:clear()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.shelfPainted()
    local ss = sleepOver()
    assert(U.closing(ss), "nothing kept after the shelf painted again")
    eq(Screen.bb.px[50][50], "shelf")
end)

-- Sleep screen anti-ghosting redraws fill the screen black from a timer. On a
-- PW5 the plugins' Suspend handlers held the first paint back past it, so
-- the copy taken at that paint was the black screen, and the wake put black
-- back (maintainer).
t.test("a sleep screen keeps the shelf as it was when shown, not at its first paint", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    U.install({})
    local ss, x, y = window("ScreenSaver", 0, 0, W, H)
    ss.covers_fullscreen = true
    U.shown(ss)
    Screen.bb:fillRect(0, 0, W, H, "black")
    ss:paintTo(Screen.bb, x, y)
    assert(U.closing(ss), "nothing was put back")
    eq(Screen.bb.px[50][50], "shelf")
end)

t.test("a sleep screen shown before the shelf's pending paint isn't kept", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    local bw = {}
    U.install(bw)
    local UI = package.loaded["ui/uimanager"]
    UI._dirty = { [bw] = true }
    local ok, err = pcall(function()
        local ss = sleepOver()
        assert(not U.closing(ss), "kept a screen the shelf had yet to paint")
    end)
    UI._dirty = nil
    assert(ok, err)
end)

-- The pixels put back are the shelf as it was when the device slept: its
-- clock too. A wake that puts them back has to have the status line drawn
-- again, or the time stays wrong until the next minute tick (issue 596).
t.test("a sleep screen's close that put the shelf back has its status redrawn", function()
    U._reset()
    Screen.bb:fillRect(0, 0, W, H, "shelf")
    local calls = 0
    local bw = { _wakeStatusRefresh = function() calls = calls + 1 end }
    local UI = package.loaded["ui/uimanager"]
    local ticks = {}
    UI.nextTick = function(_um, fn) ticks[#ticks + 1] = fn end
    U.install(bw)
    local ss = sleepOver()
    UI.close(UI, ss)
    eq(calls, 0)              -- not inside the close
    eq(#ticks, 1)
    ticks[1]()
    eq(calls, 1)
    -- Any other window's close: nothing to catch up.
    local win, x, y = window("Dialog", 10, 10, 20, 20)
    U.shown(win)
    win:paintTo(Screen.bb, x, y)
    UI.close(UI, win)
    eq(#ticks, 1)
    UI.nextTick = nil
end)

t.test("the shelf reports its whole paints to the screen", function()
    local src = io.open("lib/bookshelf_widget.lua"):read("*a")
    local i = src:find("local clip_rects = self:_takePaintClip(bb)", 1, true)
    assert(i, "_takePaintClip call moved")
    assert(src:sub(i, i + 400):find("Underlay.shelfPainted()", 1, true), "a whole paint isn't reported")
end)

t.test("the shelf lets only the restoring close go unpainted", function()
    local src = io.open("lib/bookshelf_widget.lua"):read("*a")
    assert(src:find('if widget == self and refreshtype == nil\n            and require("lib/bookshelf_underlay").restoring() then', 1, true))
    assert(src:find("if Underlay.covered() then Underlay.invalidate() end", 1, true),
        "a shelf paint under a window keeps a stale copy")
    local main = io.open("main.lua"):read("*a")
    assert(main:find('UIManager:setDirty(nil, "full")', 1, true), "wake still repaints the shelf whole")
end)

t.done()
