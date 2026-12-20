-- lib/bookshelf_guide_viewer.lua
-- The Bookshelf guide on the device: one page of the docs site at a time in
-- KOReader's HTML widget (MuPDF), laid out like the site. A title bar with the
-- page's name and a menu button (Contents, On this page, Search, Home, text
-- size), the page itself, and a footer with Back and the previous and next
-- pages, as the site's footer has them.
--
-- The pages come from lib/bookshelf_guide's bundle: body-only HTML, links to
-- other pages as bsg:<page>.html#anchor, links to a heading on the same page
-- as #anchor (MuPDF resolves those to a page of its own layout), and every
-- other link a web address, offered as a QR code since the device may have no
-- browser. A link to a heading on another page finds the heading by its title
-- in MuPDF's outline, which MuPDF builds from the page's headings.
--
-- Turning: swipe left/right or tap the right/left half, as in a book; past
-- the last screen of a page, the next page.

local Button = require("ui/widget/button")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Blitbuffer = require("ffi/blitbuffer")
local Screen = Device.screen
local _ = require("lib/bookshelf_i18n").gettext
local T = require("ffi/util").template

local GuideViewer = InputContainer:extend{
    covers_fullscreen = true,
    dir = nil,          -- the unpacked guide
    guide = nil,        -- its guide.json, parsed
    start = nil,        -- page to open on (else the last one read, else home)
}

local FONT_KEY = "guide_font_size"
local LAST_KEY = "guide_last_page"
local FONT_STEPS = { 14, 16, 18, 20, 22, 25, 28 }
local FONT_DEFAULT = 18

local function store() return require("lib/bookshelf_settings_store") end

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function norm(s)
    return (tostring(s or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""):lower())
end

