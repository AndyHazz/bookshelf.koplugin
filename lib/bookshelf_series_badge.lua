-- bookshelf_series_badge.lua
-- The text of a cover's series-number pill: "#4" for any book, "Vol. 4" or
-- "Ch. 153" for a MangaDex volume or chapter, on the shelf or downloaded.
-- Required when first needed: the token expander loads this module for any
-- template with "#%series_num", and most books never need a translation.
local function _(s) return require("lib/bookshelf_i18n").gettext(s) end
local function T(...) return require("ffi/util").template(...) end

local SeriesBadge = {}

-- HAIR SPACE: the narrowest typographic space, between the label and the
-- number, so the small bold pill keeps its compact look (issue #69).
local HAIR = "\xE2\x80\x8A"

-- hairline(template) -> the template with the plain space next to %1 made a
-- hair space, whichever side of the number a translation puts its word.
function SeriesBadge.hairline(s)
    return (s:gsub(" %%1", HAIR .. "%%1"):gsub("%%1 ", "%%1" .. HAIR))
end

-- kind(book) -> "volume", "chapter" or nil. Remote MangaDex books carry
-- their flags; a downloaded one is known by its file in the download index,
-- asked only when that index is already loaded (a badge never loads it).
local function kind(book)
    if book.md_volume_book then return "volume" end
    if book.md_chapter then return "chapter" end
    local fp = book.filepath
    if type(fp) ~= "string" then return nil end
    local Store = package.loaded["lib/bookshelf_mangadex_store"]
    if type(Store) ~= "table" or Store.downloads == nil then return nil end
    if Store.volumeByPath and Store.volumeByPath(fp) then return "volume" end
    if Store.downloadByPath and Store.downloadByPath(fp) then return "chapter" end
    return nil
end
SeriesBadge.kind = kind

-- label(kind, n) -> "Vol. 4", "Ch. 153" or "#4" for that kind of book.
function SeriesBadge.label(k, n)
    n = tostring(n)
    if k == "volume" then
        return T(SeriesBadge.hairline(_("Vol. %1")), n)
    elseif k == "chapter" then
        return T(SeriesBadge.hairline(_("Ch. %1")), n)
    end
    return "#" .. HAIR .. n
end

-- text(book) -> the pill's text, or nil when the book has no number.
function SeriesBadge.text(book)
    if type(book) ~= "table" or book.series_num == nil then return nil end
    return SeriesBadge.label(kind(book), book.series_num)
end

-- pillLabel(name, book) -> book details' series pill: "Dune #2", or
-- "Solo Leveling Vol. 4" / "... Ch. 153" for a MangaDex book.
function SeriesBadge.pillLabel(name, book)
    if type(book) ~= "table" or book.series_num == nil then return name end
    local k = kind(book)
    if k then return name .. " " .. SeriesBadge.label(k, book.series_num) end
    return name .. " #" .. tostring(book.series_num)
end

-- template(format, book) -> the template with "#%series_num" made the
-- book's own label ("Vol. 4", "Ch. 153") when it is a MangaDex book with a
-- number; any other template or book is returned as it is.
function SeriesBadge.template(format, book)
    if type(format) ~= "string" or not format:find("#%series_num", 1, true) then return format end
    if type(book) ~= "table" or book.series_num == nil then return format end
    local k = kind(book)
    if not k then return format end
    local label = SeriesBadge.label(k, book.series_num):gsub("%%", "%%%%")
    return (format:gsub("#%%series_num", label))
end

return SeriesBadge
