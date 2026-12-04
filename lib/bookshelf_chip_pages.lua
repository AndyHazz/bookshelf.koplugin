-- bookshelf_chip_pages.lua
-- Pure pagination math for the chip bar's nav (flex) chips. No UI / KOReader
-- deps, so it unit-tests headlessly. The chip bar feeds in each flex chip's
-- natural width and the geometry; this partitions them into pages, reserving
-- room for the page chevrons that the bar draws on the inside when there is a
-- neighbouring page. See /tmp/bookshelf-infinite-chips-design.md.

local Pages = {}

-- Width of chips[i..j] laid out adjacently, including inter-chip spacing.
local function runWidth(widths, spacing, i, j)
    if j < i then return 0 end
    local w = 0
    for k = i, j do w = w + widths[k] end
    return w + spacing * (j - i)
end

-- paginate(opts) -> { pages = { {first=,last=}, ... }, num_pages = n, multi = bool }
--   opts.widths    : array of each flex chip's natural width (px), in flex order
--   opts.spacing   : inter-chip spacing (px) between adjacent chips
--   opts.avail     : width available for flex chips + chevrons
--   opts.chevron_w : width one chevron occupies when shown
-- `multi` is true only when there is more than one page (i.e. chevrons show).
function Pages.paginate(opts)
    local widths    = opts.widths or {}
    local spacing   = opts.spacing or 0
    local avail     = opts.avail or 0
    local chevron_w = opts.chevron_w or 0
    local n = #widths
    if n == 0 then return { pages = {}, num_pages = 0, multi = false } end

    -- Everything fits: one page, no chevrons (no width reserved for them).
    if runWidth(widths, spacing, 1, n) <= avail then
        return { pages = { { first = 1, last = n } }, num_pages = 1, multi = false }
    end

    -- Greedy fill. A page that is not first reserves a left chevron; a page is
    -- the last one exactly when the rest fits without a right chevron, so we
    -- reserve a right chevron unless that holds. The chevron footprint is its
    -- own width plus one spacing gap to the chips.
    local pages = {}
    local chev  = chevron_w + spacing
    local first = 1
    while first <= n do
        local left      = (first > 1) and chev or 0
        local rem_fits  = runWidth(widths, spacing, first, n) <= (avail - left)
        local right     = rem_fits and 0 or chev
        local cap       = avail - left - right
        -- Always place at least one chip, even if it alone exceeds cap (the
        -- renderer truncates that degenerate case); then add while they fit.
        local last = first
        local cum  = widths[first]
        local k = first + 1
        while k <= n and (cum + spacing + widths[k]) <= cap do
            cum  = cum + spacing + widths[k]
            last = k
            k = k + 1
        end
        pages[#pages + 1] = { first = first, last = last }
        first = last + 1
    end
    return { pages = pages, num_pages = #pages, multi = #pages > 1 }
end

-- greedyRow(widths, spacing, first, cap) -> last: chips first.. added while
-- they fit in cap. At least one, even if it alone is wider (the renderer
-- truncates that degenerate case).
local function greedyRow(widths, spacing, first, cap)
    local last, cum = first, widths[first]
    while widths[last + 1] and cum + spacing + widths[last + 1] <= cap do
        cum = cum + spacing + widths[last + 1]
        last = last + 1
    end
    return last
end

-- spread(widths, spacing, caps) -> rows { {first, last} }, or nil when the
-- chips do not all fit in #caps rows of those capacities.
local function spread(widths, spacing, caps)
    local rows, first = {}, 1
    for r = 1, #caps do
        if first > #widths then break end
        local last = greedyRow(widths, spacing, first, caps[r])
        rows[#rows + 1] = { first = first, last = last }
        first = last + 1
    end
    if first <= #widths then return nil end
    return rows
end

-- paginateRows(opts) -> { pages = { {first=, last=, rows = { {first=,last=}, ... }} },
--                          num_pages = n, multi = bool }
-- The shelf menu wrapped onto several rows.
--   opts.widths, opts.spacing, opts.chevron_w  as paginate
--   opts.rows         rows the bar has
--   opts.avail_first  room on row 1 (the action buttons take the rest)
--   opts.avail_rest   room on every other row
-- What fits is spread evenly: the smallest share of each row's room that
-- still takes every chip, so two rows are both used even when one would
-- nearly do, and the rows end up about as full as each other. What does not
-- fit is paged, a full set of rows to a page, with the chevrons on each
-- page's last row.
function Pages.paginateRows(opts)
    local widths    = opts.widths or {}
    local spacing   = opts.spacing or 0
    local nrows     = math.max(1, opts.rows or 1)
    local first_av  = opts.avail_first or 0
    local rest_av   = opts.avail_rest or first_av
    local chevron_w = opts.chevron_w or 0
    local n = #widths
    if n == 0 then return { pages = {}, num_pages = 0, multi = false } end
    -- caps(share, back) -> each row's room at that share of it; back: the
    -- last row keeps room for the chevron back to the page before.
    local function caps(share, back)
        local out = {}
        for r = 1, nrows do
            local av = (r == 1) and first_av or rest_av
            if back and r == nrows then av = av - (chevron_w + spacing) end
            out[r] = av * share
        end
        return out
    end
    -- balanced(list, back) -> rows for every chip in list, spread evenly,
    -- or nil when they do not fit at all.
    local function balanced(list, back)
        if not spread(list, spacing, caps(1, back)) then return nil end
        local lo, hi = 0, 1
        for _i = 1, 24 do
            local mid = (lo + hi) / 2
            if spread(list, spacing, caps(mid, back)) then hi = mid else lo = mid end
        end
        return spread(list, spacing, caps(hi, back))
    end
    local whole = balanced(widths, false)
    if whole then
        return { pages = { { first = 1, last = n, rows = whole } }, num_pages = 1, multi = false }
    end
    -- Pages: every row but the last filled as it comes; the last keeps room
    -- for a chevron back (not the first page) and one on (unless the rest
    -- fits beside it).
    local pages, chev, first = {}, chevron_w + spacing, 1
    while first <= n do
        -- What is left fits one last page: spread it as a whole one is,
        -- rather than piling it onto the first row.
        if #pages > 0 then
            local rest = {}
            for k = first, n do rest[#rest + 1] = widths[k] end
            local rows = balanced(rest, true)
            if rows then
                for _i, rw in ipairs(rows) do
                    rw.first, rw.last = rw.first + first - 1, rw.last + first - 1
                end
                pages[#pages + 1] = { first = first, last = n, rows = rows }
                break
            end
        end
        local page = { first = first, rows = {} }
        for r = 1, nrows do
            if first > n then break end
            local avail = (r == 1) and first_av or rest_av
            if r == nrows then
                local left = (#pages > 0) and chev or 0
                local rest_fits = runWidth(widths, spacing, first, n) <= avail - left
                avail = avail - left - (rest_fits and 0 or chev)
            end
            local last = greedyRow(widths, spacing, first, avail)
            page.rows[#page.rows + 1] = { first = first, last = last }
            first = last + 1
        end
        page.last = first - 1
        pages[#pages + 1] = page
    end
    return { pages = pages, num_pages = #pages, multi = #pages > 1 }
end

-- pageOf(result, flex_index) -> 1-based page number holding that chip (1 if out of range).
function Pages.pageOf(result, idx)
    if not result or not result.pages then return 1 end
    for p, range in ipairs(result.pages) do
        if idx >= range.first and idx <= range.last then return p end
    end
    return 1
end

return Pages
