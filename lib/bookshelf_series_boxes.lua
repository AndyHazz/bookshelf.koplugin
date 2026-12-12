-- Adapted from OrbitUI's series-box implementation (AGPL-3.0).
-- View-only series grouping. Keep original members for drill, bulk actions and
-- metadata; only the physical bookshelf's display list is compacted.
local M = {}

local function copy(t)
    local out = {}
    for k, v in pairs(t or {}) do if k ~= "cover_bb" then out[k] = v end end
    return out
end
M.copy = copy

local function remote(fp)
    local Sources = package.loaded["lib/bookshelf_sources"]
    return Sources and Sources.isRemotePath(fp) or false
end

local function memberMeta(book, light_meta)
    local member = copy(book)
    -- A book that is not a file (a source's remote record) has no library
    -- row to look up; asking would only build the library's metadata map
    -- for nothing.
    local meta = (light_meta and not remote(book.filepath)) and light_meta(book.filepath) or nil
    for k, v in pairs(meta or {}) do
        if k ~= "cover_bb" and member[k] == nil then member[k] = v end
    end
    -- The count the box is sized from, as it stands now: painting a member
    -- (its page-count badge) writes the sidecar's count onto the record, and
    -- a box sized from that read one width before its first paint and
    -- another after, so the same page laid out differently once revisited.
    -- Not a paint's (CoverProgress marks those "paint"), for the same reason.
    member._box_pages = (member._page_src ~= "paint") and (member.page_count or member.pages) or false
    return member
end

local function name(book)
    local value = book and (book.series_name or book.series)
    return type(value) == "string" and value:match("%S") and value or nil
end

function M.isBox(item)
    return type(item) == "table" and item._series_box == true
end

function M.box(books, title, original, light_meta)
    local members, seen = {}, {}
    for _, book in ipairs(books) do
        if book.filepath and not seen[book.filepath] then
            local member = memberMeta(book, light_meta)
            members[#members+1], seen[book.filepath] = member, true
        end
    end
    if #members == 0 then return original end
    local cmp = require("lib/bookshelf_sort_engine").chainedComparator{
        -- Unnumbered books (manga chapters, 587) follow by title; the
        -- file name only breaks a tie between equal titles.
        {key="series_index"}, {key="title"}, {key="filename"},
    }
    table.sort(members, cmp)
    local box = copy(original)
    box.filepath, box.path = nil, nil
    -- The section its books came from (a Home folder, a shelf spilled into
    -- a shelf of shelves) stays: the box is one of that run's books, under
    -- its label, not a break in it (issue 620). prepare() never boxes books
    -- from two sections together.
    box.kind, box.series_name, box.label, box.name = "series", title, title, title
    box.title, box.display_title = title, title
    box.books, box.first_book, box.book_count = members, members[1], #members
    -- A source's series may stand on fewer books than it has (MangaDex
    -- stands a title on its first chapters): its own counts are the truth.
    if original and original.source_series and tonumber(original.book_count) then
        box.book_count = tonumber(original.book_count)
    end
    box.books_meta = nil
    box.author, box.authors = members[1].author, members[1].authors
    box._series_box = true
    box._series_box_key = (original and (original.shelf_section_path or original.shelf_section) or "") .. "\0" .. title
    box._series_display_books = nil
    box._series_sort_book = copy(original or members[1])
    -- A box has no reading status of its own, nor a borrowed cover buffer.
    box.status, box._status, box.percent_finished, box.series_num = nil, nil, nil, nil
    return box
end

-- onlyBook(books) -> the book, when the list holds one distinct file; else nil.
function M.onlyBook(books)
    local first
    for _, book in ipairs(books or {}) do
        if not book.filepath then return nil end
        if not first then first = book
        elseif book.filepath ~= first.filepath then return nil end
    end
    return first
end

-- A record from a source that orders and groups its own levels (fetch mode:
-- a catalogue, MangaDex) is left where the source put it once the reader
-- opens one of the source's folders (a MangaDex title): every record there
-- carries the folder's series, so the whole level would otherwise turn into
-- one box of itself. On the shelf itself (prepare's box_paged) its books are
-- boxed like any others (issue 640), except a source whose top-level records
-- are its own series already (own_series: MangaDex, where a title of one
-- book stands as that book and two titles can share a name).
local function fromPagedSource(item, box_paged)
    local kind = item.source_kind
    if not kind or item.is_opds then return false end
    local ok, Sources = pcall(require, "lib/bookshelf_sources")
    if not (ok and Sources.isPaged(kind)) then return false end
    if not box_paged then return true end
    local spec = Sources.get(kind)
    return (spec and spec.own_series == true) or false
end

-- prepare(items, light_meta, opts) gives the display list, series boxed.
-- opts.box_paged: the list is a shelf's top level, so a fetch-mode source's
-- books are boxed too (fromPagedSource). Off, they are left loose: a caller
-- that forgets it leaves books unboxed rather than a title boxed into itself.
function M.prepare(items, light_meta, opts)
    local box_paged = type(opts) == "table" and opts.box_paged or false
    local out, groups = {}, {}
    for _, item in ipairs(items or {}) do
        -- Native author/tag groups can contain only file identifiers. Resolve
        -- series membership from the light cache, never by decoding covers.
        if item.filepath and not item.books and not item.is_remote and not name(item) and light_meta then
            local meta = memberMeta(item, light_meta)
            if name(meta) then item = meta end
        end
        if M.isBox(item) then
            out[#out+1] = item
        elseif item.books then
            -- A source's folder that says it is a series (a manga, say:
            -- lib/bookshelf_sources) is boxed like Bookshelf's own series.
            if name(item) and (not item.kind or item.kind == "series" or item.source_series) then
                -- One volume on the shelf is a book, not a box set.
                local only = M.onlyBook(item.books)
                out[#out+1] = only or M.box(item.books, name(item), item, light_meta)
            else
                local group = copy(item)
                group._series_display_books = M.prepare(item.books, light_meta, opts)
                out[#out+1] = group
            end
        elseif item.filepath and name(item) and not item.is_remote and not item.source_nav
                and not fromPagedSource(item, box_paged) then
            -- A source's folder (source_nav) without books has a series name
            -- and a path as well (a MangaDex title not probed yet). Boxed with
            -- others of that name, only the first folder could be opened.
            --
            -- Distinct physical sections may contain different editions of
            -- a series: do not silently merge those collections together.
            -- A section with no path (a shelf of shelves' spill) is told
            -- apart by its label.
            local key = (item.shelf_section_path or item.shelf_section or "") .. "\0" .. name(item)
            local g = groups[key]
            if not g then
                g = {books={}, title=name(item), original=item, at=#out+1}
                groups[key] = g
                out[g.at] = g
            end
            g.books[#g.books+1] = item
        else
            out[#out+1] = item
        end
    end
    for _, g in pairs(groups) do
        out[g.at] = M.onlyBook(g.books) or M.box(g.books, g.title, g.original, light_meta)
    end
    return out
end

function M.displayCount(item)
    if M.isBox(item) then return 1 end
    local books = item._series_display_books or item.books
    return books and #books > 0 and #books or 1
end

-- Page maps and entry caches must notice a different compacted membership,
-- even when a parent group's total number of books has not changed.
-- A box's own look (lib/bookshelf_box_looks) counts too: its style changes
-- its size, its colours its paint. Nothing stored adds nothing.
function M.signature(item)
    local parts = { item._series_box_key or "group" }
    for _, child in ipairs(item._series_display_books or item.books or {}) do
        parts[#parts+1] = M.isBox(child) and M.signature(child) or child.filepath or "?"
    end
    if M.isBox(item) then
        local look = require("lib/bookshelf_box_looks").signature(item.series_name)
        if look ~= "" then parts[#parts+1] = "look=" .. look end
    end
    return table.concat(parts, "\0")
end

-- A restored box must not widen a folder/filter-local series to the whole
-- library. Persist file identifiers only, then intersect fresh membership.
-- group: the library's series of that name, or nil when the library has
-- none. record_for(fp) (optional): the shelf source's own record for a file
-- the library does not hold (a Kindle Virtual Library book, issue 634);
-- without it such a book was dropped, and the box reopened with only the
-- books the library's Series shelf has. The source's record comes first: a
-- converted Kindle book is a library file too, and the library's record
-- (EPUB) failed the shelf's Format filter that the source's (KFX) passed.
function M.restore(group, files, title, light_meta, record_for)
    local by, books = {}, {}
    for _, book in ipairs(group and group.books or {}) do
        if book.filepath then by[book.filepath] = book end
    end
    for _, fp in ipairs(files) do
        local book = (record_for and record_for(fp)) or by[fp]
        if book then books[#books+1] = book end
    end
    if #books == 0 then return nil end
    return M.box(books, title, group or {}, light_meta)
end

-- A member's spine width in px at full height, the way plan sizes a spine.
-- same_size: the shelf's Book sizes is Same (true), so every book is the
-- default thickness, as the loose spines beside the box are
-- (SpineShelf.bookShape). Equal height ("height") keeps each book's own.
-- memberPages(member) -> the page count a member's spine is sized from: the
-- stored count (not a layout render's), else the one the box was made with.
local function memberPages(member)
    local pages
    local ok, SpineShelf = pcall(require, "lib/bookshelf_spine_shelf")
    if ok and SpineShelf and member.filepath then
        local pp, _ps, _known, psrc = SpineShelf.cachedProgress(member.filepath)
        if pp and psrc ~= "render" then pages = pp end
    end
    if member._box_pages ~= nil then
        pages = pages or member._box_pages or nil
    else
        pages = pages or member.page_count or member.pages
    end
    return pages
end

local function spinePx(member, auto_thick, same_size)
    local SpineLayout = require("lib/bookshelf_spine_layout")
    local Screen = require("device").screen
    if same_size == true then return Screen:scaleBySize(SpineLayout.spineWidthDp(nil) * auto_thick) end
    return Screen:scaleBySize(SpineLayout.spineWidthDp(memberPages(member)) * auto_thick)
end

-- The most books a slipcase shows; its count label says how many it holds.
M.SLIPCASE_SPINES = 8

-- FLAT_BOXES: the Lay flat box style (a pile of the series' books). Off
-- for now: it doesn't work well enough yet. The drawing stays, so turning
-- this on brings it back; while off, a box set to it (shelf or its own)
-- draws with a cover and the editors don't offer it.
M.FLAT_BOXES = false

-- boxStyleOn(style) -> the style, or "cover" for Lay flat while it's off.
function M.boxStyleOn(style)
    if style == "flat" and not M.FLAT_BOXES then return "cover" end
    return style
end
-- The narrowest a slipcase goes, as a share of a face-out cover's width, and
-- whether it also widens to fit its series name.
M.SLIPCASE_MIN_SHARE = 0.5
M.SLIPCASE_NAME_FIT = true

-- The series names' widths at the spine-title size, kept across builds:
-- measuring one took a text widget per name and per way of breaking it in
-- two, for every box on every build (PW5, a MangaDex shelf of 99 boxes:
-- 662 ms of a 974 ms plan). Keyed by UI font, size and name, so another
-- font or size measures again; emptied when it grows past NAME_FIT_KEEP.
local NAME_FIT_KEEP = 1000
local _name_fit, _name_fit_n = {}, 0

local function nameWidth(fit, t)
    local TW = require("lib/bookshelf_colour_text")
    local tw = TW:new{ text = t, face = fit.face, padding = 0 }
    local wd = tw:getSize().w
    if tw.free then tw:free() end
    return wd
end

-- nameFit(name, size) -> { one = the name's width on one line }.
local function nameFit(name, size)
    local BFont = require("lib/bookshelf_fonts")
    local font = BFont.getUIFontFace() or "cfont"
    local key = font .. "\0" .. tostring(size) .. "\0" .. name
    local fit = _name_fit[key]
    if fit then return fit end
    if _name_fit_n >= NAME_FIT_KEEP then _name_fit, _name_fit_n = {}, 0 end
    fit = { name = name, face = BFont:getFace(font, size) }
    fit.one = nameWidth(fit, name)
    _name_fit[key], _name_fit_n = fit, _name_fit_n + 1
    return fit
end

-- nameBreak(fit) -> { line1, line2 }, the longer line's width: the best
-- break of the name into two lines, by word (nil for a single word): the
-- one whose longer line is shortest, the earlier on a tie. Measured the
-- first time a box needs it, and not at every break: the first line widens
-- and the second narrows with each word moved across, so the best is where
-- they cross. The walk starts where the characters split evenly, so a name
-- of nine words takes about four widths instead of sixteen.
local function nameBreak(fit)
    if fit.split == nil then
        local words = {}
        for word in fit.name:gmatch("%S+") do words[#words + 1] = word end
        local last = #words - 1   -- the last break: before the last word
        if last < 1 then
            fit.split = false
            return nil
        end
        local wa, wb = {}, {}
        local function first(k)
            wa[k] = wa[k] or nameWidth(fit, table.concat(words, " ", 1, k))
            return wa[k]
        end
        local function second(k)
            wb[k] = wb[k] or nameWidth(fit, table.concat(words, " ", k + 1))
            return wb[k]
        end
        local k, run = last, 0
        for i = 1, last do
            run = run + #words[i] + 1
            if 2 * run >= #fit.name then k = i break end
        end
        -- lo: the last break whose first line is the narrower (0: none).
        local lo
        if first(k) < second(k) then
            while k < last and first(k + 1) < second(k + 1) do k = k + 1 end
            lo = k
        else
            while k > 1 and first(k - 1) >= second(k - 1) do k = k - 1 end
            lo = k - 1
        end
        -- The best is lo (its second line the longer) or lo + 1 (its first).
        local at
        if lo < 1 then at = 1
        elseif lo >= last then at = last
        elseif second(lo) <= first(lo + 1) then at = lo
        else at = lo + 1 end
        fit.split = { table.concat(words, " ", 1, at), table.concat(words, " ", at + 1) }
        fit.split_w = math.max(first(at), second(at))
    end
    return fit.split or nil, fit.split_w
end

-- slipcaseGeometry(book, base, opts, style) -> the face-out box set's shape;
-- style is geometry's resolved one ("plain" for a bare front), styleFor
-- when left out.
--
-- A face-out cover's height (base.h), and as wide as its books, up to a
-- face-out cover's width (base.w): an open-topped slipcase with the books
-- standing in it spine-out, their heads above its rim, so each one's top and
-- status mark show. The front, printed with the first cover, is shorter than
-- the books by `rise`; the name strip runs along its foot as on the
-- spine-out box. Up to SLIPCASE_SPINES books, at their own spine widths, or
-- sharing the cover's width in proportion to them when they would not fit.
-- A portrait cover's width to its height: the widest a slipcase may be.
M.PORTRAIT_ASPECT = 0.7

function M.slipcaseGeometry(book, base, opts, style)
    local Screen = require("device").screen
    local SpineLayout = require("lib/bookshelf_spine_layout")
    local SpineShelf = require("lib/bookshelf_spine_shelf")
    local px_per_dp = Screen:scaleBySize(100) / 100
    local auto_thick = SpineLayout.autoThickness(
        opts.row_h and px_per_dp > 0 and (opts.row_h / px_per_dp) or nil)
    local count = #book.books
    local border = math.max(2, Screen:scaleBySize(2))
    local h = base.h
    -- No wider than a portrait cover of this height: base.w is the title's
    -- cover, and a landscape one (a webtoon's banner art) let a long name
    -- widen the box to a banner (maintainer, PW5).
    local max_w = math.max(2, math.min(base.w, math.floor(h * M.PORTRAIT_ASPECT),
        (opts.content_w or base.w) - 2 * (opts.end_margin or 0)))
    local label_size = SpineShelf.titleSize(base.ref_w_dp)
    local strip_h = SpineShelf.textHeight(label_size) + 2 * math.max(1, Screen:scaleBySize(2))
    local rise = math.max(Screen:scaleBySize(48), math.floor(h * 0.27))
    local n = math.min(count, M.SLIPCASE_SPINES)
    -- The side boards stand the full height either side of the books, a
    -- little thicker than the front's frame so they read as walls.
    local wall = 2 * border
    -- The books at their own widths, and the box as wide as they are: a
    -- two-book series is a narrow slipcase, not two doorstops filling a
    -- cover's width. Only past a face-out cover's width are they squeezed
    -- to share it.
    local nat, sum = {}, 0
    for i = 1, n do
        nat[i] = math.max(1, spinePx(book.books[i], auto_thick, opts.same_size))
        sum = sum + nat[i]
    end
    -- Never so thin the series cannot be told: at least SLIPCASE_MIN_SHARE of
    -- a cover's width, and (SLIPCASE_NAME_FIT) wide enough for the name at
    -- the spine-title size, within the cover's width. A name that will not
    -- go on one line at that width wraps to two, broken where the longer
    -- line is shortest, so a long name asks for half its width, not all.
    local pad = math.max(1, Screen:scaleBySize(3))
    local base_w = math.max(sum + 2 * wall, math.floor(max_w * M.SLIPCASE_MIN_SHARE))
    local want = base_w
    local name_lines
    if M.SLIPCASE_NAME_FIT then
        pcall(function()
            local fit = nameFit(book.series_name or "", label_size)
            local frame = 2 * border + 2 * pad
            local one = fit.one + frame
            if one <= base_w then return end
            local split, split_w = nameBreak(fit)
            local best_w = split and (split_w + frame)
            if split and best_w < one then
                want = math.max(base_w, best_w)
                name_lines = { split[1], split[2] }
            else
                want = math.max(base_w, one)
            end
        end)
    end
    local w = math.min(max_w, want)
    if name_lines then
        strip_h = 2 * SpineShelf.textHeight(label_size) + 2 * math.max(1, Screen:scaleBySize(2))
    end
    local inner_w = w - 2 * wall
    local spines, x = {}, 0
    for i = 1, n do
        local sw = (i == n) and (inner_w - x)
                   or math.max(1, math.floor(inner_w * nat[i] / sum + 0.5))
        spines[i] = { member = i, x = x, w = sw }
        x = x + sw
    end
    -- The box is as deep as its books, so its side walls show above the rim
    -- by the band a book's page top takes (its depth, foreshortened), and
    -- then run back behind the books.
    local wall_top = math.min(rise, SpineLayout.topEdgeHeight(h, base.aspect,
        Screen:scaleBySize(5)))
    return { style = "slipcase", w = w, h = h, face_h = base.face_h or h, wall_top = wall_top,
             depth = base.depth, lid = 0, border = border, wall = wall, strip_h = strip_h,
             label_size = label_size, rise = rise, front_h = h - rise,
             pad = pad, spines = spines, name_lines = name_lines,
             count = count,
             -- Series boxes: Plain (issue 577): no picture on the front, the
             -- name and read count where a picture box has them. Same size.
             plain = ((style or M.styleFor(book, opts)) == "plain") or nil }
end

-- How many face-out covers wide a Spines box can grow.
M.SPINES_MAX_COVERS = 2

-- spinesGeometry(book, base, opts) -> the spine-out box's shape (Series
-- boxes: Spines).
--
-- A box standing at the front of the plank like a spine, as tall as the
-- books around it: a lid (the depth band above the front, where its read
-- count is printed), then a front holding its books spine-out with the first
-- cover printed across them, then a strip with the series name. The spines
-- are the members' own widths, scaled to the opening, and the box is never
-- wider than two face-out covers (base.w) or the row: a series with more
-- than fit shows the first ones, and the count says how many it holds.
function M.spinesGeometry(book, base, opts)
    local Screen = require("device").screen
    local SpineLayout = require("lib/bookshelf_spine_layout")
    local SpineShelf = require("lib/bookshelf_spine_shelf")
    local px_per_dp = Screen:scaleBySize(100) / 100
    -- Its spines carry their titles: thicker with Spine text, as loose ones.
    local auto_thick = SpineLayout.autoThickness(
        opts.row_h and px_per_dp > 0 and (opts.row_h / px_per_dp) or nil)
        * ((SpineShelf.textThicken and SpineShelf.textThicken(opts.text_scale)) or 1)
    local count = #book.books
    local border = math.max(2, Screen:scaleBySize(2))
    local face_h = base.face_h or base.h
    local lid = math.max(1, base.h - face_h)
    local row_w = math.max(2, (opts.content_w or base.w) - 2 * (opts.end_margin or 0))
    -- Up to two face-out covers wide (SPINES_MAX_COVERS), so a long series
    -- shows a fair run of its books, the more so with Spine text past 100%
    -- making each one thicker.
    local max_w = math.min(row_w, math.max(2, M.SPINES_MAX_COVERS * base.w))
    -- The name is set at the size of the shelf's spine titles.
    local label_size = SpineShelf.titleSize(base.ref_w_dp)
    local strip_h = SpineShelf.textHeight(label_size) + 2 * math.max(1, Screen:scaleBySize(2))
    local inner_h = math.max(1, face_h - 2 * border - strip_h)
    local pad = math.max(1, Screen:scaleBySize(3))
    local scale = inner_h / base.h
    local spines, used = {}, 2 * border
    for i = 1, count do
        local w = math.max(Screen:scaleBySize(6), math.floor(
            spinePx(book.books[i], auto_thick, opts.same_size) * scale + .5))
        if used + w > max_w then break end
        spines[#spines + 1] = { member = i, w = w }
        used = used + w
    end
    return { style = "spines", w = used, h = base.h, face_h = face_h, lid = lid,
             depth = lid, border = border, strip_h = strip_h, inner_h = inner_h,
             label_size = label_size, pad = pad, spines = spines, count = count }
end

-- memberTitle(member) -> the title a member's spine shows inside its box. A
-- title that starts with the member's own series name and ", " ("Solo
-- Leveling, Volume 1", as a source or a download names its books) shows only
-- the rest: the box's band already names the series. The top panel and book
-- details keep the whole title.
M.TITLE_SEP = ", "
function M.memberTitle(member)
    local title = member.display_title or member.title or member.label or ""
    local series = member.series_name
    if type(series) ~= "string" or series == "" then series = member.series end
    if type(series) ~= "string" or series == "" then return title end
    local prefix = series .. M.TITLE_SEP
    if #title <= #prefix or title:sub(1, #prefix) ~= prefix then return title end
    local rest = title:sub(#prefix + 1)
    if not rest:find("%S") then return title end
    return rest
end

-- memberLook(member, i, shared, box) -> the look member i's spine takes in
-- its box: its own cover's, as a loose spine's (SpineShelf.shownLook), when
-- it has a picture of its own; else the series' look for its place
-- (SpineShelf.seriesLook), so a box of a server's books, which share their
-- title's one cover or have none, is not a pile of one grey. shared: how
-- many of the box's members show each picture (pictureCounts); one shown by
-- several, or the box's own, is borrowed, not the member's.
function M.memberLook(member, i, shared, box)
    local SpineShelf = require("lib/bookshelf_spine_shelf")
    local shown = SpineShelf.shownLook(member)
    local p = member.cover_image_path
    local borrowed = type(p) == "string" and p ~= ""
        and ((shared and (shared[p] or 0) > 1) or p == (box and box.cover_image_path))
    if shown and shown.sampled and not borrowed then return shown end
    local look = SpineShelf.seriesLook((box and box.series_name) or member.series_name, i)
    if shown and shown.aspect then
        local copied = {}
        for k, v in pairs(look) do copied[k] = v end
        copied.aspect = shown.aspect
        look = copied
    end
    return look
end

-- pictureCounts(books) -> { [cover_image_path] = how many of them show it }.
function M.pictureCounts(books)
    local out = {}
    for _, m in ipairs(books or {}) do
        local p = m.cover_image_path
        if type(p) == "string" and p ~= "" then out[p] = (out[p] or 0) + 1 end
    end
    return out
end

-- flatGeometry(book, base, opts) -> the laid-flat box's shape (Series
-- boxes: Lay flat).
--
-- The box set stands as a pile of its own books lying on their sides, first
-- in the series on top (its cover is the top face, as a box's front shows
-- its first book's), on a slim band carrying the series name (the
-- band counts in its height). Each member is the entry a loose spine of it
-- would be (its width from the page count and the shelf's thickness
-- modifiers, as plan sizes spines), standing as tall as the box (base.h),
-- and they pile as a stack of loose flat books does (FlatStack.shape). As
-- many as fit under the row's limit less the band; the rest are inside.
function M.flatGeometry(book, base, opts)
    local Screen = require("device").screen
    local SpineLayout = require("lib/bookshelf_spine_layout")
    local SpineShelf = require("lib/bookshelf_spine_shelf")
    local FlatStack = require("lib/bookshelf_flat_stack")
    local BookBinding = require("lib/bookshelf_book_binding")
    local px_per_dp = Screen:scaleBySize(100) / 100
    local auto_thick = SpineLayout.autoThickness(
        opts.row_h and px_per_dp > 0 and (opts.row_h / px_per_dp) or nil)
    local text_k = (SpineShelf.textThicken and SpineShelf.textThicken(opts.text_scale)) or 1
    local pct = tonumber(opts.thickness_pct)
    if not (pct and pct >= 40 and pct <= 300 and pct ~= 100) then pct = nil end
    -- The name is set at the size of the shelf's spine titles, as the
    -- slipcase's is, on a band at the foot. A box standing as a shelf item
    -- of its own (base.own) has its name on the shelf edge instead, as a
    -- group's badge (rowWidget), and no band.
    local label_size = SpineShelf.titleSize(base.ref_w_dp)
    local band_h = (not base.own)
        and (SpineShelf.textHeight(label_size) + Screen:scaleBySize(4)) or nil
    local limit = FlatStack.limit(opts.row_h or base.h) - (band_h or 0)
    -- Favourites, as plan marks a loose spine's (its star or heart).
    local ok_rc, rc = pcall(require, "readcollection")
    local favs = ok_rc and type(rc) == "table" and rc.coll and rc.coll.favorites or nil
    local run, sum_t, peak = {}, 0, 0
    local shared = M.pictureCounts(book.books)
    for i, member in ipairs(book.books or {}) do
        local _aspect, look, pages = SpineShelf.bookShape(M.memberLook(member, i, shared, book),
            memberPages(member), opts.same_size)
        local w_dp = SpineLayout.spineWidthDp(pages) * auto_thick
        if pct then w_dp = w_dp * pct / 100 end
        w_dp = math.max(8, w_dp * text_k)
        local e = {
            book = member, item = member, w = Screen:scaleBySize(w_dp), h = base.h,
            w_dp = w_dp, ref_w_dp = base.ref_w_dp, look = look,
            author = member.author or (member.authors and member.authors[1]) or nil,
            binding = BookBinding.resolve(member, member, opts),
            face_out = false, flat = true,
            favourite = (favs and member.filepath and favs[member.filepath] ~= nil) or false,
        }
        -- A filename-style "2 - Title" loses its number to the foot, as a
        -- group's spines do (SpineShelf.seriesPrefix).
        local num = member.series_num and tostring(member.series_num) ~= ""
                    and tostring(member.series_num) or nil
        e.label, e.series_num = SpineShelf.seriesPrefix(M.memberTitle(member), num)
        -- Never an empty pile: the first book stands even past the limit.
        local h = FlatStack.peak(peak, sum_t, e)
        if #run > 0 and h > limit then break end
        run[#run + 1] = e
        sum_t, peak = sum_t + e.w, h
    end
    -- Piled the other way up: the first books chosen, the first on top.
    -- Turned over, a lower book's face may poke up where it did not: the
    -- last in the series (now at the bottom) goes until the pile fits.
    local pile = {}
    for i = #run, 1, -1 do pile[#pile + 1] = run[i] end
    local stack, w, h = FlatStack.shape(pile)
    while #pile > 1 and h > limit do
        table.remove(pile, 1)
        stack, w, h = FlatStack.shape(pile)
    end
    return { style = "flat", w = w, h = h + (band_h or 0), face_h = stack.face_h,
             depth = stack.face_h, stack = stack, band_h = band_h,
             label_size = label_size, count = #(book.books or {}) }
end

-- styleFor(book, opts) -> "cover" | "plain" | "spines" | "flat": the style
-- this box is drawn in. The series' own (lib/bookshelf_box_looks) when it
-- has one, else the shelf's: opts.series_box_style "spines" or "flat",
-- opts.series_box_plain for Plain, else Cover.
function M.styleFor(book, opts)
    opts = opts or {}
    local own = book and require("lib/bookshelf_box_looks").style(book.series_name)
    if own then return M.boxStyleOn(own) end
    local shelf = opts.series_box_style
    if shelf == "spines" or (shelf == "flat" and M.FLAT_BOXES) then return shelf end
    if opts.series_box_plain then return "plain" end
    return "cover"
end

-- storedRGB(c) -> r, g, b of a stored colour (lib/bookshelf_box_looks), or
-- nil. A stored grey is that grey on every channel.
local function storedRGB(c)
    if type(c) ~= "table" then return nil end
    if type(c.grey) == "number" then
        local v = math.max(0, math.min(255, math.floor(c.grey + 0.5)))
        return v, v, v
    end
    local hex = c.hex and require("lib/bookshelf_color").normaliseHex(c.hex)
    if not hex then return nil end
    return tonumber(hex:sub(2, 3), 16), tonumber(hex:sub(4, 5), 16), tonumber(hex:sub(6, 7), 16)
end

-- The ink a box prints its name and count in when the series has no colours.
function M.nameInk(night)
    local BB = require("ffi/blitbuffer")
    return night and BB.ColorRGB32(30, 28, 24, 255) or BB.ColorRGB32(246, 239, 219, 255)
end

-- lookColors(series_name, first_look, night, ink_on) -> board, ink, cr, cg, cb:
-- the colours a series' box paints its board and name in, and its custom
-- board by day (nil when unset) for faces shaded from it. Unset, the board
-- is the first cover's (SpineShelf.boardColor) and the ink the box's own; a
-- custom colour is inverted in night mode, as the boards are. With a custom
-- board and no custom ink, the ink is black or white by the Rec. 601 luma,
-- as painted, of the surface the text sits on: the board times ink_on
-- (default 1; the spine-out box's name strip is 0.7 of it).
function M.lookColors(series_name, first_look, night, ink_on)
    local BB = require("ffi/blitbuffer")
    local bg, fg
    if type(series_name) == "string" and series_name ~= "" then
        bg, fg = require("lib/bookshelf_box_looks").colors(series_name)
    end
    local function shown(r, g, b)
        if night then r, g, b = 255 - r, 255 - g, 255 - b end
        return r, g, b
    end
    local board
    local cr, cg, cb = storedRGB(bg)
    if cr then
        local br, bgr, bb_ = shown(cr, cg, cb)
        board = BB.ColorRGB32(br, bgr, bb_, 255)
    else
        board = require("lib/bookshelf_spine_shelf").boardColor(first_look or { r = 60, g = 60, b = 60 }, night)
    end
    local ink
    local fr, fgr, fb = storedRGB(fg)
    if fr then
        fr, fgr, fb = shown(fr, fgr, fb)
        ink = BB.ColorRGB32(fr, fgr, fb, 255)
    elseif cr then
        local f = ink_on or 1
        local sr, sg, sb = shown(math.min(255, cr * f), math.min(255, cg * f), math.min(255, cb * f))
        local v = (0.299 * sr + 0.587 * sg + 0.114 * sb) < 128 and 255 or 0
        ink = BB.ColorRGB32(v, v, v, 255)
    else
        ink = M.nameInk(night)
    end
    return board, ink, cr, cg, cb
end

-- geometry(book, base, opts) -> the box's shape, or nil for anything else.
-- By styleFor: "spines" is the spine-out box, "flat" the pile of its books
-- (Lay flat), "cover" and "plain" the slipcase (plain = true for Plain).
-- Readers go by the shape's own style, never the shelf's, as one shelf can
-- hold boxes of every style.
function M.geometry(book, base, opts)
    if not M.isBox(book) then return nil end
    opts = opts or {}
    local style = M.styleFor(book, opts)
    if style == "spines" then return M.spinesGeometry(book, base, opts) end
    if style == "flat" then return M.flatGeometry(book, base, opts) end
    return M.slipcaseGeometry(book, base, opts, style)
end

-- shadowColumns(p, x, inset) -> the columns the row's recess shadow follows:
-- one, the box's own footprint, measured from the row's baseline.
function M.shadowColumns(p, x, _inset)
    -- The spine-out box stands at the front edge like a spine: one rectangle.
    if p.style == "spines" then return { { x = x, w = p.w, h = p.h, foot = 0 } } end
    -- Laid flat: the pile's skyline, as a stack of loose flat books casts,
    -- standing on its name band.
    if p.style == "flat" then
        return require("lib/bookshelf_flat_stack").shadowColumns(p.stack, x, p.band_h)
    end
    -- Stands at the front edge like a spine, so no face-out inset. The
    -- slipcase's outline: its books the full height in the middle, its side
    -- walls only as high as their tops. One rectangle cast the books' shadow
    -- from the box's outer edge, a wall's width off them.
    local wall_h = p.front_h + p.wall_top
    return { { x = x, w = p.wall, h = wall_h, foot = 0 },
             { x = x + p.wall, w = p.w - 2 * p.wall, h = p.h, foot = 0 },
             { x = x + p.w - p.wall, w = p.wall, h = wall_h, foot = 0 } }
end

return M
