-- lib/bookshelf_pill_fit.lua
-- Fitting the tag pills (author, series, genres) into their row.
--
-- fitLabel cuts a label too wide for its pill with an ellipsis. A series
-- pill reads "NAME #N" (or "NAME Vol. 4", "NAME Ch. 153" for a MangaDex
-- book, the word joined to its number by a hairline); the number is the part
-- worth keeping, so the name is cut and the suffix stays. TextWidget's own
-- max_width would cut from the end and take the number with it.
--
-- planOverflowRow squeezes the "+N" overflow pill into the last row. It drops
-- trailing pills to make room, but never the row's first one: a single pill
-- as wide as the row (a very long series name) used to be dropped too,
-- leaving a lone "+13". Now that pill is cut short to sit beside the "+N".
-- Pure: widths come in, a plan goes out, so it tests without widgets.
local M = {}

local ELLIPSIS = "\xE2\x80\xA6"

-- Byte offsets where each UTF-8 character of s starts.
local function charStarts(s)
    local starts = {}
    for i = 1, #s do
        local b = s:byte(i)
        if b < 0x80 or b >= 0xC0 then starts[#starts + 1] = i end
    end
    return starts
end

-- splitSuffix(label) -> name, suffix: the trailing number a cut keeps,
-- " #N", or a last word joined to a number by a hairline (U+200A) or a space
-- (" Vol. 4"); nil when the label ends in neither.
local HAIR = "\xE2\x80\x8A"
local NUM = "[%d][%d%.]*"
function M.splitSuffix(label)
    local name, suffix = label:match("^(.-)(%s+#%S+)$")
    if name then return name, suffix end
    name, suffix = label:match("^(.-)(%s+[^%s%d]+" .. HAIR .. NUM .. ")$")
    if name then return name, suffix end
    return label:match("^(.-)(%s+[^%s%d]+%s+" .. NUM .. ")$")
end

-- fitLabel(label, max_w, measure) -> label, cut to fit max_w when it is wider.
-- measure(text) -> px. A trailing number (splitSuffix) is kept whole. When not even the
-- ellipsis (and number) fits, or the label has no number, it comes back as is,
-- for the caller's own max_width to deal with.
function M.fitLabel(label, max_w, measure)
    if not label or label == "" or measure(label) <= max_w then return label end
    local name, suffix = M.splitSuffix(label)
    -- No number to keep: TextWidget's own cut does the same job, so skip the
    -- measuring.
    if not name or name == "" then return label end
    if measure(ELLIPSIS .. suffix) > max_w then return label end
    local starts = charStarts(name)
    -- Longest prefix (in characters) that fits with the ellipsis and suffix.
    local lo, hi = 0, #starts - 1
    local function prefix(n)
        if n <= 0 then return "" end
        local stop = starts[n + 1] and (starts[n + 1] - 1) or #name
        return (name:sub(1, stop):gsub("%s+$", ""))
    end
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        if measure(prefix(mid) .. ELLIPSIS .. suffix) <= max_w then lo = mid else hi = mid - 1 end
    end
    return prefix(lo) .. ELLIPSIS .. suffix
end

-- planOverflowRow(widths, gap, available_w, more_w_of, hidden)
--   -> keep, hidden, first_max_w
-- widths: the last row's pill widths, left to right. more_w_of(hidden) -> the
-- width of the "+hidden" pill. keep is how many of the row's pills stay
-- (trailing ones go, each adding to hidden). first_max_w, when set, is the
-- width the first pill must be cut to so it fits beside the "+N". When even
-- that leaves less room than the "+N" itself, the first pill goes too.
function M.planOverflowRow(widths, gap, available_w, more_w_of, hidden)
    local keep = #widths
    local row_w = 0
    for j = 1, keep do row_w = row_w + ((j == 1) and widths[j] or (gap + widths[j])) end
    local more_w = more_w_of(hidden)
    while keep > 1 and row_w + gap + more_w > available_w do
        row_w = row_w - widths[keep] - gap
        keep = keep - 1
        hidden = hidden + 1
        more_w = more_w_of(hidden)
    end
    if keep == 1 and row_w + gap + more_w > available_w then
        local room = available_w - gap - more_w
        if room >= more_w then return 1, hidden, room end
        return 0, hidden + 1, nil
    end
    return keep, hidden, nil
end

return M
