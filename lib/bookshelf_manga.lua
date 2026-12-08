-- lib/bookshelf_manga.lua
-- Books that read right to left (manga), drawn the way such a book is made:
-- bound on the right. On spine shelves they are paperbacks (unless the
-- series has a binding of its own), and opening one swings its cover open
-- from the right edge, the face-out pose lifts it by its left edge.
--
-- What makes a book one: its own metadata, read in the background with its
-- publication date (lib/bookshelf_published, lib/bookshelf_file_facts):
--   CBZ / CBR / CB7  ComicInfo.xml's <Manga>YesAndRightToLeft</Manga>
--   EPUB             the spine's page-progression-direction="rtl"
-- Nothing else: KOReader's per-book "invert page turns" is a reading
-- preference some readers use for any book (maintainer, 2026-11-28).
--
-- A record may also carry the answer itself: book.reads_rtl (true/false) is
-- honoured before any file is consulted. Records with no local file (remote
-- MangaDex titles, chapters and volumes) set it from the title's original
-- language; nil falls through to the file.
--
-- A book not read yet answers false and is queued; when it turns out to be
-- one, the shelf redraws (Published.on_direction).
--
-- Off under Settings > Advanced > Detect manga ("manga_detect"): then nothing is read for it
-- and every book reads left to right.

local M = {}

M.SETTING = "manga_detect"

-- No closure per call: this runs for every book a spine page lays out, and a
-- function made on each call is garbage, and a trace the JIT gives up on.
function M.enabled()
    local ok, Store = pcall(require, "lib/bookshelf_settings_store")
    if not (ok and type(Store) == "table" and Store.nilOrTrue) then return false end
    local ok_on, on = pcall(Store.nilOrTrue, M.SETTING)
    return ok_on and on or false
end

-- published(book) -> lib/bookshelf_published's rtl(book), or nil when it fails.
local function published(book)
    local ok, P = pcall(require, "lib/bookshelf_published")
    if not (ok and type(P) == "table" and P.rtl) then return nil end
    local ok_r, r = pcall(P.rtl, book)
    if ok_r then return r end
    return nil
end

-- A series box has no file of its own: it reads right to left when most of
-- the members whose direction is known do. A member not read yet counts for
-- nothing (and is queued by Published.rtl as usual), so the box is false
-- until facts arrive, then the shelf redraws (Published.on_direction).
local function boxRtl(book)
    local yes, no = 0, 0
    for _i, m in ipairs(book.books) do
        local d
        if type(m) == "table" then
            d = m.reads_rtl
            if d == nil then d = published(m) end
        end
        if d == true then yes = yes + 1 elseif d == false then no = no + 1 end
    end
    return yes > no
end

-- rtl(book) -> true when the book reads right to left.
function M.rtl(book)
    if type(book) ~= "table" or not M.enabled() then return false end
    if book.reads_rtl ~= nil then return book.reads_rtl == true end
    if book._series_box and type(book.books) == "table" then return boxRtl(book) end
    return published(book) == true
end

return M
