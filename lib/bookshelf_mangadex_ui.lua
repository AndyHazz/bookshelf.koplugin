--[[
bookshelf_mangadex_ui.lua -- the MangaDex shelves' dialogs and menu: which
list a shelf shows, a title's and a chapter's details (with the downloads),
signing in, and Bookshelf > Online tools > MangaDex.
]]

local A = require("lib/bookshelf_mangadex_api")
local Src = require("lib/bookshelf_mangadex_source")
local Store = require("lib/bookshelf_mangadex_store")
local Account = require("lib/bookshelf_mangadex_account")

local function _(s) return require("lib/bookshelf_i18n").gettext(s) end
local function T(s, ...) return require("ffi/util").template(s, ...) end
local function UIManager() return require("ui/uimanager") end

local M = {}

-- ── Lists ─────────────────────────────────────────────────────────────────

M.STATUS_LABELS = {
    reading = function() return _("Reading") end,
    plan_to_read = function() return _("Plan to read") end,
    completed = function() return _("Completed") end,
    on_hold = function() return _("On hold") end,
    re_reading = function() return _("Re-reading") end,
    dropped = function() return _("Dropped") end,
}

-- MangaDex's own words for a title's state and readership, translatable.
M.PUB_STATUS = {
    ongoing = function() return _("Ongoing") end,
    completed = function() return _("Completed") end,
    hiatus = function() return _("On hiatus") end,
    cancelled = function() return _("Canceled") end,
}
M.DEMOGRAPHIC = {
    shounen = function() return _("Shounen") end,
    shoujo = function() return _("Shoujo") end,
    seinen = function() return _("Seinen") end,
    josei = function() return _("Josei") end,
}

-- MangaDex's own lists (A.CURATED): their names here, not the lists' own
-- titles, which change ("Seasonal: Fall 2026").
M.CURATED_LABELS = {
    seasonal    = { list = function() return _("Seasonal") end, shelf = function() return _("Seasonal manga") end },
    recommended = { list = function() return _("Staff picks") end, shelf = function() return _("Staff picks") end },
    featured    = { list = function() return _("Featured by supporters") end,
                    shelf = function() return _("Featured by supporters") end },
}

-- listName(source) -> the list as the reader knows it.
function M.listName(source)
    source = source or {}
    local l = source.list
    if l == "popular" then return _("Popular") end
    if l == "trending" then return _("Popular this month") end
    if l == "latest" then return _("Latest updates") end
    if l == "newest" then return _("Recently added") end
    if l == "rated" then return _("Top rated") end
    if l == "downloaded" then return _("Downloaded") end
    if l == "follows" then return _("Followed") end
    if l == "search" then return T(_("Search: %1"), source.query or "") end
    if l == "mdlist" then
        local c = M.CURATED_LABELS[source.curated or ""]
        if c then return c.list() end
        return source.list_name or _("MangaDex list")
    end
    if l == "updates" then return _("New for you") end
    if l == "genre" then
        local names = table.concat(source.tag_names or {}, ", ")
        if source.exclude_names and #source.exclude_names > 0 then
            if names == "" then return T(_("Not %1"), table.concat(source.exclude_names, ", ")) end
            return T(_("%1, not %2"), names, table.concat(source.exclude_names, ", "))
        end
        return names ~= "" and names or _("Tags")
    end
    if l == "similar" then return T(_("More like %1"), source.like or "") end
    if l == "related" then return T(_("Related to %1"), source.like or "") end
    if l == "author" then return source.author_name or _("Author") end
    if l == "status" then
        local f = M.STATUS_LABELS[source.status or ""]
        return f and f() or _("Reading list")
    end
    return _("MangaDex")
end

-- baseName(source) -> the list's own name for a shelf.
local function baseName(source)
    local l = source.list
    if l == "popular" then return _("Popular manga") end
    if l == "trending" then return _("Popular this month") end
    if l == "latest" then return _("New chapters") end
    if l == "newest" then return _("New manga") end
    if l == "rated" then return _("Top rated manga") end
    if l == "downloaded" then return _("Downloaded manga") end
    if l == "follows" then return _("Followed manga") end
    if l == "search" then return source.query or _("Manga") end
    if l == "updates" then return _("New for you") end
    local c = l == "mdlist" and M.CURATED_LABELS[source.curated or ""]
    if c then return c.shelf() end
    return M.listName(source)
end

-- shelfName(source) -> a name for a shelf of this list: the list's, with
-- its filters after it ("Popular manga: Shounen, Completed"), so two shelves
-- of one list can be told apart. The sort is left out: rarely what tells
-- them apart, and it made the names long.
function M.shelfName(source)
    source = source or {}
    local base = baseName(source)
    if not M.sortable(source) then return base end
    local f = A.filters(source)
    local parts = {}
    local function add(list, labels)
        for _i, k in ipairs(list or {}) do
            local lf = labels[k]
            parts[#parts + 1] = lf and lf() or tostring(k)
        end
    end
    add(f.demographic, M.DEMOGRAPHIC)
    add(f.pub_status, M.PUB_STATUS)
    add(f.origin, M.ORIGIN_LABELS)
    if f.year then parts[#parts + 1] = tostring(f.year) end
    if #parts == 0 then return base end
    return T(_("%1: %2"), base, table.concat(parts, ", "))
end

-- autoNamed(label, old) -> the shelf still has a name it was given, not one
-- the reader chose: none, the editor's "New shelf", the source's own
-- "MangaDex", or the automatic name it had (old).
local function autoNamed(label, old)
    return label == nil or label == "" or label == old or label == _("New shelf")
        or label == "New chip" or label == _("MangaDex")
end
M._autoNamed = autoNamed

local function closeAnd(dialog, fn)
    return function()
        UIManager():close(dialog)
        if fn then fn() end
    end
end

local function askText(title, hint, value, cb)
    local InputDialog = require("ui/widget/inputdialog")
    local d
    d = InputDialog:new{
        title = title, input = value or "", input_hint = hint,
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager():close(d) cb(nil) end },
            { text = _("OK"), is_enter_default = true, callback = function()
                local text = d:getInputText()
                UIManager():close(d)
                cb(text)
            end },
        } },
    }
    UIManager():show(d)
    d:onShowKeyboard()
end
M.askText = askText

