-- tests/_mirror_groups.lua
-- KOReader's layout groups as they lay a spine row out under a right-to-left
-- UI, for suites that build one (SpineShelf.rowWidget) and need to know where
-- its books are DRAWN. Not a suite itself (the runner globs _test_*.lua).
--
-- A copy of the mirroring rules of KOReader's frontend/ui/widget/
-- horizontalgroup.lua (getSize :15-38, paintTo :40-64) and overlapgroup.lua
-- (getSize, init, paintTo :58-86): under BD.mirroredUILayout() a
-- HorizontalGroup lays its children out in reverse order and paints them left
-- to right at those offsets; an OverlapGroup swaps a child's overlap_align
-- "right" for "left", rewrites a child's overlap_offset[1] in place, and
-- right aligns a child with neither. So a row's group, narrower than the row,
-- stands at its right end, its children reversed.
--
-- Where KOReader's own frontend is installed (/usr/lib/koreader/frontend),
-- kinds() names it too and a suite runs each test against both, so the copy
-- cannot drift from it unnoticed here; CI has no KOReader and runs the copy.
--
--   local MG = dofile("tests/_mirror_groups.lua")
--   for _, kind in ipairs(MG.kinds()) do
--       MG.with(F, kind, true, function() ... SS.rowWidget{...} ... end)
--   end
--
-- with(F, kind, mirrored, fn): fn() with the groups of kind ("copy" or
-- "koreader") in package.loaded, ui/bidi answering mirrored, and F.Widget
-- (the binding fixture's widget base, KOReader's Widget here) given
-- KOReader's Widget:getSize (its dimen) and a no-op paintTo where it has
-- none; everything put back after, error or not. Build and paint the row
-- inside fn: the groups read the flag as they lay it out.

local M = {}

M.KO = "/usr/lib/koreader/frontend/"

local NAMES = { "ui/bidi", "util", "ui/widget/container/widgetcontainer",
                "ui/widget/horizontalspan", "ui/widget/horizontalgroup",
                "ui/widget/overlapgroup" }

local function readable(path)
    local f = io.open(path, "r")
    if f then f:close() return true end
    return false
end

