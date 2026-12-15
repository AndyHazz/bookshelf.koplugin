-- lib/bookshelf_settle.lua
--
-- A redraw a menu owes the shelf behind it, drawn once for a run of taps.
-- A shelf takes about half a second to lay out and paint on the PW5: drawn
-- on every tap, a run of taps queued behind it.
--
--   local owed = Settle.new(draw)
--   owed:later(delay)   draw after delay seconds, in place of one already
--                       owed. 0: once the taps already waiting are dealt
--                       with (they arrive together after a redraw), which
--                       costs a single tap nothing
--   owed:now()          draw at once if one is owed (before anything that
--                       reads the page on screen)
--   owed:take()         -> true if one was owed; it is the caller's to draw

local UIManager = require("ui/uimanager")

local Settle = {}
Settle.__index = Settle

-- The pause after a nudge of a value the menu itself shows: long enough
-- for the next tap, as the ornament menu's.
Settle.PAUSE = 0.35

function Settle.new(draw)
    local self = setmetatable({ owed = false }, Settle)
    self.run = function()
        if not self.owed then return end
        self.owed = false
        draw()
    end
    return self
end

function Settle:later(delay)
    UIManager:unschedule(self.run)
    self.owed = true
    UIManager:scheduleIn(delay or 0, self.run)
end

function Settle:take()
    local owed = self.owed
    if owed then
        UIManager:unschedule(self.run)
        self.owed = false
    end
    return owed
end

function Settle:now()
    if self.owed then
        UIManager:unschedule(self.run)
        self.run()
    end
end

return Settle