-- The nav tree's pages in reading order (the site's previous / next).
local function flatten(nav, out)
    out = out or {}
    for _i, n in ipairs(nav or {}) do
        if n.page then out[#out + 1] = n.page end
        if n.children then flatten(n.children, out) end
    end
    return out
end
GuideViewer._flatten = flatten

-- parseLink(uri) -> "page", file, anchor | "web", uri | nil
function GuideViewer.parseLink(uri)
    if type(uri) ~= "string" then return nil end
    local file, frag = uri:match("^bsg:([^#]*)#?(.*)$")
    if file then
        if file == "" or file:find("%.%.") or file:find("^/") then return nil end
        return "page", file, frag ~= "" and frag or nil
    end
    if uri:find("^https?://") then return "web", uri end
    return nil
end

-- anchorPage(toc, outline, id) -> the layout page holding heading `id`, or nil.
-- toc: the bundle's list for this page ({id, title}); outline: MuPDF's
-- getToc() ({title, page}). Matched by title; a title used twice is matched
-- by its turn.
function GuideViewer.anchorPage(toc, outline, id)
    if type(toc) ~= "table" or type(outline) ~= "table" or not id then return nil end
    local title, nth = nil, 0
    for _i, e in ipairs(toc) do
        if e.title and norm(e.title) ~= "" then
            if title == nil and e.id == id then title = norm(e.title) end
        end
    end
    if not title then return nil end
    for _i, e in ipairs(toc) do
        if norm(e.title) == title then
            nth = nth + 1
            if e.id == id then break end
        end
    end
    local seen = 0
    for _i, e in ipairs(outline) do
        if norm(e.title) == title then
            seen = seen + 1
            if seen == nth then return e.page end
        end
    end
    return nil
end

function GuideViewer:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.order = flatten(self.guide.nav)
    self.css = readFile(self.dir .. "/style.css") or ""
    self.history = {}
    local fs = tonumber(store().read(FONT_KEY))
    self.font_size = fs or FONT_DEFAULT
    if Device:isTouchDevice() then
        self.ges_events = {
            Swipe = { GestureRange:new{ ges = "swipe", range = function() return self.dimen end } },
        }
    end
    if Device:hasKeys() then
        self.key_events = {
            Close      = { { Device.input.group.Back } },
            GuideFwd   = { { Device.input.group.PgFwd } },
            GuideBack  = { { Device.input.group.PgBack } },
            GuideMenu  = { { "Menu" } },
        }
    end
    if Device:hasDPad() then
        self.key_events.GuideUp    = { { "Up" } }
        self.key_events.GuideDown  = { { "Down" } }
        self.key_events.GuideLeft  = { { "Left" } }
        self.key_events.GuideRight = { { "Right" } }
        self.key_events.GuidePress = { { "Press" } }
    end
    local start = self.start
    if not (start and self.guide.pages[start]) then
        local last = store().read(LAST_KEY)
        start = (type(last) == "string" and self.guide.pages[last]) and last or self.guide.home
    end
    -- A page listed but gone from disk (a half-deleted guide): home instead.
    -- With no page at all there is nothing to lay out, and show() leaves it.
    if not self:_open(start) and not (start ~= self.guide.home and self:_open(self.guide.home)) then
        self.broken = true
    end
end

function GuideViewer:_indexOf(file)
    for i, f in ipairs(self.order) do if f == file then return i end end
end

function GuideViewer:_title(file)
    local p = self.guide.pages[file]
    return p and type(p.title) == "string" and p.title or file
end

-- Lays the viewer out around the current page's body.
function GuideViewer:_build(html)
    local W, H = self.dimen.w, self.dimen.h
    local TitleBar = require("ui/widget/titlebar")
    local sub = _("Bookshelf guide")
    if self.guide.version then sub = T(_("Bookshelf %1 guide"), self.guide.version) end
    self.title_bar = TitleBar:new{
        width = W,
        title = self:_title(self.file),
        subtitle = sub,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function() self:_showMenu() end,
        close_callback = function() self:_close() end,
        with_bottom_line = true,
        show_parent = self,
    }
    local idx = self:_indexOf(self.file)
    local prev = idx and self.order[idx - 1]
    local nxt = idx and self.order[idx + 1]
    local bw = math.floor(W / 3)
    local function btn(text, enabled, cb, w)
        return Button:new{
            text = text, enabled = enabled, callback = cb, width = w,
            bordersize = 0, radius = 0, text_font_bold = false, show_parent = self,
        }
    end
    local footer = HorizontalGroup:new{
        btn(_("Back"), #self.history > 0, function() self:_back() end, W - 2 * bw),
        btn(prev and ("\u{2039} " .. self:_title(prev)) or "\u{2039}", prev ~= nil,
            function() self:_go(prev) end, bw),
        btn(nxt and (self:_title(nxt) .. " \u{203A}") or "\u{203A}", nxt ~= nil,
            function() self:_go(nxt) end, bw),
    }
    local line = LineWidget:new{ dimen = Geom:new{ w = W, h = Size.line.thin }, background = Blitbuffer.COLOR_GRAY }
    local pad = Size.padding.large
    local body_h = H - self.title_bar:getHeight() - footer:getSize().h - line:getSize().h - 2 * Size.padding.small
    local ScrollHtmlWidget = require("ui/widget/scrollhtmlwidget")
    self.body = ScrollHtmlWidget:new{
        html_body = html,
        css = self.css,
        default_font_size = Screen:scaleBySize(self.font_size),
        width = W - 2 * pad,
        height = body_h,
        dialog = self,
        html_resource_directory = self.dir,
        html_link_tapped_callback = function(link) self:_onLink(link) end,
    }
    -- The page buttons are the viewer's, which goes on to the next page of
    -- the guide after the last screen of this one.
    self.body.key_events = {}
    self._foot_btns = { footer[1], footer[2], footer[3] }
    self._links, self._key_at = nil, nil
    self[1] = FrameContainer:new{
        width = W, height = H, padding = 0, bordersize = 0, margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "center",
            self.title_bar,
            FrameContainer:new{
                padding = 0, padding_left = pad, padding_right = pad,
                padding_top = Size.padding.small, padding_bottom = Size.padding.small,
                bordersize = 0, margin = 0,
                self.body,
            },
            line,
            footer,
        },
    }
end

function GuideViewer:_open(file, anchor)
    local html = readFile(self.dir .. "/pages/" .. file)
    if not html then
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{ text = _("That page isn't in the guide on this device. Check for a newer guide.") })
        return false
    end
    self.file = file
    self:_freeBody()
    self:_build(html)
    if anchor then
        local hb = self.body.htmlbox_widget
        local ok, outline = pcall(function() return hb.document:getToc() end)
        local page = ok and GuideViewer.anchorPage((self.guide.pages[file] or {}).toc, outline, anchor)
        if page then self:_setPage(page, true) end
    end
    -- In memory only: a save rewrites the whole settings file (a tenth of a
    -- second on a Kindle), and this runs on every page turned to. Written
    -- when the viewer goes (_close, onCloseWidget).
    store().saveDeferred(LAST_KEY, file)
    UIManager:setDirty(self, "ui")
    return true