-- pick(draft, done) -- the shelf source picker's MangaDex row: which list.
function M.pick(draft, done)
    local d
    local answered = false
    local old_name = draft.source and draft.source.list and M.shelfName(draft.source) or nil
    local function closeD()
        local ok, Editor = pcall(require, "lib/bookshelf_chip_editor")
        if ok and Editor._closeMenu then Editor._closeMenu(d) else UIManager():close(d) end
    end
    local function choose(fields)
        answered = true
        closeD()
        local function apply()
            draft.source = draft.source or {}
            draft.source.kind = Src.ID
            -- A sort is a choice on the list it was picked on; the filters
            -- only mean something on a catalogue list.
            draft.source.sort = nil
            if not M.sortable({ list = fields.list }) then
                draft.source.pub_status, draft.source.demographic = nil, nil
                draft.source.year, draft.source.origin = nil, nil
            end
            draft.source.list, draft.source.query = fields.list, fields.query
            draft.source.list_id, draft.source.status = fields.list_id, fields.status
            draft.source.list_name = fields.list_name
            draft.source.curated = fields.curated
            draft.source.tags, draft.source.exclude = fields.tags, fields.exclude
            draft.source.tag_names, draft.source.exclude_names = fields.tag_names, fields.exclude_names
            -- A shelf the reader named keeps its name.
            if autoNamed(draft.label, old_name) then
                draft.label = M.shelfName(draft.source)
            end
            done()
        end
        if fields.list == "search" then
            askText(_("Search MangaDex"), _("Title"), draft.source and draft.source.query, function(text)
                text = text and text:match("^%s*(.-)%s*$")
                if not text or text == "" then return done(false) end
                fields.query = text
                apply()
            end)
        elseif fields.list == "genre" then
            -- Over the source picker: the genre picker, its own page.
            M.genrePicker(draft.source, function(chosen)
                if not chosen then return done(false) end
                for k, v in pairs(chosen) do fields[k] = v end
                apply()
            end)
        elseif fields.list == "mdlist" and fields.list_id then
            -- One of MangaDex's own lists: nothing to ask.
            apply()
        elseif fields.list == "mdlist" then
            askText(_("A MangaDex list"), _("Paste the list's link or id"), nil, function(text)
                local id = A.uuidIn(text)
                if not id then
                    if text then Src.notify(_("That does not look like a MangaDex list link.")) end
                    return done(false)
                end
                fields.list_id = id
                if not Src.online() then return apply() end
                -- Looked up now: its name names the shelf, and a list that is
                -- private or gone is caught here, not left as an empty shelf.
                local busy = require("ui/widget/infomessage"):new{ text = _("Looking up the list…") }
                UIManager():show(busy)
                Src.requestList({ kind = Src.ID, list = "mdlist", list_id = id }, 0, Src.PAGE, function(res, err)
                    UIManager():close(busy)
                    if err == "not_found" or err == "forbidden" then
                        Src.notify(Account.signedIn()
                            and _("MangaDex could not find that list. A private list only opens for its owner.")
                            or _("MangaDex could not find that list. If it is your private list, sign in first."))
                        return done(false)
                    end
                    fields.list_name = type(res) == "table" and res.name or nil
                    apply()
                end)
            end)
        else
            apply()
        end
    end
    -- A page of the shelf editor (STYLE.md: a menu inside the editor is a
    -- page of it), grouped by what the lists are.
    local cur = draft.source or {}
    local CHEV = " \xE2\x80\xBA"
    local function chip(text, fields, more)
        local on = cur.kind == Src.ID and cur.list == fields.list
            and (fields.status == nil or cur.status == fields.status)
            -- a list of MangaDex's own is not "A MangaDex list" (pasted)
            and (fields.list ~= "mdlist" or cur.curated == fields.curated)
        return { text = text .. (more and CHEV or ""), on = on, callback = function() choose(fields) end }
    end
    local function page()
        local blocks = {}
        local function add(b) blocks[#blocks + 1] = b end
        add({ type = "heading", text = _("Browse") })
        add({ type = "chips", items = {
            chip(_("Popular"), { list = "popular" }),
            chip(_("Popular this month"), { list = "trending" }),
            chip(_("Latest updates"), { list = "latest" }),
            chip(_("Recently added"), { list = "newest" }),
            chip(_("Top rated"), { list = "rated" }),
        } })
        add({ type = "heading", text = _("Picked by MangaDex") })
        local picks = {}
        for _i, k in ipairs(A.CURATED_ORDER) do
            picks[#picks + 1] = chip(M.CURATED_LABELS[k].list(),
                { list = "mdlist", list_id = A.CURATED[k].id, curated = k })
        end
        add({ type = "chips", items = picks })
        add({ type = "heading", text = _("Find") })
        add({ type = "chips", items = {
            chip(_("Search"), { list = "search" }, true),
            chip(_("By tag"), { list = "genre" }, true),
            chip(_("A MangaDex list"), { list = "mdlist" }, true),
        } })
        add({ type = "heading", text = _("On this device") })
        add({ type = "chips", items = { chip(_("Downloaded"), { list = "downloaded" }) } })
        add({ type = "heading", text = _("Your MangaDex") })
        if Account.signedIn() then
            add({ type = "chips", items = {
                chip(_("New for you"), { list = "updates" }),
                chip(_("Followed"), { list = "follows" }),
                chip(_("Reading"), { list = "status", status = "reading" }),
                chip(_("Plan to read"), { list = "status", status = "plan_to_read" }),
                chip(_("Completed"), { list = "status", status = "completed" }),
                chip(_("On hold"), { list = "status", status = "on_hold" }),
                chip(_("Re-reading"), { list = "status", status = "re_reading" }),
                chip(_("Dropped"), { list = "status", status = "dropped" }),
            } })
        else
            add({ type = "hint", text = _("Sign in to see the titles you follow and your reading lists.") })
            add({ type = "chips", items = { { text = _("Sign in") .. CHEV, callback = function()
                answered = true
                closeD()
                done(false)
                M.signInHelp()
            end } } })
        end
        return { blocks = blocks }
    end
    local Editor = require("lib/bookshelf_chip_editor")
    d = Editor._menu{
        title = _("MangaDex shelf"),
        page = page,
        on_back = function()
            if not answered then answered = true done(false) end
        end,
    }
end

-- genrePicker(source, done) -- choose genres for a shelf: tap a genre once
-- to want it, again to leave it out, again to clear it. done(fields) with
-- tags, exclude and their names; done(nil) to cancel.
-- opts.exclude_only: genres can only be left out (a shelf's Filters), and
-- leaving none out is an answer.
-- The content warnings MangaDex tags titles with, and the content setting
-- that first lets such titles through: offered only from there (a Safe-only
-- reader was offered Gore and Sexual Violence, maintainer). A content tag
-- not named here asks for Erotica.
M.CONTENT_TAG_FROM = { ["Gore"] = "suggestive", ["Sexual Violence"] = "erotica" }
local RATING_RANK = { safe = 1, suggestive = 2, erotica = 3, all = 4 }

-- tagOffered(tag, rating) -> whether the tag picker offers this tag at the
-- reader's content setting.
function M.tagOffered(tag, rating)
    if type(tag) ~= "table" or tag.group ~= "content" then return true end
    local need = RATING_RANK[M.CONTENT_TAG_FROM[tag.name or ""] or "erotica"]
    return (RATING_RANK[rating or ""] or 1) >= need
end

function M.genrePicker(source, done, opts)
    local only_out = opts and opts.exclude_only
    local rating = Src.opts().rating
    local state = {}   -- id -> "in" / "out"
    if not only_out then
        for _i, id in ipairs(source and source.tags or {}) do state[id] = "in" end
    end
    for _i, id in ipairs(source and source.exclude or {}) do state[id] = "out" end
    local tags = Src.tagList()
    local d
    local answered = false
    local function finish(ok)
        if answered then return end
        answered = true
        local Editor = require("lib/bookshelf_chip_editor")
        if Editor._closeMenu then Editor._closeMenu(d) end
        if not ok then return done(nil) end
        local f = { list = "genre", tags = {}, exclude = {}, tag_names = {}, exclude_names = {} }
        for _i, t in ipairs(tags or {}) do
            if state[t.id] == "in" then f.tags[#f.tags + 1] = t.id; f.tag_names[#f.tag_names + 1] = t.name end
            if state[t.id] == "out" then f.exclude[#f.exclude + 1] = t.id; f.exclude_names[#f.exclude_names + 1] = t.name end
        end
        if #f.tags == 0 and #f.exclude == 0 and not only_out then
            Src.notify(_("Choose at least one tag."))
            return done(nil)
        end
        done(f)
    end
    local function page()
        local blocks = {}
        local function add(b) blocks[#blocks + 1] = b end
        if not tags then
            add({ type = "hint", text = _("Loading the tags from MangaDex…") })
            return { blocks = blocks }
        end
        add({ type = "hint", text = only_out and _("Tap a tag to leave it out.")
            or _("Tap a tag to want it, again to leave it out.") })
        -- First, not after eighty genres on a later page.
        add({ type = "chips", items = { { text = only_out and _("Done") or _("Make the shelf"),
            callback = function() finish(true) end } } })
        -- Every group MangaDex's own filter has, in its order.
        for _g, group in ipairs({ { "genre", _("Genres") }, { "theme", _("Themes") },
                                   { "format", _("Format") }, { "content", _("Content") } }) do
            local items = {}
            for _i, t in ipairs(tags) do
                if t.group == group[1] and (state[t.id] ~= nil or M.tagOffered(t, rating)) then
                    local st = state[t.id]
                    items[#items + 1] = {
                        text = (st == "in" and "\u{2713} " or st == "out" and "\u{2715} " or "") .. t.name,
                        on = st == "in",
                        callback = function()
                            if only_out then state[t.id] = (st == nil) and "out" or nil
                            else state[t.id] = (st == nil and "in") or (st == "in" and "out") or nil end
                            if d and d.refresh then d:refresh() end
                        end,
                    }
                end
            end
            if #items > 0 then
                add({ type = "heading", text = group[2] })
                add({ type = "chips", items = items })
            end
        end
        return { blocks = blocks }
    end
    local Editor = require("lib/bookshelf_chip_editor")
    d = Editor._menu{ title = _("Tags"), page = page, on_back = function() finish(false) end }
    if not tags then
        Src.loadTags(function(list)
            tags = list
            if not tags then Src.notify(_("Could not load the genres from MangaDex.")) end
            if d and d.refresh and not answered then d:refresh() end
        end)
    end
end

-- ── Sort and filters ─────────────────────────────────────────────────────
-- A catalogue shelf's own sort and filters (lib/bookshelf_mangadex_api
-- filters), on the shelf editor's second row. The reader's lists and the
-- Downloaded shelf keep their own order.

M.SORT_LABELS = {
    followed = function() return _("Most followed") end,
    rated = function() return _("Top rated") end,
    latest = function() return _("Latest chapter") end,
    newest = function() return _("Newest") end,
    title = function() return _("Title") end,
    year = function() return _("Year") end,
}
M.ORIGIN_LABELS = {
    ja = function() return _("Manga") end,
    ko = function() return _("Manhwa") end,
    zh = function() return _("Manhua") end,
}
-- The list's own order, as a sort key (nil: relevance, a search's).
local ORDER_SORT = { followedCount = "followed", rating = "rated",
                     latestUploadedChapter = "latest", createdAt = "newest" }

-- sortable(source) -> whether a shelf of this list takes a sort and filters:
-- a catalogue list, not the reader's own lists or the Downloaded shelf.
function M.sortable(source)
    local l = source and A.LISTS[source.list or ""]
    return (l and l.order ~= nil and not l.auth and not l.offline) and true or false
end

-- sortKey(source) -> the sort in force: the one picked, else the list's
-- own (nil for a search's best match).
function M.sortKey(source)
    local f = A.filters(source)
    if f.sort then return f.sort end
    local l = A.LISTS[source and source.list or ""]
    local order = l and l.order
    if order == "relevance" and not (source.query and source.query ~= "") then order = "followedCount" end
    return ORDER_SORT[order or ""]
end

function M.sortName(source)
    local k = M.sortKey(source)
    return k and M.SORT_LABELS[k]() or _("Best match")
end

-- filterCount(source) -> how many filters are set (left-out genres count
-- once).
function M.filterCount(source)
    local f = A.filters(source)
    local n = #f.pub_status + #f.demographic + #f.origin + (f.year and 1 or 0)
    if source and source.list ~= "genre" and type(source.exclude) == "table" and #source.exclude > 0 then
        n = n + 1
    end
    return n
end

local function toggled(list, v)
    local out, had = {}, false
    for _i, x in ipairs(type(list) == "table" and list or {}) do
        if x == v then had = true else out[#out + 1] = x end
    end
    if not had then out[#out + 1] = v end
    return #out > 0 and out or nil
end
local function has(list, v)
    for _i, x in ipairs(type(list) == "table" and list or {}) do if x == v then return true end end
    return false
end

-- sortPage(draft, done) -- the shelf's sort, a page of the editor.
function M.sortPage(draft, done)
    local src = draft.source
    local d
    local function page()
        local items = {}
        local cur = M.sortKey(src)
        -- A search with words: its best match, until a sort is picked.
        if src.list == "search" and src.query and src.query ~= "" then
            items[#items + 1] = { text = _("Best match"), on = src.sort == nil,
                callback = function() src.sort = nil; if d and d.refresh then d:refresh() end end }
        end
        for _i, k in ipairs(A.SORT_KEYS) do
            items[#items + 1] = { text = M.SORT_LABELS[k](), on = cur == k,
                callback = function()
                    -- The list's own order is no sort of its own: the shelf
                    -- keeps the URL (and the cache) it had.
                    local l = A.LISTS[src.list or ""]
                    if ORDER_SORT[l and l.order or ""] == k then src.sort = nil else src.sort = k end
                    if d and d.refresh then d:refresh() end
                end }
        end
        return { blocks = { { type = "chips", items = items } } }
    end
    local Editor = require("lib/bookshelf_chip_editor")
    d = Editor._menu{ title = _("Sort"), page = page, on_back = function() done() end }
    return d
end

-- filterPage(draft, done) -- the shelf's filters, a page of the editor.
-- MangaDex takes one year of first publication, not a range.
function M.filterPage(draft, done)
    local src = draft.source
    local old_name = M.shelfName(src)
    local d
    local function redraw() if d and d.refresh then d:refresh() end end
    local function multi(field, keys, labels)
        local items = {}
        for _i, k in ipairs(keys) do
            items[#items + 1] = { text = labels[k](), on = has(src[field], k),
                callback = function() src[field] = toggled(src[field], k); redraw() end }
        end
        return { type = "chips", items = items }
    end
    local function page()
        local blocks = {}
        local function add(b) blocks[#blocks + 1] = b end
        add({ type = "heading", text = _("Status") })
        add(multi("pub_status", A.PUB_STATUSES, M.PUB_STATUS))
        add({ type = "heading", text = _("Demographic") })
        local demo = {}
        for k, f in pairs(M.DEMOGRAPHIC) do demo[k] = f end
        demo.none = function() return _("None") end
        add(multi("demographic", A.DEMOGRAPHICS, demo))
        add({ type = "heading", text = _("Original language") })
        add(multi("origin", A.ORIGIN_KEYS, M.ORIGIN_LABELS))
        add({ type = "heading", text = _("Year") })
        local year = A.yearOf(src.year)
        add({ type = "chips", items = {
            { text = _("Any year"), on = year == nil, callback = function() src.year = nil; redraw() end },
            { text = (year and tostring(year) or _("Choose a year")) .. " \xE2\x80\xBA", on = year ~= nil,
              callback = function()
                  askText(_("Year"), _("First published in"), year and tostring(year) or "", function(text)
                      if text == nil then return end
                      local y = A.yearOf(text:match("^%s*(.-)%s*$"))
                      if not y and text:match("%S") then Src.notify(_("Type a year, such as 2015.")) return end
                      src.year = y
                      redraw()
                  end)
              end },
        } })
        -- A genre shelf leaves genres out where it chooses them (List).
        if src.list ~= "genre" then
            add({ type = "heading", text = _("Tags") })
            local n = type(src.exclude) == "table" and #src.exclude or 0
            add({ type = "chips", items = { {
                text = (n > 0 and (n > 2 and T(_("Leaving out %1 tags"), n)
                        or T(_("Leaving out %1"), table.concat(src.exclude_names or {}, ", ")))
                    or _("Leave out tags")) .. " \xE2\x80\xBA",
                on = n > 0,
                callback = function()
                    M.genrePicker(src, function(chosen)
                        if not chosen then return end
                        src.exclude = #chosen.exclude > 0 and chosen.exclude or nil
                        src.exclude_names = #chosen.exclude > 0 and chosen.exclude_names or nil
                        redraw()
                    end, { exclude_only = true })
                end } } })
        end
        if M.filterCount(src) > 0 then
            add({ type = "chips", items = { { text = _("Clear filters"), callback = function()
                src.pub_status, src.demographic, src.origin, src.year = nil, nil, nil, nil
                if src.list ~= "genre" then src.exclude, src.exclude_names = nil, nil end
                redraw()
            end } } })
        end
        return { blocks = blocks }
    end
    local Editor = require("lib/bookshelf_chip_editor")
    d = Editor._menu{ title = _("Filters"), page = page, on_back = function()
        -- An automatic name follows the filters (shelfName).
        if autoNamed(draft.label, old_name) then draft.label = M.shelfName(src) end
        done()
    end }
    return d
end

-- editorRows(draft) -- the shelf editor's rows for a MangaDex shelf: its
-- list, then (a catalogue list) its sort and filters.
function M.editorRows(draft)
    local rows = { {
        { text = function(d) return T(_("List: %1"), M.listName(d.source)) end,
          callback = function(d, done)
              M.pick(d, function() done() end)
          end },
    } }
    if M.sortable(draft and draft.source) then
        rows[2] = {
            { text = function(d) return T(_("Sort: %1"), M.sortName(d.source)) end,
              callback = function(d, done) M.sortPage(d, done) end },
            { text = function(d)
                  local n = M.filterCount(d.source)
                  return n > 0 and T(_("Filters: %1"), n) or _("Filters: None")
              end,
              callback = function(d, done) M.filterPage(d, done) end },
        }
    end
    return rows
end

-- ── Details ───────────────────────────────────────────────────────────────

local function showText(title, text, buttons)
    local TextViewer = require("ui/widget/textviewer")
    local v
    local rows = {}
    for _i, row in ipairs(buttons or {}) do
        local r = {}
        for _j, b in ipairs(row) do
            r[#r + 1] = { text = b.text, enabled = b.enabled,
                          callback = function()
                              if not b.keep_open then UIManager():close(v) end
                              b.callback(v)
                          end }
        end
        rows[#rows + 1] = r
    end
    -- No Close row: the title bar's X closes it (STYLE.md).
    v = TextViewer:new{ title = title, text = text, buttons_table = rows, add_default_buttons = false }
    -- Closed, its area is redrawn as Anti-ghosting asks: a full refresh
    -- under Ghostbusters, where KOReader's own quiet one left the text's
    -- ghost on the shelf.
    function v:onCloseWidget()
        local frame = self.frame and self.frame.dimen
        UIManager():setDirty(nil, function()
            return require("lib/bookshelf_anti_ghost").refresh("partial"), frame
        end)
    end
    UIManager():show(v)
    return v
end
M.showText = showText

local function confirm(text, ok_text, fn)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager():show(ConfirmBox:new{ text = text, ok_text = ok_text, ok_callback = fn })
end

-- chaptersAfterRead(manga_id) -> the chapters from the first one not read
-- (and not on the device), in reading order.
local function unreadChapters(manga_id)
    local c = Store.chaptersOf(manga_id)
    local out = {}
    for _i, ch in ipairs(c and c.chapters or {}) do
        local done = (c.read and c.read[ch.id]) or Store.finishedHere(ch.id)
        if not done and not Store.download(ch.id) then out[#out + 1] = ch end
    end
    return out
end

local function downloadedOf(manga_id, volume)
    local out = {}
    local c = Store.chaptersOf(manga_id)
    if c then
        for _i, ch in ipairs(c.chapters) do
            if Store.download(ch.id) and (not volume or ch.volume == volume) then out[#out + 1] = ch.id end
        end
    else
        for _i, g in ipairs(Store.downloadedManga()) do
            if g.manga.id == manga_id then
                for _j, ch in ipairs(g.chapters) do
                    if not volume or ch.volume == volume then out[#out + 1] = ch.id end
                end
                -- And the chapters inside whole volumes on the device.
                for _j, v in ipairs(g.volumes or {}) do
                    if not volume or v.volume == volume then
                        for _k, r in ipairs(v.chapters or {}) do out[#out + 1] = r.id end
                    end
                end
            end
        end
    end
    return out
end

local function deleteMany(ids, label)
    local q = #ids == 1 and T(_("Delete the downloaded chapter of %1 from the device?"), label)
        or T(_("Delete %1 downloaded chapters of %2 from the device?"), #ids, label)
    confirm(q, _("Delete"), function()
        for _i, id in ipairs(ids) do Src.deleteDownload(id) end
        local N_ = require("lib/bookshelf_plural").ngettext
        Src.notify(T(N_("Deleted %1 chapter.", "Deleted %1 chapters.", #ids), #ids))
    end)
end

local function statusPicker(manga, current)
    local ButtonDialog = require("ui/widget/buttondialog")
    local d
    local rows = {}
    for _i, s in ipairs(A.STATUSES) do
        local label = M.STATUS_LABELS[s]()
        if s == current then label = T(_("%1 (current)"), label) end
        rows[#rows + 1] = { { text = label, callback = function()
            UIManager():close(d)
            Src.authTask("set_status", { manga_id = manga.id, status = s }, function(res, err)
                if res then
                    Src.dropStatusLists()
                    Src.requestStatuses(true)   -- dropped with the lists; the new one
                    Src.notify(T(_("%1: %2"), manga.title, M.STATUS_LABELS[s]()))
                else Src.notify(Src.errorText(err)) end
            end)
        end } }
    end
    rows[#rows + 1] = { { text = _("No status"), enabled = current ~= nil, callback = function()
        UIManager():close(d)
        Src.authTask("set_status", { manga_id = manga.id, status = nil }, function(res, err)
            if res then
                Src.dropStatusLists()
                Src.requestStatuses(true)
            else Src.notify(Src.errorText(err)) end
        end)
    end } }
    d = ButtonDialog:new{ title = T(_("Reading status: %1"), manga.title), buttons = rows }
    UIManager():show(d)
end

-- askStatus(manga) -- the reader's MangaDex reading status for the title,
-- asked fresh, then the picker. toggleFollow(manga) -- follow it, or stop.
-- The title dialog's and the book popup's MangaDex tab's (M.detail).
local function askStatus(manga)
    Src.authTask("manga_state", { manga_id = manga.id }, function(res, err)
        if res then statusPicker(manga, res.status) else Src.notify(Src.errorText(err)) end
    end)
end
local function toggleFollow(manga)
    Src.authTask("manga_state", { manga_id = manga.id }, function(res, err)
        if not res then return Src.notify(Src.errorText(err)) end
        local want = not res.following
        Src.authTask("follow", { manga_id = manga.id, follow = want }, function(r2, e2)
            if r2 then
                Src.dropFollowLists()
                Src.notify(want and T(_("Following %1"), manga.title)
                    or T(_("No longer following %1"), manga.title))
            else Src.notify(Src.errorText(e2)) end
        end)
    end)
end

-- folderDialog(rec, ctx) -- long-press on a title (or a volume).
-- firstChapter(chapters) -> the lowest chapter number there, or nil (none
-- numbered: oneshots, extras).
function M.firstChapter(chapters) return A.firstChapter(chapters) end

-- chapterNumber(n) -> "74.1", "12": as MangaDex writes it, without a ".0".
function M.chapterNumber(n)
    if n == math.floor(n) then return string.format("%d", n) end
    return (string.format("%.2f", n):gsub("0+$", ""))
end

function M.folderDialog(rec, ctx)
    local manga_id = rec and rec.md_manga
    if not manga_id then return end
    local manga = Src.mangaOf(manga_id) or { id = manga_id, title = rec.title or "", authors = {} }
    local volume = rec.md_volume
    local c = Store.chaptersOf(manga_id)
    local lines = {}
    local function add(s) if s and s ~= "" then lines[#lines + 1] = s end end
    if volume then add(manga.title) end
    if manga.authors and #manga.authors > 0 then add(table.concat(manga.authors, ", ")) end
    local facts = {}
    local status = M.PUB_STATUS[manga.status or ""]
    if status then facts[#facts + 1] = status() end
    if manga.year then facts[#facts + 1] = tostring(manga.year) end
    local demo = M.DEMOGRAPHIC[manga.demographic or ""]
    if demo then facts[#facts + 1] = demo() end
    add(table.concat(facts, " · "))
    if manga.long_strip then add(_("Long strip: its pages are tall and narrow.")) end
    local chapters_here = {}
    if c then
        for _i, ch in ipairs(c.chapters) do
            if not volume or ch.volume == volume then chapters_here[#chapters_here + 1] = ch end
        end
        add(T(_("Chapters: %1"), #chapters_here))
        -- A licensed series often has its early chapters taken down: what is
        -- left starts part-way (So I'm a Spider, So What? at 74.1). Said, so
        -- the shelf does not look as if it lost them.
        local first = M.firstChapter(c.chapters)
        if not volume and first and first >= A.PARTWAY_FROM then
            add(T(_("Starts at chapter %1: the earlier ones are not on MangaDex in this language, usually because the series is licensed."),
                M.chapterNumber(first)))
        end
    end
    if not volume then
        local st = Src.statusOf(manga_id)
        local label = st and M.STATUS_LABELS[st]
        if label then add(T(_("On your MangaDex list: %1"), label())) end
        local new = rec.new_chapters or manga.new_chapters
        if new and new > 0 then
            local N_ = require("lib/bookshelf_plural").ngettext
            add(T(N_("%1 new chapter", "%1 new chapters", new), new))
        end
    end
    local dl = downloadedOf(manga_id, volume)
    if #dl > 0 then add(T(_("On the device: %1"), #dl)) end
    if manga.tags and #manga.tags > 0 and not volume then add(table.concat(manga.tags, ", ")) end
    if manga.description and not volume then
        lines[#lines + 1] = ""
        lines[#lines + 1] = manga.description
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = _("From MangaDex (mangadex.org). Each chapter names the fans who translated it.")

    local buttons = {}
    if c and #chapters_here > 0 then
        local missing = {}
        for _i, ch in ipairs(chapters_here) do
            if not Store.download(ch.id) then missing[#missing + 1] = ch end
        end
        local row = {}
        if volume then
            row[#row + 1] = { text = _("Download volume"), enabled = #missing > 0, callback = function()
                Src.downloadMany(manga_id, missing)
            end }
        else
            local unread = unreadChapters(manga_id)
            if Src.volumeBooks() then
                -- Whole volumes: the next one to read (or the next loose
                -- chapter), and the lot.
                local nxt = unread[1]
                local what = nxt and nxt.volume and T(_("Volume %1"), nxt.volume)
                row[#row + 1] = { text = what and T(_("Download %1"), what) or _("Download next"),
                    enabled = nxt ~= nil, callback = function()
                        Src.downloadMany(manga_id, { nxt })
                    end }
                local books, seen_v = 0, {}
                for _i, ch in ipairs(missing) do
                    if ch.volume and ch.volume ~= "none" then
                        if not seen_v[ch.volume] then seen_v[ch.volume] = true; books = books + 1 end
                    else
                        books = books + 1
                    end
                end
                row[#row + 1] = { text = _("Download all"), enabled = books > 0, callback = function()
                    local q = books == 1 and T(_("Download the one remaining book of %1?"), manga.title)
                        or T(_("Download %1 books of %2?"), books, manga.title)
                    confirm(q, _("Download"), function() Src.downloadMany(manga_id, missing) end)
                end }
            else
                local next5 = {}
                for i = 1, math.min(5, #unread) do next5[i] = unread[i] end
                row[#row + 1] = { text = _("Download next 5"), enabled = #next5 > 0, callback = function()
                    Src.downloadMany(manga_id, next5)
                end }
                row[#row + 1] = { text = _("Download all"), enabled = #missing > 0, callback = function()
                    local q = #missing == 1 and T(_("Download the one chapter of %1?"), manga.title)
                        or T(_("Download %1 chapters of %2?"), #missing, manga.title)
                    confirm(q, _("Download"), function() Src.downloadMany(manga_id, missing) end)
                end }
            end
        end
        buttons[#buttons + 1] = row
    end
    if #dl > 0 then
        buttons[#buttons + 1] = { { text = T(_("Delete downloads (%1)"), #dl), callback = function()
            deleteMany(dl, volume and A.joinTitle(manga.title, rec.title or "") or manga.title)
        end } }
    end
    if not volume and ctx and ctx.widget then
        -- Other titles: related to this one, like it, and by the same people
        -- (a row of their own, so the related titles take no author's place).
        local row = {}
        local related = M.relatedSource(manga)
        if related then
            row[#row + 1] = { text = T(_("Related (%1)"), #related.related), callback = function()
                M._openList(ctx, T(_("Related to %1"), manga.title), related)
            end }
        end
        local like = M.similarSource(manga)
        if like then
            row[#row + 1] = { text = _("More like this"), callback = function()
                M._openList(ctx, T(_("More like %1"), manga.title), like)
            end }
        end
        if #row > 0 then buttons[#buttons + 1] = row end
        row = {}
        for _i, person in ipairs(manga.people or {}) do
            if #row >= 3 then break end
            row[#row + 1] = { text = person.name, callback = function()
                M._openList(ctx, person.name, { list = "author", author = person.id, author_name = person.name })
            end }
        end
        if #row > 0 then buttons[#buttons + 1] = row end
    end
    if Account.signedIn() and not volume then
        buttons[#buttons + 1] = {
            { text = _("Reading status…"), callback = function() askStatus(manga) end },
            { text = _("Follow / unfollow"), callback = function() toggleFollow(manga) end },
        }
    end
    if not c then
        buttons[#buttons + 1] = { { text = _("Load chapters"), callback = function()
            Src.whenOnline(function()
                Src.requestManga(manga_id, function(_res, err)
                    if err then Src.notify(Src.errorText(err)) end
                end)
            end)
        end } }
    end
    showText(volume and rec.title or manga.title, table.concat(lines, "\n"), buttons)
end

-- ── Downloading what was tapped ───────────────────────────────────────────

-- bookName(book) -> "Title, Volume 3" for the dialogs.
local function bookName(book)
    local manga = Src.mangaOf(book.md_manga)
    local title = manga and manga.title or book.series_name
    -- A book's own title already carries the manga's name (bookTitle).
    if title and title ~= "" and book.title and not A.splitTitle(book.title, title) then
        return A.joinTitle(title, book.title)
    end
    return book.title or title or ""
end

-- downloadAndOpen(book, open) -- the reader waits: a progress bar in front,
-- and the book opens when it lands. Tapping the bar offers to stop, or to
-- carry on in the background, where it never opens by itself.
-- The book being downloaded to open (its filepath), while its progress bar
-- is up: a second Download and open of it (a double tap, a second dialog
-- left underneath) joins nothing and opens nothing. Two waiting on one
-- download each opened the book when it landed, a second ReaderUI over the
-- first, which closed it (PW5 crash.log: "ReaderUI instance mismatch").
local _opening = nil

function M.downloadAndOpen(book, open)
    if _opening and _opening == book.filepath then return end
    local ProgressbarDialog = require("ui/widget/progressbardialog")
    local name = bookName(book)
    local state = { foreground = true }
    _opening = book.filepath
    local function settle()
        if _opening == book.filepath then _opening = nil end
    end
    local dlg = ProgressbarDialog:extend{}
    -- KOReader's dialog spans the screen less a margin and stacks its title,
    -- subtitle and bar with no room between them (the subtitle sat on the
    -- bar, maintainer). Ours is laid out here: as wide as KOReader's messages
    -- (InfoMessage: two thirds of the screen), the texts wrapping rather
    -- than cut short, and a gap between each part. Done before anything is
    -- measured; self.progress_bar is KOReader's own, which reportProgress
    -- updates.
    function dlg:init()
        ProgressbarDialog.init(self)
        local Size = require("ui/size")
        local Font = require("ui/font")
        local TextBoxWidget = require("ui/widget/textboxwidget")
        local VerticalGroup = require("ui/widget/verticalgroup")
        local VerticalSpan = require("ui/widget/verticalspan")
        local FrameContainer = require("ui/widget/container/framecontainer")
        local Blitbuffer = require("ffi/blitbuffer")
        local w = math.floor(require("device").screen:getWidth() * 2 / 3)
        local old = self[1]
        local group = VerticalGroup:new{ align = "center" }
        -- Balanced lines (lib/bookshelf_text_fit, as the top panel's title):
        -- a wrapped title or message splits into lines of about one length,
        -- not a full line and a stray word.
        local balance = require("lib/bookshelf_text_fit").balanceLines
        local title_face, sub_face = Font:getFace("ffont"), Font:getFace("smallffont")
        group[#group + 1] = TextBoxWidget:new{ text = balance(self.title, title_face, w, true),
            face = title_face, bold = true, width = w, alignment = "center" }
        group[#group + 1] = VerticalSpan:new{ width = Size.padding.default }
        group[#group + 1] = TextBoxWidget:new{ text = balance(self.subtitle, sub_face, w, false),
            face = sub_face, width = w, alignment = "center" }
        group[#group + 1] = VerticalSpan:new{ width = Size.padding.large * 2 }
        self.progress_bar.width = w
        group[#group + 1] = self.progress_bar
        self[1] = FrameContainer:new{
            radius = Size.radius.window,
            bordersize = Size.border.window,
            padding = Size.padding.large * 2,
            padding_top = Size.padding.large * 2,
            background = Blitbuffer.COLOR_WHITE,
            group,
        }
        -- KOReader's frame held the bar too: free only its texts.
        pcall(function()
            for _i, item in ipairs(old and old[1] or {}) do
                if item ~= self.progress_bar and item.free then item:free() end
            end
        end)
    end
    -- leave(how) -- the reader stopped waiting in front: "stop" cancels the
    -- download, else it goes on in the background, said so, and the book is
    -- NOT opened when it lands (it opening a minute later out of nowhere
    -- was the bug: maintainer, PW5).
    local function leave(self_, how)
        if not state.foreground then return end
        state.foreground = false
        settle()
        if how == "stop" then
            Src.cancelBook(book)
        else
            Src.toBackground()
            Src.notify(T(_("%1 will download in the background."), name))
        end
        if self_ then UIManager():close(self_) end
    end
    function dlg:onDismiss()
        local ButtonDialog = require("ui/widget/buttondialog")
        local ask
        ask = ButtonDialog:new{
            title = name,
            buttons = {
                { { text = _("Stop the download"), callback = function()
                    UIManager():close(ask)
                    leave(self, "stop")
                end } },
                { { text = _("Download in the background"), callback = function()
                    UIManager():close(ask)
                    leave(self, "background")
                end } },
                { { text = _("Keep waiting"), callback = function() UIManager():close(ask) end } },
            },
        }
        UIManager():show(ask)
        return true
    end
    -- KOReader binds a tap and a key press to ITS onDismiss when the class
    -- loads (ProgressbarDialog.onTapClose = ProgressbarDialog.onDismiss), so
    -- a tap closed the dialog with no question and the download went on as
    -- if waited for: a second Download and open did nothing, and the book
    -- opened by itself when it landed (maintainer, PW5).
    dlg.onTapClose = function(self_) return self_:onDismiss() end
    dlg.onAnyKeyPressed = function(self_) return self_:onDismiss() end
    -- Closed any other way while still in front: on in the background.
    function dlg:onCloseWidget()
        if state.foreground then leave(nil, "background") end
        return ProgressbarDialog.onCloseWidget(self)
    end
    -- KOReader's dialog is made for a download that blocks: its dimen is the
    -- whole screen and each update is a "fast" refresh of it (a 2-bit flash
    -- of everything on a Kindle). Ours runs in a fork with the UI free, so
    -- only the dialog's frame is refreshed, and gently.
    function dlg:redrawProgressbar()
        local frame = self[1] and self[1].dimen
        UIManager():setDirty(self, function() return "ui", frame and frame:copy() or nil end)
    end
    local bar = dlg:new{
        title = T(_("Downloading %1"), name),
        subtitle = _("It opens when it has downloaded. Tap to stop, or to download it in the background."),
        progress_max = 100,
        refresh_time_seconds = 2,
    }
    Src.whenOnline(function()
        bar:show()
        local started = Src.downloadBook(book, {
            front = true, quiet = true, reading = true, in_front = true,
            on_progress = function(fraction)
                if state.foreground then pcall(function() bar:reportProgress(math.floor((fraction or 0) * 100)) end) end
            end,
            on_done = function(path, err, detail)
                if not state.foreground then
                    if path then Src.notify(T(_("Downloaded %1"), name)) end
                    return
                end
                state.foreground = false
                settle()
                UIManager():close(bar)
                if path then
                    Src.downloadAhead(book)
                    if open then open(path) end
                elseif err ~= "cancelled" then
                    -- The reader is waiting on this one: a folder that could
                    -- not be made stays up, with which folder and why (with
                    -- a book on screen, the brief note as a toast).
                    local brief = T(_("%1: %2"), name, Src.errorText(err))
                    if err == "no_dir" then
                        Src.notify(T(_("%1: %2"), name, Src.errorText(err, detail)),
                                   { stay = true, brief = brief })
                    else
                        Src.notify(brief)
                    end
                end
            end,
        })
        if not started and state.foreground then
            state.foreground = false
            settle()
            UIManager():close(bar)
        end
    end)
end

-- openChoice(book, ctx) -- a chapter or volume not on the device was tapped.
local _choice = nil   -- the open "not on this device" dialog, one at a time

function M.openChoice(book, ctx)
    -- A double tap asked twice: one dialog, not two stacked (a second one
    -- left underneath was a second Download and open waiting to happen).
    if _choice then UIManager():close(_choice); _choice = nil end
    local ButtonDialog = require("ui/widget/buttondialog")
    local name = bookName(book)
    local d
    d = ButtonDialog:new{
        title = T(_("%1 is not on this device yet."), name),
        buttons = {
            { { text = _("Download and open"), callback = function()
                UIManager():close(d)
                M.downloadAndOpen(book, ctx and ctx.open)
            end } },
            { { text = _("Download in the background"), callback = function()
                UIManager():close(d)
                Src.whenOnline(function() Src.downloadBook(book, {}) end)
            end } },
            { { text = _("Cancel"), callback = function() UIManager():close(d) end } },
        },
    }
    _choice = d
    local close_cb = d.onCloseWidget
    d.onCloseWidget = function(self_, ...)
        if _choice == self_ then _choice = nil end
        if close_cb then return close_cb(self_, ...) end
    end
    UIManager():show(d)
end

-- openList(ctx, label, list_source) -- a list of its own ("More like this",
-- an author's titles, a tag, a typed search) opened inside the shelf the
-- reader is on. It is a new search, not a step further into the series it
-- was opened from, so the trail starts again, and the shelf menu reads as
-- Bookshelf's own search does: Back, then "MangaDex search" with the search
-- icon, then the list (drill.search, read by the widget's breadcrumb).
local function openList(ctx, label, list_source)
    local w = ctx and ctx.widget
    if not (w and w._expandSourceNav) then return false end
    w._drilldown_path = {}
    list_source.kind = Src.ID
    w:_expandSourceNav{
        source_kind = Src.ID, label = label, title = label,
        filepath = Src.PREFIX .. "list/" .. tostring(list_source.list) .. "/" .. tostring(os.time()),
        drill = { label = label, list_source = list_source, search = _("MangaDex search") },
    }
    return true
end
M._openList = openList

-- openSearch(source, ctx) -> true. The shelf's search button on a MangaDex
-- shelf: search MangaDex for a title, as the search button on an OPDS
-- catalog searches the catalog. "Search my library" stays one tap away for
-- "do I already have this?". ctx.prefill: the search being edited (the
-- breadcrumb's search pill tapped).
function M.openSearch(_source, ctx)
    local w = ctx and ctx.widget
    if not w then return false end
    local InputDialog = require("ui/widget/inputdialog")
    local dlg
    local function submit(fn)
        return function()
            local query = (dlg:getInputText() or ""):match("^%s*(.-)%s*$")
            UIManager():close(dlg)
            if query ~= "" then fn(query) end
        end
    end
    dlg = InputDialog:new{
        title = _("Search"),
        input = ctx.prefill or "",
        input_hint = _("manga title"),
        buttons = {
            {
                { text = _("Cancel"), id = "close", callback = function() UIManager():close(dlg) end },
                { text = _("Search my library"), callback = submit(function(query)
                    if w._searchAndDrill then w:_searchAndDrill(query) end
                end) },
            },
            {
                { text = _("Search MangaDex"), is_enter_default = true, callback = submit(function(query)
                    openList({ widget = w }, query, { list = "search", query = query })
                end) },
            },
        },
    }
    UIManager():show(dlg)
    dlg:onShowKeyboard()
    return true
end

-- searchAnywhere(query, ctx) -> true. "Search MangaDex" in the library search
-- on any shelf, MangaDex shelf or not: the same results list as the search
-- on a MangaDex shelf, opened on the shelf on screen.
function M.searchAnywhere(query, ctx)
    return openList(ctx, query, { list = "search", query = query })
end

-- How a title is related, in the order a reader wants them: the story's own
-- line first, other versions after, fan works last.
M.RELATION_ORDER = { "sequel", "prequel", "main_story", "side_story", "spin_off", "preserialization",
    "serialization", "adapted_from", "based_on", "alternate_story", "alternate_version", "colored",
    "monochrome", "shared_universe", "doujinshi" }

-- relatedSource(manga) -> the list of a title's related titles, or nil when
-- it has none.
function M.relatedSource(manga)
    local list = type(manga) == "table" and manga.related
    if type(list) ~= "table" or #list == 0 then return nil end
    local rank = {}
    for i, k in ipairs(M.RELATION_ORDER) do rank[k] = i end
    local sorted = {}
    for i, r in ipairs(list) do sorted[i] = { id = r.id, rel = r.rel, at = i } end
    table.sort(sorted, function(a, b)
        local ra, rb = rank[a.rel] or #M.RELATION_ORDER, rank[b.rel] or #M.RELATION_ORDER
        if ra ~= rb then return ra < rb end
        return a.at < b.at
    end)
    for _i, r in ipairs(sorted) do r.at = nil end
    return { list = "related", of = manga.id, like = manga.title, related = sorted }
end

-- similarSource(manga) -> the list for "More like this": titles that share
-- the title's first three genre tags (themes after genres), most followed
-- first, without the title itself. nil when it has none.
function M.similarSource(manga)
    local genres, themes = {}, {}
    for _i, t in ipairs(manga.tag_ids or {}) do
        if t.group == "genre" then genres[#genres + 1] = t.id
        elseif t.group == "theme" then themes[#themes + 1] = t.id end
    end
    local tags = {}
    for _i, id in ipairs(genres) do if #tags < 3 then tags[#tags + 1] = id end end
    for _i, id in ipairs(themes) do if #tags < 3 then tags[#tags + 1] = id end end
    if #tags == 0 then return nil end
    return { list = "similar", tags = tags, not_id = manga.id, like = manga.title }
end

-- ── Tags ──────────────────────────────────────────────────────────────────
-- A tag on a MangaDex book (the top panel's and book details' genre pills)
-- opens MangaDex's list of that tag, most followed first, inside the shelf,
-- wherever the book is: a shelf record of MangaDex's, a download on the
-- Downloaded shelf, or a download as a library shelf (and the top panel's
-- current book) has it, a bare file. Holding the tag offers both searches.

-- mangaIdOf(book) -> the MangaDex title a book is of: a shelf record's own,
-- else a downloaded chapter's or volume's, found by its file. nil for any
-- other book.
function M.mangaIdOf(book)
    if type(book) ~= "table" then return nil end
    if type(book.md_manga) == "string" then return book.md_manga end
    local path = book.filepath
    if type(path) ~= "string" or path:sub(1, #Src.PREFIX) == Src.PREFIX then return nil end
    local _id, d = Store.downloadByPath(path)
    if d and d.manga_id then return d.manga_id end
    local _key, v = Store.volumeByPath(path)
    return v and v.manga_id or nil
end

-- hideSeriesPill(book) -> true for a MangaDex book: its series pill only
-- repeats the title (which carries the manga's name) and crowds out the
-- tags in the top panel.
function M.hideSeriesPill(book)
    return M.mangaIdOf(book) ~= nil
end

-- tagSource(book, name) -> the list of the tag called name on the book's
-- title, or nil (not a MangaDex book, or the tag's id not known). The id
-- comes from the title's own tags (the cached title first: a download found
-- again from its file has a record with none), else the genre picker's
-- cached tag list.
function M.tagSource(book, name, list)
    if type(name) ~= "string" or name == "" then return nil end
    local id = M.mangaIdOf(book)
    if not id then return nil end
    local want = name:lower()
    local function find(list)
        for _i, t in ipairs(list or {}) do
            if type(t) == "table" and type(t.name) == "string" and t.name:lower() == want and A.isId(t.id) then
                return { list = "genre", tags = { t.id }, tag_names = { t.name } }
            end
        end
    end
    local cached, held = Store.manga[id], Store.dl_manga and Store.dl_manga[id]
    return find(cached and cached.tag_ids) or find(held and held.tag_ids) or find(list or Src.tagList())
end

-- tagActions(ctx, book, name) -> tap, hold for a tag pill (both nil: not a
-- MangaDex book, or no id for the tag, and the pill keeps what it does).
-- The tap opens the tag's list; the hold offers "Search MangaDex" and
-- "Search library". ctx.widget: the shelf; ctx.library: the pill's own
-- library search; ctx.after (optional): called once a list is open from the
-- hold (a popup closing behind it).
function M.tagActions(ctx, book, name)
    local src = M.tagSource(book, name)
    if not src and M.mangaIdOf(book) then
        -- A MangaDex book whose tag has no id here: in an older record (genre
        -- and theme ids only), and not in the tag list, which is not kept
        -- until the picker is first opened. Fetch the list, then open it;
        -- still nowhere, the library's own search.
        return function()
            Src.loadTags(function(list)
                local s2 = M.tagSource(book, name, list)
                if s2 then openList(ctx, M.listName(s2), s2)
                elseif ctx and ctx.library then ctx.library() end
            end)
            return true
        end, nil
    end
    pcall(function()
        require("logger").dbg("[bookshelf] mangadex tag", tostring(name), "book",
            tostring(type(book) == "table" and book.filepath), "source", tostring(type(book) == "table" and book.source_kind),
            "title", tostring(M.mangaIdOf(book)), "tag", tostring(src and src.tags[1]))
    end)
    if not src then return nil, nil end
    local function open() return openList(ctx, M.listName(src), src) end
    return open, function()
        local ButtonDialog = require("ui/widget/buttondialog")
        local d
        d = ButtonDialog:new{ title = name, buttons = { {
            { text = _("Search MangaDex"), callback = function()
                -- Only close the popup behind when a list opened.
                if open() then
                    UIManager():close(d)
                    if ctx and ctx.after then ctx.after() end
                end
            end },
            { text = _("Search library"), callback = function()
                UIManager():close(d)
                if ctx and ctx.library then ctx.library() end
            end },
        } } }
        UIManager():show(d)
    end
end

-- authorAction(ctx, book, name) -> a tap for an author pill on a MangaDex
-- book: MangaDex's list of that person's titles (the record keeps each
-- author's and artist's id), opened as the title dialog's author buttons do.
-- nil: not a MangaDex book, or not one of its people (the pill keeps its
-- library drill).
function M.authorAction(ctx, book, name)
    local id = M.mangaIdOf(book)
    if not id or type(name) ~= "string" then return nil end
    local cached, held = Store.manga[id], Store.dl_manga and Store.dl_manga[id]
    local want = name:lower()
    for _i, rec in ipairs({ cached, held }) do
        for _j, p in ipairs(type(rec) == "table" and rec.people or {}) do
            if type(p) == "table" and A.isId(p.id) and type(p.name) == "string" and p.name:lower() == want then
                local src = { list = "author", author = p.id, author_name = p.name }
                return function() return openList(ctx, p.name, src) end
            end
        end
    end
    return nil
end

-- volumeDialog(book, ctx) -- long-press on a whole volume.
function M.volumeDialog(book, ctx)
    local manga_id, volume = book.md_manga, book.md_volume
    local manga = Src.mangaOf(manga_id) or { id = manga_id, title = book.series_name or "", authors = {} }
    local v = Src.volumeOf(manga_id, volume)
    local have = Store.volumeDownload(manga_id, volume)
    local chapters = v and v.chapters or (have and have.chapters) or {}
    local lines = { manga.title }
    if #chapters > 0 then
        local first, last = chapters[1].chapter, chapters[#chapters].chapter
        if first and last and first ~= last then
            lines[#lines + 1] = T(_("Chapters %1 to %2"), first, last)
        elseif first then
            lines[#lines + 1] = T(_("Chapter %1"), first)
        end
    end
    local pages, groups, seen = 0, {}, {}
    for _i, ch in ipairs(chapters) do
        pages = pages + (tonumber(ch.pages) or 0)
        for _j, g in ipairs(ch.groups or {}) do
            if not seen[g] then seen[g] = true; groups[#groups + 1] = g end
        end
    end
    if have and have.pages then pages = have.pages end
    if pages > 0 then lines[#lines + 1] = T(_("Pages: %1"), pages) end
    if #groups > 0 then lines[#lines + 1] = T(_("Translated by %1"), table.concat(groups, ", ")) end
    if have then lines[#lines + 1] = _("Downloaded to this device.") end
    lines[#lines + 1] = ""
    lines[#lines + 1] = _("From MangaDex (mangadex.org).")
    local open = ctx and ctx.open
    local buttons = { {
        { text = have and _("Read") or _("Download and open"), callback = function()
            if have then
                if open then open(have.path) end
            else
                M.downloadAndOpen(book, open)
            end
        end },
        { text = have and _("Delete") or _("Download in the background"), callback = function()
            if have then
                confirm(T(_("Delete %1 from the device?"), bookName(book)), _("Delete"), function()
                    Src.deleteVolume(manga_id, volume)
                end)
            else
                Src.whenOnline(function() Src.downloadBook(book, {}) end)
            end
        end },
    } }
    if Account.signedIn() and #chapters > 0 then
        local c = Store.chaptersOf(manga_id)
        local ids, all_read = {}, true
        for _i, ch in ipairs(chapters) do
            ids[#ids + 1] = ch.id
            if not (c and c.read and c.read[ch.id]) then all_read = false end
        end
        buttons[#buttons + 1] = { { text = all_read and _("Mark unread on MangaDex") or _("Mark read on MangaDex"),
            callback = function()
                Src.markRead(manga_id, ids, not all_read, function(res, err)
                    if not res then Src.notify(Src.errorText(err)) end
                end)
            end } }
    end
    showText(bookName(book), table.concat(lines, "\n"), buttons)
end

-- chapterDialog(book, ctx) -- long-press on a chapter (or a volume book).
function M.chapterDialog(book, ctx)
    if book and book.md_volume_book then return M.volumeDialog(book, ctx) end
    local id, manga_id = book and book.md_chapter, book and book.md_manga
    if not (id and manga_id) then return end
    local manga = Src.mangaOf(manga_id) or { id = manga_id, title = book.series_name or "", authors = {} }
    local ch = Src.findChapter(manga_id, id)
    local d = Store.download(id)
    local info = ch or d or {}
    local lines = { manga.title }
    if info.volume then lines[#lines + 1] = T(_("Volume %1"), info.volume) end
    if (info.pages or 0) > 0 then lines[#lines + 1] = T(_("Pages: %1"), info.pages) end
    local groups = info.groups or {}
    if #groups > 0 then
        lines[#lines + 1] = T(_("Translated by %1"), table.concat(groups, ", "))
    elseif ch and ch.uploader then
        lines[#lines + 1] = T(_("Uploaded by %1"), ch.uploader)
    end
    if d then lines[#lines + 1] = _("Downloaded to this device.") end
    lines[#lines + 1] = ""
    lines[#lines + 1] = _("From MangaDex (mangadex.org).")

    local buttons = {}
    local open = ctx and ctx.open
    buttons[#buttons + 1] = {
        { text = d and _("Read") or _("Download and open"), callback = function()
            if d then
                local path = Src.open(book, { open = open })
                if type(path) == "string" and open then open(path) end
            else
                M.downloadAndOpen(book, open)
            end
        end },
        { text = d and _("Delete") or _("Download"), callback = function()
            if d then
                confirm(T(_("Delete %1 from the device?"), book.title or ""), _("Delete"), function()
                    Src.deleteDownload(id)
                end)
            else
                Src.whenOnline(function() Src.download(id, manga_id) end)
            end
        end },
    }
    if not d then buttons[1][2].text = _("Download in the background") end
    if ch then
        local next5 = Src.nextChapters(manga_id, id, 5)
        local rest = {}
        if ch.volume then
            local c = Store.chaptersOf(manga_id)
            for _i, other in ipairs(c and c.chapters or {}) do
                if other.volume == ch.volume and not Store.download(other.id) then rest[#rest + 1] = other end
            end
        end
        buttons[#buttons + 1] = {
            { text = _("Download next 5"), enabled = #next5 > 0, callback = function()
                Src.downloadMany(manga_id, next5)
            end },
            { text = _("Download volume"), enabled = #rest > 0, callback = function()
                Src.downloadMany(manga_id, rest)
            end },
        }
    end
    if Account.signedIn() then
        local c = Store.chaptersOf(manga_id)
        local read = c and c.read and c.read[id]
        buttons[#buttons + 1] = { { text = read and _("Mark unread on MangaDex") or _("Mark read on MangaDex"),
            callback = function()
                Src.markRead(manga_id, { id }, not read, function(res, err)
                    if not res then Src.notify(Src.errorText(err)) end
                end)
            end } }
    end
    showText(book.title or "", table.concat(lines, "\n"), buttons)
end

-- ── In Bookshelf's own book popup ──────────────────────────────────────────
-- detail(book, ctx) -> the popup's model for a chapter or a volume (Sources
-- `detail`): the header, Description and Tags are Bookshelf's, as for any
-- book; MangaDex's facts go on the Description, and what the dialogs above
-- offer becomes the MangaDex tab's cards, with the title's own (reading
-- status, follow, related, more like this) after them.
local ICON = {
    download = "\xEE\xA3\x99",    -- download
    delete   = "\xEE\xA2\xBF",    -- delete
    next     = "\xEE\xAE\xAB",    -- skip-forward
    volume   = "\xEE\x9E\xBA",    -- book-multiple
    read     = "\xEE\xA0\xAC",    -- check-all
    status   = "\xEE\x9F\x80",    -- bookmark-check
    follow   = "\xEE\xA7\x94",    -- heart-outline
    related  = "\xEE\xA8\xB8",    -- link-variant
    like     = "\xEE\xBC\xAF",    -- shape
}

function M.detail(book, ctx)
    if not (book and book.md_manga and (book.md_chapter or book.md_volume_book)) then return nil end
    local manga_id = book.md_manga
    local manga = Src.mangaOf(manga_id) or { id = manga_id, title = book.series_name or "", authors = {} }
    local open = ctx and ctx.open
    local c = Store.chaptersOf(manga_id)
    local facts, actions = {}, {}
    local function act(id, icon, text, callback, enabled)
        actions[#actions + 1] = { id = id, icon = icon, text = text, callback = callback, enabled = enabled }
    end
    local function groupsOf(list)
        local out, seen = {}, {}
        for _i, ch in ipairs(list) do
            for _j, g in ipairs(ch.groups or {}) do
                if not seen[g] then seen[g] = true; out[#out + 1] = g end
            end
        end
        return out
    end
    local have, open_fn, second
    local chapter_ids = {}
    if book.md_volume_book then
        local volume = book.md_volume
        local v = Src.volumeOf(manga_id, volume)
        have = Store.volumeDownload(manga_id, volume)
        local chapters = v and v.chapters or (have and have.chapters) or {}
        if #chapters > 0 then
            local first, last = chapters[1].chapter, chapters[#chapters].chapter
            if first and last and first ~= last then facts[#facts + 1] = T(_("Chapters %1 to %2"), first, last)
            elseif first then facts[#facts + 1] = T(_("Chapter %1"), first) end
        end
        local pages = 0
        for _i, ch in ipairs(chapters) do pages = pages + (tonumber(ch.pages) or 0) end
        if have and have.pages then pages = have.pages end
        if pages > 0 then facts[#facts + 1] = T(_("Pages: %1"), pages) end
        local groups = groupsOf(chapters)
        if #groups > 0 then facts[#facts + 1] = T(_("Translated by %1"), table.concat(groups, ", ")) end
        open_fn = function()
            if have then if open then open(have.path) end else M.downloadAndOpen(book, open) end
        end
        second = have and { text = _("Delete"), callback = function()
            confirm(T(_("Delete %1 from the device?"), bookName(book)), _("Delete"), function()
                Src.deleteVolume(manga_id, volume)
            end)
        end } or { text = _("Download in the background"), callback = function()
            Src.whenOnline(function() Src.downloadBook(book, {}) end)
        end }
        for _i, ch in ipairs(chapters) do chapter_ids[#chapter_ids + 1] = ch.id end
    else
        local id = book.md_chapter
        local ch = Src.findChapter(manga_id, id)
        have = Store.download(id)
        local info = ch or have or {}
        if info.volume then facts[#facts + 1] = T(_("Volume %1"), info.volume) end
        if (info.pages or 0) > 0 then facts[#facts + 1] = T(_("Pages: %1"), info.pages) end
        local groups = info.groups or {}
        if #groups > 0 then facts[#facts + 1] = T(_("Translated by %1"), table.concat(groups, ", "))
        elseif ch and ch.uploader then facts[#facts + 1] = T(_("Uploaded by %1"), ch.uploader) end
        open_fn = function()
            if have then
                local path = Src.open(book, { open = open })
                if type(path) == "string" and open then open(path) end
            else
                M.downloadAndOpen(book, open)
            end
        end
        second = have and { text = _("Delete"), callback = function()
            confirm(T(_("Delete %1 from the device?"), book.title or ""), _("Delete"), function()
                Src.deleteDownload(id)
            end)
        end } or { text = _("Download in the background"), callback = function()
            Src.whenOnline(function() Src.download(id, manga_id) end)
        end }
        chapter_ids[1] = id
        if ch then
            local next5 = Src.nextChapters(manga_id, id, 5)
            local rest = {}
            if ch.volume then
                for _i, other in ipairs(c and c.chapters or {}) do
                    if other.volume == ch.volume and not Store.download(other.id) then rest[#rest + 1] = other end
                end
            end
            act("next", ICON.next, _("Download next 5"), function() Src.downloadMany(manga_id, next5) end, #next5 > 0)
            act("volume", ICON.volume, _("Download volume"), function() Src.downloadMany(manga_id, rest) end, #rest > 0)
        end
    end
    if have then facts[#facts + 1] = _("Downloaded to this device.") end
    -- The title's own.
    if Account.signedIn() then
        act("status", ICON.status, _("Reading status…"), function() askStatus(manga) end)
        act("follow", ICON.follow, _("Follow / unfollow"), function() toggleFollow(manga) end)
    end
    local related = M.relatedSource(manga)
    if related and ctx and ctx.widget then
        act("related", ICON.related, T(_("Related (%1)"), #related.related), function()
            M._openList(ctx, T(_("Related to %1"), manga.title), related)
        end)
    end
    local like = M.similarSource(manga)
    if like and ctx and ctx.widget then
        act("like", ICON.like, _("More like this"), function()
            M._openList(ctx, T(_("More like %1"), manga.title), like)
        end)
    end
    facts[#facts + 1] = _("From MangaDex (mangadex.org).")
    -- Its reading status, in the popup's own selector. Finished and Unopened
    -- are also the MangaDex read marks (signed in), and Bookshelf's own
    -- "finished here" for a book not on the device; Reading and On hold are
    -- the file's, once there is one.
    local finished = #chapter_ids > 0
    for _i, cid in ipairs(chapter_ids) do
        if not (Store.finishedHere(cid) or (c and c.read and c.read[cid])) then finished = false end
    end
    local status = {
        path = have and have.path or nil,
        finished = finished,
        on_pick = function(key)
            if key ~= "complete" and key ~= "new" then return end
            local done = key == "complete"
            for _i, cid in ipairs(chapter_ids) do Store.setFinishedHere(cid, done) end
            if Account.signedIn() and #chapter_ids > 0 then
                Src.markRead(manga_id, chapter_ids, done, function(res, err)
                    if not res then Src.notify(Src.errorText(err)) end
                end)
            end
            Src.changed()
        end,
    }
    local open_text = have and _("Read") or _("Download and open")
    return {
        description = manga.description,
        facts = facts,
        actions_label = _("MangaDex"),
        actions = actions,
        status = status,
        open_text = open_text,
        open = open_fn,
        buttons = { { text = open_text, callback = open_fn }, second },
    }
end

-- localDetail(book, ctx) -> { actions_label, actions } or nil: a downloaded
-- chapter or volume, as a file on the device, keeps MangaDex's own actions
-- (next chapters, its volume, reading status, follow, related, more like
-- this) in a tab beside Bookshelf's Edit tab. The reading status selector,
-- Read and Delete are left to the Edit tab and the popup's own footer: the
-- file's status already syncs up (statusChanged).
function M.localDetail(book, ctx)
    local path = type(book) == "table" and book.filepath
    if type(path) ~= "string" or path:sub(1, #Src.PREFIX) == Src.PREFIX then return nil end
    local rec
    local _key, v = Store.volumeByPath(path)
    if v and v.manga_id then
        rec = { md_manga = v.manga_id, md_volume_book = true, md_volume = v.volume,
                title = book.title, series_name = book.series_name }
    else
        local id, d = Store.downloadByPath(path)
        if not (id and d and d.manga_id) then return nil end
        rec = { md_manga = d.manga_id, md_chapter = id, title = book.title, series_name = book.series_name }
    end
    local model = M.detail(rec, ctx)
    if not (model and model.actions and #model.actions > 0) then return nil end
    return { actions_label = model.actions_label, actions = model.actions }
end

-- ── Settings ──────────────────────────────────────────────────────────────

M.LANGUAGES = {
    { "en", function() return _("English") end },
    { "es-la", function() return _("Spanish (Latin America)") end },
    { "es", function() return _("Spanish (Spain)") end },
    { "pt-br", function() return _("Portuguese (Brazil)") end },
    { "pt", function() return _("Portuguese") end },
    { "fr", function() return _("French") end },
    { "de", function() return _("German") end },
    { "it", function() return _("Italian") end },
    { "nl", function() return _("Dutch") end },
    { "pl", function() return _("Polish") end },
    { "ru", function() return _("Russian") end },
    { "uk", function() return _("Ukrainian") end },
    { "tr", function() return _("Turkish") end },
    { "ar", function() return _("Arabic") end },
    { "id", function() return _("Indonesian") end },
    { "vi", function() return _("Vietnamese") end },
    { "th", function() return _("Thai") end },
    { "ja", function() return _("Japanese") end },
    { "ko", function() return _("Korean") end },
    { "zh", function() return _("Chinese (simplified)") end },
    { "zh-hk", function() return _("Chinese (traditional)") end },
}

local function langName(code)
    for _i, l in ipairs(M.LANGUAGES) do if l[1] == code then return l[2]() end end
    return code
end

M.RATINGS = {
    { "safe", function() return _("Safe only") end },
    { "suggestive", function() return _("Safe and suggestive") end },
    { "erotica", function() return _("Up to erotica (18+)") end },
    { "all", function() return _("Everything, including mature (18+)") end },
}

local function ratingName(level)
    for _i, r in ipairs(M.RATINGS) do if r[1] == level then return r[2]() end end
    return level
end

local function settingsChanged()
    -- Lists are cached per language and rating, so a change simply asks
    -- for the new combination next time; redraw now.
    Src.changed()
end

local function signIn(touchmenu)
    local MultiInputDialog = require("ui/widget/multiinputdialog")
    local saved = Account.details()
    local d
    d = MultiInputDialog:new{
        title = _("Sign in to MangaDex"),
        fields = {
            { text = saved.client_id or "", hint = _("API client id (personal-client-…)") },
            { text = saved.client_secret or "", hint = _("API client secret"), text_type = "password" },
            { text = saved.username or "", hint = _("MangaDex username") },
            { text = saved.password or "", hint = _("Password"), text_type = "password" },
        },
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager():close(d) end },
            { text = _("Sign in"), is_enter_default = true, callback = function()
                local f = d:getFields()
                UIManager():close(d)
                local args = {
                    client_id = (f[1] or ""):match("^%s*(.-)%s*$"),
                    client_secret = (f[2] or ""):match("^%s*(.-)%s*$"),
                    username = (f[3] or ""):match("^%s*(.-)%s*$"),
                    password = f[4] or "",
                }
                if args.client_id == "" or args.client_secret == "" or args.username == "" or args.password == "" then
                    return Src.notify(_("All four fields are needed to sign in."))
                end
                Src.whenOnline(function()
                    require("lib/bookshelf_mangadex_jobs").enqueue("meta", {
                        key = "login", kind = "login", args = args, front = true,
                        on_done = function(res, err)
                            if res and Account.save(res, args) then
                                -- Kept (masked) with the sign-in now; the
                                -- plain-text copy goes.
                                if saved.from_file then Account.forgetLoginFile() end
                                Src.dropOwnLists()
                                Src.notify(T(_("Signed in to MangaDex as %1."), res.username or args.username))
                                Src.syncNow(true)
                                if touchmenu then touchmenu:updateItems() end
                            else
                                -- The details were taken, the token they got
                                -- refused (issue 642): MangaDex's reason, not
                                -- "check your details".
                                local refused = type(err) == "string" and err:match("^refused: (.*)$")
                                Src.notify(err == "auth"
                                    and _("MangaDex did not accept those details. Check your username, password, client id and secret.")
                                    or refused and T(_("MangaDex accepted those details, but its API then refused the sign-in (%1). Try again later."), refused)
                                    or Src.errorText(err))
                            end
                        end,
                    })
                end)
            end },
        } },
    }
    UIManager():show(d)
    d:onShowKeyboard()
end

function M.signInHelp(touchmenu)
    local text = table.concat({
        _("Signing in adds shelves of the titles you follow and your reading lists, and marks chapters read on MangaDex as you finish them."),
        "",
        _("MangaDex lets apps sign in through a personal API client, made for your own account:"),
        _("1. On mangadex.org, sign in and open Settings > API Clients."),
        _("2. Create a personal client (any name)."),
        _("3. Copy its client id, and its secret (Get Secret)."),
        "",
        T(_("Typing all that on an e-reader is slow. From a computer, you can instead put it in a text file named %1 in Bookshelf's settings folder (%2), one per line:"),
          require("lib/bookshelf_mangadex_txt").FILE, require("lib/bookshelf_paths").settingsDir()),
        "client_id = …\nclient_secret = …\nusername = …\npassword = …",
        _("The sign-in fills in from it, and those lines are taken out of the file once you are signed in."),
        "",
        _("The details are kept on this device, in a file of their own, so it can sign in again by itself when MangaDex asks. Signing out forgets them."),
    }, "\n")
    showText(_("Sign in to MangaDex"), text, { { { text = _("Sign in"), callback = function() signIn(touchmenu) end } } })
end

-- firstNotice(on_accept) -- shown the first time MangaDex is switched on:
-- whose content it is and whose responsibility. Cancel leaves it off; the
-- seen flag is kept in Bookshelf's own settings (mangadex_notice_seen).
function M.firstNotice(on_accept)
    confirm(table.concat({
        _("MangaDex shelves show manga from MangaDex (mangadex.org), uploaded by its users. Bookshelf hosts nothing itself."),
        "",
        _("Scanlation groups are credited on each chapter and in every download."),
        "",
        _("What you read and download is your responsibility, under the copyright law where you live."),
        "",
        _("Bookshelf is not affiliated with MangaDex."),
    }, "\n"), _("Turn on"), on_accept)
end

-- offerFirstShelf() -- MangaDex just switched on and no shelf shows it yet:
-- offer one, so the next step is not hidden in a help text.
function M.offerFirstShelf()
    local TabModel = require("lib/bookshelf_tab_model")
    for _i, tab in ipairs(TabModel.load()) do
        if type(tab.source) == "table" and tab.source.kind == Src.ID then return end
    end
    confirm(_("Add a shelf of popular manga now? You can add more shelves of MangaDex lists later."), _("Add shelf"), function()
        M.addShelf(_("Popular manga"), { kind = Src.ID, list = "popular" })
    end)
end

-- addShelf(label, source) -> the new tab: a MangaDex shelf of that list,
-- added at the end and shown.
function M.addShelf(label, source)
    local TabModel = require("lib/bookshelf_tab_model")
    local tabs = TabModel.load()
    local tab = TabModel.newTab(tabs, label)
    tab.pending = nil
    tab.source = source
    Src.shelfDefaults(tab)
    tabs[#tabs + 1] = tab
    TabModel.save(tabs)
    pcall(function()
        local Progress = require("lib/bookshelf_scan_progress")
        local w = Progress.liveShelf()
        if w and w._setActiveChip then w:_setActiveChip(tab.id) w:_rebuild() end
    end)
    Src.changed()
    return tab
end

-- allItems() -> every row of Bookshelf > Online tools > MangaDex; menuItems() leaves out
-- what a parent's lock takes away.
local function allItems()
    local function radioMenu(list, key, default, nameOf)
        local items = {}
        for _i, entry in ipairs(list) do
            items[#items + 1] = {
                text = entry[2](),
                checked_func = function() return Src.setting(key, default) == entry[1] end,
                radio = true,
                callback = function()
                    Src.saveSetting(key, entry[1])
                    settingsChanged()
                end,
            }
        end
        return items
    end
    local function on() return Src.enabled() end
    return {
        {
            text = _("MangaDex shelves"),
            help_text = _("Shelves of manga from MangaDex. To make one, add a shelf and choose MangaDex as its source. A chapter you open is downloaded to the device, then reads like any other book."),
            checked_func = on,
            keep_menu_open = true,
            callback = function(touchmenu)
                local function switch(v)
                    Src.saveSetting("enabled", v)
                    pcall(function() require("lib/bookshelf_settings_store").flush() end)
                    Src.changed()
                    if touchmenu then touchmenu:updateItems() end
                    if v then M.offerFirstShelf() end
                end
                if Src.enabled() then return switch(false) end
                if Src.setting("notice_seen", false) == true then return switch(true) end
                M.firstNotice(function()
                    Src.saveSetting("notice_seen", true)
                    switch(true)
                end)
            end,
            separator = true,
        },
        {
            text_func = function() return T(_("Language: %1"), langName(Src.setting("lang", "en"))) end,
            enabled_func = on,
            sub_item_table_func = function() return radioMenu(M.LANGUAGES, "lang", "en") end,
        },
        {
            _rating_row = true,
            text_func = function() return T(_("Content: %1"), ratingName(Src.setting("rating", Src.DEFAULT_RATING))) end,
            enabled_func = on,
            sub_item_table_func = function()
                local items = radioMenu(M.RATINGS, "rating", Src.DEFAULT_RATING)
                -- The 18+ levels take more than a tap: typing 18+ (not a
                -- lock, but no child gets there by accident).
                for i = 3, 4 do
                    local plain_cb = items[i].callback
                    items[i].callback = function()
                        askText(_("Titles for adults"), _("Type 18+ to show titles for adults"), nil, function(text)
                            if text and text:gsub("%s", "") == "18+" then plain_cb() end
                        end)
                    end
                end
                return items
            end,
        },
        {
            text = _("Show long-strip (webtoon) titles"),
            help_text = _("Long-strip titles are drawn as one tall strip per chapter, made for scrolling on a phone. On an e-reader their pages come out tall and narrow."),
            enabled_func = on,
            checked_func = function() return Src.setting("long_strip", false) == true end,
            keep_menu_open = true,
            callback = function()
                Src.saveSetting("long_strip", not (Src.setting("long_strip", false) == true))
                settingsChanged()
            end,
        },
        {
            text = _("Hide titles with nothing to read"),
            help_text = _("MangaDex lists many licensed titles whose chapters are only links to the publisher's own site. Leave them off the shelves."),
            enabled_func = on,
            checked_func = function() return Src.setting("hide_empty", true) ~= false end,
            keep_menu_open = true,
            callback = function()
                Src.saveSetting("hide_empty", Src.setting("hide_empty", true) == false)
                settingsChanged()
            end,
        },
        {
            text = _("Hide titles that start part-way"),
            help_text = _("When a series is licensed, its early chapters are often taken off MangaDex, so what is left starts at chapter 74 or 288. Leave such titles off the shelves, for reading a series from the beginning."),
            enabled_func = on,
            checked_func = function() return Src.setting("hide_partway", true) ~= false end,
            keep_menu_open = true,
            callback = function()
                Src.saveSetting("hide_partway", Src.setting("hide_partway", true) == false)
                settingsChanged()
            end,
        },
        {
            text = _("Whole volumes as one book"),
            help_text = _("Show a title's numbered volumes as books, each downloaded as one file with its chapters in the table of contents, read straight through like the printed volume. Chapters not in a volume yet stay single chapters. Off, every chapter is its own book."),
            enabled_func = on,
            checked_func = function() return Src.volumeBooks() end,
            keep_menu_open = true,
            callback = function()
                Src.saveSetting("volumes", not Src.volumeBooks())
                settingsChanged()
            end,
        },
        {
            text = _("Data saver (smaller pages)"),
            help_text = _("Downloads MangaDex's more compressed copies of each page: about half the size, with little difference on an e-ink screen. Turn off for the original files."),
            enabled_func = on,
            checked_func = function() return Src.setting("data_saver", true) == true end,
            keep_menu_open = true,
            callback = function()
                Src.saveSetting("data_saver", not (Src.setting("data_saver", true) == true))
            end,
        },
        {
            text = _("Cover in the downloaded file"),
            help_text = _("Puts the volume's cover in each whole volume you download as its first page, so the file keeps its cover: in other apps, and after Reset book data, which clears the cover Bookshelf gives it otherwise. A volume that already starts with its cover may show it twice. Applies to new downloads; single chapters are left as they are."),
            enabled_func = on,
            checked_func = function() return Src.setting("embed_cover", true) ~= false end,
            keep_menu_open = true,
            callback = function()
                Src.saveSetting("embed_cover", Src.setting("embed_cover", true) == false)
            end,
        },
        {
            text_func = function()
                local n = tonumber(Src.setting("ahead", 0)) or 0
                if n == 0 then return _("Download ahead: off") end
                if Src.volumeBooks() then
                    local N_ = require("lib/bookshelf_plural").ngettext
                    return T(N_("Download ahead: %1 volume", "Download ahead: %1 volumes", n), n)
                end
                local N_ = require("lib/bookshelf_plural").ngettext
                return T(N_("Download ahead: %1 chapter", "Download ahead: %1 chapters", n), n)
            end,
            help_text = _("When you open a downloaded chapter or volume, however you open it, also download the next ones in the background, so they are ready without Wi-Fi."),
            enabled_func = on,
            sub_item_table_func = function()
                local items = {}
                for _i, n in ipairs({ 0, 1, 2, 3, 5 }) do
                    items[#items + 1] = {
                        text = n == 0 and _("Off") or tostring(n),
                        radio = true,
                        checked_func = function() return (tonumber(Src.setting("ahead", 0)) or 0) == n end,
                        callback = function() Src.saveSetting("ahead", n) end,
                    }
                end
                return items
            end,
        },
        {
            text_func = function() return T(_("Download folder: %1"), Src.downloadDir()) end,
            enabled_func = on,
            keep_menu_open = true,
            callback = function(touchmenu)
                local PathChooser = require("ui/widget/pathchooser")
                local start = Src.downloadDir():match("^(.*)/[^/]+$") or "/"
                UIManager():show(PathChooser:new{
                    select_directory = true, select_file = false,
                    path = start,
                    onConfirm = function(dir)
                        Src.saveSetting("dir", dir)
                        if touchmenu then touchmenu:updateItems() end
                    end,
                })
            end,
            separator = true,
        },
        {
            text_func = function()
                if Account.signedIn() then
                    return T(_("Signed in as %1"), Account.username() or "?")
                end
                return _("Sign in…")
            end,
            enabled_func = on,
            keep_menu_open = true,
            callback = function(touchmenu)
                if Account.signedIn() then
                    confirm(_("Sign out of MangaDex? The sign-in details kept on this device are forgotten too."), _("Sign out"), function()
                        Account.signOut()
                        Src.dropOwnLists()
                        if touchmenu then touchmenu:updateItems() end
                    end)
                elseif Account.details().client_id then
                    -- Signed in before (or set up from a file): straight to
                    -- the filled-in dialog.
                    signIn(touchmenu)
                else
                    M.signInHelp(touchmenu)
                end
            end,
        },
        {
            text = _("Sync reading to MangaDex"),
            help_text = _("Chapters you finish are marked read on your MangaDex account. A title you download is added to your library as Plan to read, and one you start reading as Reading, unless you gave it another status on MangaDex; it is followed too. Changes made offline or before signing in are sent later."),
            enabled_func = function() return on() and Account.signedIn() end,
            checked_func = function() return Src.setting("sync_read", true) == true end,
            keep_menu_open = true,
            callback = function()
                Src.saveSetting("sync_read", not (Src.setting("sync_read", true) == true))
            end,
            separator = true,
        },
        {
            text = _("Clear MangaDex cache"),
            help_text = _("Forgets the lists, titles and covers fetched from MangaDex. Downloaded chapters stay, in the download folder."),
            enabled_func = on,
            keep_menu_open = true,
            callback = function()
                Store.clearCache()
                Src.changed()
                Src.notify(_("MangaDex cache cleared."))
            end,
        },
        {
            text = _("About MangaDex shelves"),
            keep_menu_open = true,
            callback = function()
                showText(_("MangaDex"), table.concat({
                    _("Manga from MangaDex (mangadex.org), a site run by volunteers, without ads."),
                    "",
                    _("Chapters are translated by scanlation groups; each chapter's details credit its group. Please support the original creators by buying official releases where you can."),
                    "",
                    _("Bookshelf is not affiliated with MangaDex."),
                }, "\n"))
            end,
        },
    }
end

-- menuItems() -> Bookshelf > Online tools > MangaDex. With a content lock set by hand in
-- Bookshelf's settings file (Src.ratingLock), the Content row is not there
-- at all: nothing on the device changes it.
function M.menuItems()
    local items = allItems()
    if Src.ratingLock() then
        for i = #items, 1, -1 do
            if items[i]._rating_row then table.remove(items, i) end
        end
    end
    return items
end

return M