function M.kinds()
    local out = { "copy" }
    if readable(M.KO .. "ui/widget/horizontalgroup.lua")
            and readable(M.KO .. "ui/widget/overlapgroup.lua") then
        out[#out + 1] = "koreader"
    end
    return out
end

local function reverse(t)
    local i, j = 1, #t
    while i < j do
        t[i], t[j] = t[j], t[i]
        i, j = i + 1, j - 1
    end
end

-- The copy, over W (the fixture's Widget) and BD (the ui/bidi stub).
local function copyGroups(W, BD)
    local WidgetContainer = W:extend{}
    function WidgetContainer:getSize()
        if self.dimen then return self.dimen end
        if self[1] then return self[1]:getSize() end
        return { x = 0, y = 0, w = 0, h = 0 }
    end
    function WidgetContainer:free(full)
        for _, w in ipairs(self) do
            if w.free then w:free(full) end
        end
    end

    local HorizontalSpan = W:extend{ width = 0 }
    function HorizontalSpan:getSize() return { w = self.width, h = 0 } end
    function HorizontalSpan:paintTo() end

    local HorizontalGroup = WidgetContainer:extend{ align = "center", allow_mirroring = true }
    function HorizontalGroup:getSize()
        if not self._size then
            local mirrored = BD.mirroredUILayout()
            self._size = { w = 0, h = 0 }
            self._offsets = {}
            if mirrored and self.allow_mirroring then reverse(self) end
            for i, widget in ipairs(self) do
                local s = widget:getSize()
                self._offsets[i] = { x = self._size.w, y = s.h }
                self._size.w = self._size.w + s.w
                if s.h > self._size.h then self._size.h = s.h end
            end
            if mirrored and self.allow_mirroring then reverse(self) end
        end
        return self._size
    end
    function HorizontalGroup:paintTo(bb, x, y)
        local size = self:getSize()
        local mirrored = BD.mirroredUILayout()
        if mirrored and self.allow_mirroring then reverse(self) end
        for i, widget in ipairs(self) do
            if self.align == "center" then
                widget:paintTo(bb, x + self._offsets[i].x,
                               y + math.floor((size.h - self._offsets[i].y) / 2))
            elseif self.align == "top" then
                widget:paintTo(bb, x + self._offsets[i].x, y)
            elseif self.align == "bottom" then
                widget:paintTo(bb, x + self._offsets[i].x, y + size.h - self._offsets[i].y)
            end
        end
        if mirrored and self.allow_mirroring then reverse(self) end
    end
    function HorizontalGroup:resetLayout()
        self._size = nil
        self._offsets = {}
    end
    function HorizontalGroup:free()
        self:resetLayout()
        WidgetContainer.free(self)
    end

    local OverlapGroup = WidgetContainer:extend{ allow_mirroring = true }
    function OverlapGroup:getSize()
        if not self._size then
            self._size = { w = 0, h = 0 }
            for _, widget in ipairs(self) do
                local s = widget:getSize()
                if self._size.h < s.h then self._size.h = s.h end
                if self._size.w < s.w then self._size.w = s.w end
            end
        end
        return self._size
    end
    function OverlapGroup:init()
        self:getSize()
        if self.dimen then
            if self.dimen.w then self._size.w = self.dimen.w end
            if self.dimen.h then self._size.h = self.dimen.h end
        end
        self.dimen = { x = 0, y = 0, w = self._size.w, h = self._size.h }
    end
    function OverlapGroup:paintTo(bb, x, y)
        local size = self:getSize()
        for _, wget in ipairs(self) do
            local ws = wget:getSize()
            local align = wget.overlap_align
            if BD.mirroredUILayout() and self.allow_mirroring then
                if align == "right" then
                    align = "left"
                elseif align == "center" then
                    align = "center"
                elseif wget.overlap_offset then
                    wget.overlap_offset[1] = size.w - ws.w - wget.overlap_offset[1]
                else
                    align = "right"
                end
            end
            if align == "right" then
                wget:paintTo(bb, x + size.w - ws.w, y)
            elseif align == "center" then
                wget:paintTo(bb, x + math.floor((size.w - ws.w) / 2), y)
            elseif wget.overlap_offset then
                wget:paintTo(bb, x + wget.overlap_offset[1], y + wget.overlap_offset[2])
            else
                wget:paintTo(bb, x, y)
            end
        end
    end
    return WidgetContainer, HorizontalSpan, HorizontalGroup, OverlapGroup
end

function M.with(F, kind, mirrored, fn)
    local W = F.Widget
    local had = {}
    for _, n in ipairs(NAMES) do had[n] = package.loaded[n] end
    local had_size, had_paint = rawget(W, "getSize"), rawget(W, "paintTo")
    local ok, err = pcall(function()
        local BD = { mirroredUILayout = function() return mirrored end }
        package.loaded["ui/bidi"] = BD
        if not had_size then W.getSize = function(self) return self.dimen end end
        if not had_paint then W.paintTo = function() end end
        if kind == "koreader" then
            -- KOReader's own files, read now so each takes this ui/bidi.
            local util = setmetatable({ arrayReverse = reverse }, { __index = had["util"] })
            package.loaded["util"] = util
            for _, n in ipairs({ "ui/widget/container/widgetcontainer", "ui/widget/horizontalspan",
                                 "ui/widget/horizontalgroup", "ui/widget/overlapgroup" }) do
                package.loaded[n] = assert(loadfile(M.KO .. n .. ".lua"))()
            end
        else
            local WC, HS, HG, OG = copyGroups(W, BD)
            package.loaded["ui/widget/container/widgetcontainer"] = WC
            package.loaded["ui/widget/horizontalspan"] = HS
            package.loaded["ui/widget/horizontalgroup"] = HG
            package.loaded["ui/widget/overlapgroup"] = OG
        end
        fn()
    end)
    for _, n in ipairs(NAMES) do package.loaded[n] = had[n] end
    W.getSize, W.paintTo = had_size, had_paint
    if not ok then error(err, 0) end
end

-- booksGroup(row) -> the row's books group: its HorizontalGroup.
local function booksGroup(row)
    for _, ch in ipairs(row) do
        if ch.align == "top" and ch.allow_mirroring ~= nil then return ch end
    end
    error("no books group in the row")
end
M.booksGroup = booksGroup

-- paintRecording(row, bb) -> at, group: paints the row at 0,0 into bb and
-- notes the x each child of its books group is painted at (at[child]).
-- Call inside with().
function M.paintRecording(row, bb)
    local group = booksGroup(row)
    local at, had = {}, {}
    for _, ch in ipairs(group) do
        local orig = ch.paintTo
        had[#had + 1] = { ch, rawget(ch, "paintTo") }
        ch.paintTo = function(self, b, x, y)
            at[self] = x
            return orig(self, b, x, y)
        end
    end
    local ok, err = pcall(row.paintTo, row, bb, 0, 0)
    for _, h in ipairs(had) do h[1].paintTo = h[2] end
    if not ok then error(err, 0) end
    return at, group
end

-- drawnX(row) -> at, group: where the row at 0,0 draws each child of its
-- books group (at[child]), painting nothing: the row lays the group out as
-- a paint would, and every other child, and each of the group's, is left
-- unpainted. Call inside with().
function M.drawnX(row)
    local group = booksGroup(row)
    local at, had = {}, {}
    for _, ch in ipairs(row) do
        if ch ~= group then
            had[#had + 1] = { ch, rawget(ch, "paintTo") }
            ch.paintTo = function() end
        end
    end
    for _, ch in ipairs(group) do
        had[#had + 1] = { ch, rawget(ch, "paintTo") }
        ch.paintTo = function(self, _bb, x) at[self] = x end
    end
    local ok, err = pcall(row.paintTo, row, {}, 0, 0)
    for _, h in ipairs(had) do h[1].paintTo = h[2] end
    if not ok then error(err, 0) end
    return at, group
end

return M
