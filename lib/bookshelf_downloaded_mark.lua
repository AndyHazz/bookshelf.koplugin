--[[
bookshelf_downloaded_mark.lua -- whether a book wears the downloaded tick.
One rule for every surface that draws it (cover grid, face-outs, list rows,
folder and series stacks, spines, series boxes), kept free of widgets so the
painters and their tests can all load it.
]]

local M = {}

-- wanted(book) -> true when the book is on the device (book.downloaded: an
-- OPDS download, a MangaDex chapter, volume or title) and not on a shelf of
-- nothing but downloads (downloaded_mark_off: MangaDex's Downloaded shelf),
-- where the tick would say nothing.
-- A registered source's record (MangaDex: "mangadex://...") is marked the
-- other way round, by cloud() below: what is NOT on the device. A tick on
-- what was downloaded did not say what it meant, and went with the book's
-- selection (maintainer, PW5). OPDS keeps its tick: in a catalogue, "you
-- have this already" is the news.
local function sourceRemote(book)
    local fp = book.filepath
    if type(fp) ~= "string" or fp:find("^OPDS://") then return false end
    local ok, Sources = pcall(require, "lib/bookshelf_sources")
    return ok and Sources and Sources.isRemotePath and Sources.isRemotePath(fp) or false
end

-- fromSource(book) -> a registered source's record (it says so in
-- source_kind; a downloaded one carries its local path, so the path alone
-- does not tell).
local function fromSource(book)
    local kind = book.source_kind
    if type(kind) ~= "string" or kind == "opds" then return false end
    local ok, Sources = pcall(require, "lib/bookshelf_sources")
    return ok and Sources and Sources.get and Sources.get(kind) ~= nil or false
end

function M.wanted(book)
    return type(book) == "table" and book.downloaded == true and not book.downloaded_mark_off
        and not sourceRemote(book) and not fromSource(book)
end

-- cloud(book) -> true for a book a registered source has and the device does
-- not (a MangaDex chapter or volume not downloaded): tapped, it is fetched
-- first. Not a title (its books say it), nor a stand-in while a list loads.
function M.cloud(book)
    if type(book) ~= "table" or book.downloaded == true then return false end
    if book.is_folder or book.books or book.skeleton or book.md_skeleton then return false end
    return sourceRemote(book)
end

-- cloudGlyph(book) -> the glyph for a cloud() book: cloud-sync while its
-- download is queued or under way (book.downloading), else the cloud.
function M.cloudGlyph(book)
    local CP = require("lib/bookshelf_cover_progress")
    return (type(book) == "table" and book.downloading) and CP.GLYPH_CLOUD_SYNC or CP.GLYPH_CLOUD
end

return M