end

-- Goes to another page, remembering where we were for Back.
function GuideViewer:_go(file, anchor)
    if not file then return end
    -- Recorded first, so the footer laid out for the new page has Back.
    table.insert(self.history, { file = self.file, page = self:_page() })
    if not self:_open(file, anchor) then table.remove(self.history) end
end

function GuideViewer:_back()
    local h = table.remove(self.history)
    if not h then return end
    if self:_open(h.file) and h.page and h.page > 1 then self:_setPage(h.page) end
end

function GuideViewer:_page()
    local hb = self.body and self.body.htmlbox_widget
    return hb and hb.page_number or 1
end

function GuideViewer:_pageCount()
    local hb = self.body and self.body.htmlbox_widget
    return hb and hb.page_count or 1
end

function GuideViewer:_setPage(n, quiet)
    local hb = self.body.htmlbox_widget
    n = math.max(1, math.min(n, hb.page_count))
    hb:setPageNumber(n)
    self.body:_updateScrollBar()
    hb:freeBb()
    hb:_render()
    self._links, self._key_at = nil, nil
    if not quiet then UIManager:setDirty(self, "partial") end
end

-- Forward a screen; past the last one, the next page.
function GuideViewer:_forward()
    if self:_page() < self:_pageCount() then return self:_setPage(self:_page() + 1) end
    local idx = self:_indexOf(self.file)
    if idx and self.order[idx + 1] then self:_go(self.order[idx + 1]) end
end

function GuideViewer:_backward()
    if self:_page() > 1 then return self:_setPage(self:_page() - 1) end
end

