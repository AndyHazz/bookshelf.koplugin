-- paintedAt(row) -> row in a wrapper that remembers where it was last painted,
-- in its own dimen, so a later in-place swap can refresh exactly that
-- rectangle. A VerticalGroup on its own keeps no position: refreshing "where
-- the old row was" fell back to the whole window, once a second while a
-- library job or a MangaDex queue ran its status line, and on a colour panel
-- each of those was a flash (maintainer, Kobo Libra Colour).
--
-- Used for the status line in the shelf's micro page header and expanded
-- strip (BookshelfWidget:_swapHeroStatusStrip) and in the full-screen module
-- view (MicroFullscreen:refreshStatus).
local Class
return function(row)
    if not Class then
        local Geom = require("ui/geometry")
        Class = require("ui/widget/container/widgetcontainer"):extend{}
        function Class:getSize() return self[1]:getSize() end
        function Class:paintTo(bb, x, y)
            local s = self[1]:getSize()
            self.dimen = Geom:new{ x = x, y = y, w = s.w, h = s.h }
            self[1]:paintTo(bb, x, y)
        end
    end
    return Class:new{ row }
end