-- ── The keys ────────────────────────────────────────────────────────────────
-- Down and Up go link by link through the screen, then a screen on or back,
-- as a browser's do; past the first and the last screen they reach the title
-- bar's buttons and the footer's, where Left and Right move along. Press
-- follows the link or taps the button. The cursor (_key_at) is { zone, i }:
-- "top" (title bar), "text" (the screen's links; none: just the text) or
-- "foot"; nil until the first key, and after a page or a screen is turned to.

-- _screenLinks() -> the links on the screen shown, each once, in reading
-- order: { link =, x =, y =, w =, h = }, from the text's corner. A link over
-- two lines is two boxes to MuPDF, and the first stands for both.
function GuideViewer:_screenLinks()
    if self._links then return self._links end
    local hb = self.body and self.body.htmlbox_widget
    local out = {}
    pcall(function()
        local page = hb.document:openPage(hb.page_number)
        local links = page:getPageLinks()
        page:close()
        for _i, l in ipairs(links or {}) do
            out[#out + 1] = { link = l, x = l.x0, y = l.y0, w = l.x1 - l.x0, h = l.y1 - l.y0 }
        end
    end)
    table.sort(out, function(a, b)
        if math.abs(a.y - b.y) > 4 then return a.y < b.y end
        return a.x < b.x
    end)
    self._links = GuideViewer.oneEach(out)
    return self._links
end

-- oneEach(links) -> links without a box that carries on the one before it.
function GuideViewer.oneEach(links)
    local out = {}
    for _i, l in ipairs(links) do
        local last = out[#out]
        if not (last and last.link.uri == l.link.uri and last.link.page == l.link.page
                and l.y - last.y <= 2 * last.h) then
            out[#out + 1] = l
        end
    end
    return out
end

-- _keyRow(zone) -> the stops in a zone, left to right (top to bottom for the
-- text's): { rect = function() -> x, y, w, h, act = function }.
function GuideViewer:_keyRow(zone)
    local out = {}
    local function button(b, act)
        if not b or b.enabled == false then return end
        out[#out + 1] = { act = act, rect = function()
            local d = b.dimen
            if d and d.x then return d.x, d.y, d.w, d.h end
        end }
    end
    if zone == "top" then
        button(self.title_bar.left_button, function() self:_showMenu() end)
        button(self.title_bar.right_button, function() self:_close() end)
    elseif zone == "foot" then
        for _i, b in ipairs(self._foot_btns or {}) do button(b, b.callback) end
    else
        local hb = self.body and self.body.htmlbox_widget
        for _i, l in ipairs(self:_screenLinks()) do
            out[#out + 1] = { act = function() self:_onLink(l.link) end, rect = function()
                local d = hb and hb.dimen
                if d and d.x then return d.x + l.x, d.y + l.y, l.w, l.h end
            end }
        end
    end
    return out
end

function GuideViewer:_keyTo(zone, i)
    self._key_at = { zone = zone, i = i or 1 }
    UIManager:setDirty(self, "ui")
    return true
end

-- _keyStep(dir): Down (1) or Up (-1).
function GuideViewer:_keyStep(dir)
    local at = self._key_at
    local zone = at and at.zone or "text"
    local links = self:_keyRow("text")
    if zone == "text" then
        local i = at and at.i + dir or (dir > 0 and 1 or #links)
        if i >= 1 and i <= #links then return self:_keyTo("text", i) end
        local n = self:_page() + dir
        if n >= 1 and n <= self:_pageCount() then
            self:_setPage(n)
            -- Up lands on the last link of the screen before.
            if dir < 0 then self._key_at = { zone = "text", i = #self:_keyRow("text") + 1 } end
            return true
        end
        return self:_keyTo(dir > 0 and "foot" or "top", 1)
    end
    -- From the title bar down, or the footer up, back into the text.
    if (zone == "top") == (dir > 0) then
        if #links == 0 then
            self._key_at = { zone = "text", i = dir > 0 and 0 or 1 }
            UIManager:setDirty(self, "ui")
            return true
        end
        return self:_keyTo("text", dir > 0 and 1 or #links)
    end
    return true
end

function GuideViewer:_keySide(dir)
    local at = self._key_at
    if not at or at.zone == "text" then return self:_keyStep(dir) end
    -- The bars are mirrored in a right-to-left UI: by where they are drawn.
    local row = self:_keyRow(at.zone)
    local first, last = row[1] and row[1].rect(), row[#row] and row[#row].rect()
    if first and last and first > last then dir = -dir end
    return self:_keyTo(at.zone, math.max(1, math.min(#row, at.i + dir)))
end

function GuideViewer:onGuideUp()    return self:_keyStep(-1) end
function GuideViewer:onGuideDown()  return self:_keyStep(1) end
function GuideViewer:onGuideLeft()  return self:_keySide(-1) end
function GuideViewer:onGuideRight() return self:_keySide(1) end
function GuideViewer:onGuidePress()
    local at = self._key_at
    local stop = at and self:_keyRow(at.zone)[at.i]
    if stop then stop.act() end
    return true
end
function GuideViewer:onGuideFwd()  self:_forward(); return true end
function GuideViewer:onGuideBack() self:_backward(); return true end
function GuideViewer:onGuideMenu() self:_showMenu(); return true end

function GuideViewer:paintTo(bb, x, y)
    InputContainer.paintTo(self, bb, x, y)
    local at = self._key_at
    local stop = at and self:_keyRow(at.zone)[at.i]
    local rx, ry, rw, rh
    if stop then rx, ry, rw, rh = stop.rect() end
    if not rx then return end
    -- Round a link rather than over its words.
    local Kit = require("lib/bookshelf_popup_kit")
    local out = at.zone == "text" and Kit.focusWidth() or 0
    rx, ry = math.floor(rx - out), math.floor(ry - out)
    Kit.invertRing(bb, rx, ry, math.ceil(rw + 2 * out), math.ceil(rh + 2 * out), Kit.focusWidth(), Kit.focusWidth())
end

function GuideViewer:onSwipe(_arg, ges)
    local dir = ges and ges.direction
    if dir == "west" then self:_forward(); return true end
    if dir == "east" then self:_backward(); return true end
    -- north/south: the HTML widget scrolls itself
end

function GuideViewer:_onLink(link)
    if type(link) ~= "table" then return end
    if link.page then
        -- A heading on this page: MuPDF's pages count from 0.
        return self:_setPage(link.page + 1)
    end
    local kind, a, b = GuideViewer.parseLink(link.uri)
    if kind == "page" then
        if not self.guide.pages[a] then
            local InfoMessage = require("ui/widget/infomessage")
            return UIManager:show(InfoMessage:new{ text = _("That page isn't in the guide on this device. Check for a newer guide.") })
        end
        if a == self.file then
            local hb = self.body.htmlbox_widget
            local ok, outline = pcall(function() return hb.document:getToc() end)
            local page = ok and b and GuideViewer.anchorPage((self.guide.pages[a] or {}).toc, outline, b)
            return self:_setPage(page or 1)
        end
        return self:_go(a, b)
    elseif kind == "web" then
        return self:_showWebLink(a)
    end
end

function GuideViewer:_showWebLink(url)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dlg
    dlg = ButtonDialog:new{
        title = T(_("This link opens on the web:\n%1"), url),
        buttons = {
            {
                { text = _("Close"), callback = function() UIManager:close(dlg) end },
                { text = _("Show QR code"), callback = function()
                    UIManager:close(dlg)
                    local QRMessage = require("ui/widget/qrmessage")
                    local side = math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * 0.6)
                    UIManager:show(QRMessage:new{ text = url, width = side, height = side })
                end },
            },
        },
    }
    UIManager:show(dlg)
end

-- A list in KOReader's own Menu, full screen.
function GuideViewer:_showList(title, items)
    local Menu = require("ui/widget/menu")
    local menu
    menu = Menu:new{
        title = title,
        item_table = items,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        is_borderless = true,
        is_popout = false,
        covers_fullscreen = true,
        single_line = true,
        close_callback = function() UIManager:close(menu) end,
    }
    for _i, it in ipairs(items) do
        local cb = it.callback
        if cb then it.callback = function() UIManager:close(menu); cb() end end
    end
    UIManager:show(menu)
end

function GuideViewer:_showContents()
    local items, current = {}, nil
    local function walk(nodes, depth)
        for _i, n in ipairs(nodes) do
            local indent = string.rep("    ", depth)
            if n.page then
                local title = type(n.title) == "string" and n.title or self:_title(n.page)
                items[#items + 1] = { text = indent .. title, callback = function()
                    if n.page ~= self.file then self:_go(n.page) end end }
                if n.page == self.file then current = #items end
            elseif n.children then
                local first = flatten(n.children)[1]
                items[#items + 1] = { text = indent .. tostring(type(n.title) == "string" and n.title or ""), bold = true, callback = first and function()
                    if first ~= self.file then self:_go(first) end end or nil }
                walk(n.children, depth + 1)
            end
        end
    end
    walk(self.guide.nav, 0)
    items.current = current
    self:_showList(_("Contents"), items)
end

function GuideViewer:_showOnThisPage()
    local toc = (self.guide.pages[self.file] or {}).toc or {}
    local items = {}
    local hb = self.body.htmlbox_widget
    local ok, outline = pcall(function() return hb.document:getToc() end)
    for _i, e in ipairs(toc) do
        items[#items + 1] = { text = string.rep("    ", (tonumber(e.level) or 1) - 1) .. tostring(e.title), callback = function()
            local page = ok and GuideViewer.anchorPage(toc, outline, e.id)
            self:_setPage(page or 1)
        end }
    end
    self:_showList(self:_title(self.file), items)
end

-- Plain text of a page body, for search.
local function plain(html)
    return (html:gsub("<[^>]*>", " "):gsub("&nbsp;", " "):gsub("&amp;", "&"):gsub("&lt;", "<")
        :gsub("&gt;", ">"):gsub("&#39;", "'"):gsub("&quot;", '"'):gsub("%s+", " "))
end

-- search(term) -> { {file, title, snippet} } over every page, in reading order.
function GuideViewer:search(term)
    local q = norm(term)
    local out = {}
    if q == "" then return out end
    local files = {}
    for _i, f in ipairs(self.order) do files[#files + 1] = f end
    for f in pairs(self.guide.pages) do
        if not self:_indexOf(f) then files[#files + 1] = f end
    end
    for _i, f in ipairs(files) do
        local html = readFile(self.dir .. "/pages/" .. f)
        if html then
            local text = plain(html)
            local at = text:lower():find(q, 1, true)
            if at then
                local s = math.max(1, at - 40)
                local snippet = text:sub(s, at + #q + 60):gsub("^%S*%s", ""):gsub("%s%S*$", "")
                out[#out + 1] = { file = f, title = self:_title(f), snippet = snippet }
            end
        end
    end
    return out
end

-- The first screen of the page on display that holds `term`, or nil.
function GuideViewer:_screenWith(term)
    local q = norm(term)
    local hb = self.body.htmlbox_widget
    for i = 1, hb.page_count do
        local ok, words = pcall(function()
            local p = hb.document:openPage(i)
            local t = p:getPageText()
            p:close()
            return t
        end)
        if ok and type(words) == "table" then
            local parts = {}
            for _l, line in ipairs(words) do
                for _w, w in ipairs(line) do parts[#parts + 1] = w.word end
            end
            if table.concat(parts, " "):lower():find(q, 1, true) then return i end
        end
    end
end

function GuideViewer:_showSearch()
    local InputDialog = require("ui/widget/inputdialog")
    local dlg
    dlg = InputDialog:new{
        title = _("Search the guide"),
        input = self._last_search or "",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
            { text = _("Search"), is_enter_default = true, callback = function()
                local term = dlg:getInputText()
                UIManager:close(dlg)
                self._last_search = term
                local hits = self:search(term)
                if #hits == 0 then
                    local InfoMessage = require("ui/widget/infomessage")
                    return UIManager:show(InfoMessage:new{ text = T(_("Nothing in the guide matches \"%1\"."), term) })
                end
                local items = {}
                for _i, h in ipairs(hits) do
                    items[#items + 1] = { text = h.title .. ": " .. h.snippet, callback = function()
                        if h.file ~= self.file then self:_go(h.file) end
                        local n = self:_screenWith(term)
                        if n then self:_setPage(n) end
                    end }
                end
                self:_showList(T(_("Search: %1"), term), items)
            end },
        } },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function GuideViewer:_setFont(delta)
    local at = 1
    for i, v in ipairs(FONT_STEPS) do if v <= self.font_size then at = i end end
    local n = FONT_STEPS[math.max(1, math.min(#FONT_STEPS, at + delta))]
    if n == self.font_size then return end
    -- Keep roughly the same place in the page.
    local ratio = (self:_page() - 1) / math.max(1, self:_pageCount())
    self.font_size = n
    store().saveDeferred(FONT_KEY, n)
    self:_open(self.file)
    self:_setPage(math.floor(ratio * self:_pageCount()) + 1)
end

function GuideViewer:_showMenu()
    local ButtonDialog = require("ui/widget/buttondialog")
    local dlg
    local function act(fn) return function() UIManager:close(dlg); fn() end end
    local toc = (self.guide.pages[self.file] or {}).toc or {}
    dlg = ButtonDialog:new{
        buttons = {
            { { text = _("Contents"), callback = act(function() self:_showContents() end) } },
            { { text = _("On this page"), enabled = #toc > 0, callback = act(function() self:_showOnThisPage() end) } },
            { { text = _("Search"), callback = act(function() self:_showSearch() end) } },
            { { text = _("Home"), enabled = self.file ~= self.guide.home,
                callback = act(function() self:_go(self.guide.home) end) } },
            {
                { text = _("Smaller text"), callback = function() self:_setFont(-1) end },
                { text = _("Larger text"), callback = function() self:_setFont(1) end },
            },
        },
    }
    UIManager:show(dlg)
end

function GuideViewer:onClose()
    if #self.history > 0 then self:_back() else self:_close() end
    return true
end

function GuideViewer:_close()
    pcall(function() store().flush() end)
    UIManager:close(self, "flashui")
end

-- The page's MuPDF document and bitmap, released when the page goes.
function GuideViewer:_freeBody()
    local hb = self.body and self.body.htmlbox_widget
    if hb and hb.free then pcall(function() hb:free() end) end
    self.body = nil
end

function GuideViewer:onCloseWidget()
    self:_freeBody()
    -- The last page and text size, saved in memory as they changed.
    pcall(function() store().flushPending() end)
end

-- show(opts) -> the viewer, or nil when there is no guide on the device.
function GuideViewer.show(opts)
    local Guide = require("lib/bookshelf_guide")
    local g = Guide.installed()
    if not g then return nil end
    local v = GuideViewer:new{ dir = Guide.dir(), guide = g, start = opts and opts.page }
    if v.broken then return nil end
    UIManager:show(v, "flashui")
    return v
end

return GuideViewer
