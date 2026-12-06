-- bookshelf_hero_regions.lua
-- Single source of truth for the hero card's five editable regions:
-- defaults, sparse-field resolution, persistence helpers, and the
-- canonical render order. Pure Lua, KOReader-free at load time.

local Regions = {}


-- In bookshelf's own settings (settings/bookshelf/settings.lua) since 5.3;
-- until then in KOReader's settings.reader.lua as "bookshelf_hero_regions".
Regions.SETTINGS_KEY = "hero_regions"

-- Render order from top to bottom. Renderer and chooser modal both use
-- this list. Adding a region means adding it here AND adding a default.
Regions.ORDER = { "status", "rating", "title", "author", "metadata", "description", "tags", "progress" }

Regions.DEFAULTS = {
    -- Sourced from the vendored status_line module rather than written out
    -- here, because bookends mirrors this exact region (#348) and needs the
    -- SAME defaults: bookshelf only writes the settings key once a user edits
    -- a region, so on a default install the mirror has nothing to read and
    -- must fall back to precisely what this renders. One definition, both
    -- plugins. Copied rather than aliased: this table is handed to the line
    -- editor as its `defaults`, and a shared mutable table reaching across a
    -- vendored boundary is a trap waiting to be sprung.
    status = (function()
        local out = {}
        for k, v in pairs(require("lib/status_line").DEFAULTS) do out[k] = v end
        return out
    end)(),
    title = {
        template  = "%title",
        font_face = nil,
        font_size = 26,
        bold      = true,
        uppercase = false,
        alignment = "left",
        -- Tight leading: titles are the dominant visual element, and
        -- TextBoxWidget's 0.3em default puts so much space between
        -- wrapped title lines that it exceeds the title→author gap —
        -- the reverse of what reads well. 0.05em gives the lines a
        -- small but discernible breather without breaking the
        -- title-as-unit feel.
        line_height = 0.05,
    },
    -- Metadata: an extra line between author and description. EPUB has no
    -- formal subtitle/metadata field, but the dominant use case is showing
    -- series info via a conditional template — the user can substitute
    -- their own static text or template for any other purpose. Empty
    -- template = region collapses (Tokens.isEmpty check skips paint).
    metadata = {
        template  = "[if:series]%series_name[if:series_num] / #%series_num[/if][/if]",
        font_face = nil,
        font_size = 14,
        bold      = true,
        uppercase = false,
        alignment = "right",
    },
    author = {
        template  = "%authors_short",
        font_face = nil,
        font_size = 16,
        bold      = false,
        uppercase = false,
        alignment = "left",
    },
    -- Interactive 5-star rating row. Stores the rating in DocSettings
    -- summary.rating like KOReader's Book Status dialog. Tap a star to
    -- set; tap the current star again to clear. No template -- the
    -- entry just carries the on/off + visual settings.
    rating = {
        template  = "",       -- ignored; rating is widgets, not text
        font_size = 16,       -- maps to star icon size
        alignment = "left",
        disabled  = true,     -- off by default; user opts in
    },
    description = {
        template  = "[if:rating]%rating \xC2\xB7 [/if]%description",
        font_face = nil,
        font_size = 14,
        bold      = false,
        alignment = "left",
        -- no `uppercase` — would be hostile on a long blurb
    },
    progress = {
        template   = "%book_pct  %bar  [if:book_time_left]%book_time_left[/if]",
        font_face  = nil,
        font_size  = 14,
        bold       = true,
        uppercase  = false,
        alignment  = "left",
        bar_height = nil,         -- percentage of rendered text height; nil = 100% (match)
        bar_style  = "bordered",
    },
    -- Interactive pill strip: same author / series / collection / genre /
    -- folder pills the long-press book menu renders, but inline on the
    -- hero. Tappable -- each pill drills into the matching view. Off by
    -- default (opt-in); when enabled sits above the progress bar and
    -- eats into the description's vertical slack.
    tags = {
        template = "",     -- ignored; pills are widgets, not text
        disabled = true,   -- off by default
        -- Per-category visibility (#99). The hero tags line packs five pill
        -- categories; each can be hidden independently. All true = the
        -- pre-#99 behaviour (every category shown). The long-press book
        -- menu's pill strip ignores these -- they scope the hero only.
        show_author      = true,
        show_series      = true,
        show_collections = true,
        show_genres      = true,
        show_folder      = true,
        -- Pill base point-size. Still multiplied by the global hero font-scale
        -- knob at render time.
        font_size        = 14,
        -- Horizontal alignment of the pill block within the hero column.
        alignment        = "left",
        -- How many rows of pills to show before the overflow folds into the
        -- tappable "+N" button. 1..5; 2 keeps the pre-setting behaviour.
        max_rows         = 2,
    },
}

-- Labels for the chooser modal. English-only here; settings.lua wraps in _().
Regions.LABELS = {
    status      = "Status line",
    title       = "Title",
    author      = "Author",
    rating      = "Rating (interactive)",
    metadata    = "Metadata",
    description = "Description",
    tags        = "Tags (interactive)",
    progress    = "Progress",
}

local function isRegionKey(key)
    for _i, k in ipairs(Regions.ORDER) do
        if k == key then return true end
    end
    return false
end

local function shallowCopy(t)
    if type(t) ~= "table" then return nil end
    local out = {}
    for k, v in pairs(t) do out[k] = v end
    return out
end

local function resolveOne(key, raw)
    local default = Regions.DEFAULTS[key]
    local out = shallowCopy(default) or {}
    if type(raw) == "table" then
        for k, v in pairs(raw) do
            local vt = type(v)
            if vt == "string" or vt == "number" or vt == "boolean" then
                out[k] = v
            end
        end
        -- Reject malformed template (must be a string).
        if type(raw.template) ~= "string" then
            out.template = default.template
        end
    end
    return out
end

-- Read raw stored table (no resolution). Helper for snapshot/restore.
local function readRaw()
    return require("lib/bookshelf_settings_store").read(Regions.SETTINGS_KEY) or {}
end

-- read() — returns a fully-resolved table keyed by region name. Always
-- has every region populated; sparse stored fields fall through to defaults.
--
-- Memoised behind a private cache invalidated by write() / restore().
-- HeroCard:_buildRightColumn calls this once per hero rebuild and the
-- result feeds six Tokens.expand calls — the resolved table doesn't
-- change between calls unless the user opens the line editor and saves
-- a region. Returns the SHARED cached table; callers must not mutate.
local _read_cache
-- The line editor's draft while it previews on a surface that rebuilds from
-- read() (see preview below): { key = region, entry = draft } or nil.
local _preview
function Regions.read()
    if _read_cache then return _read_cache end
    local raw = readRaw()
    local out = {}
    for _i, key in ipairs(Regions.ORDER) do
        out[key] = resolveOne(key, raw[key])
    end
    if _preview then out[_preview.key] = resolveOne(_preview.key, _preview.entry) end
    _read_cache = out
    return out
end

-- Drop the cache. Called from write() so the next read() reflects the
-- new state; exposed for tests / one-off cache invalidation.
function Regions.invalidateCache()
    _read_cache = nil
end

-- preview(key, entry) -- read() answers with entry for that region until
-- preview(nil); nothing is written. For the line editor's live preview where
-- the line is not swapped in place but rebuilt with the shelf: the status
-- line on the expanded shelf's strip and over the micro modules, whose height
-- is part of the layout, so a bigger font has to move what is under it.
-- write() and restore() end it, so a saved or restored region never keeps
-- answering with a stale draft.
function Regions.preview(key, entry)
    if key ~= nil and not isRegionKey(key) then return end
    _preview = key ~= nil and { key = key, entry = entry } or nil
    _read_cache = nil
end

-- resolve(key, raw_entry) — exposed for tests / one-off use; same logic
-- as the per-region pass inside read().
function Regions.resolve(key, raw)
    if not isRegionKey(key) then return nil end
    return resolveOne(key, raw)
end

-- write(key, entry) — persist one region. Pass entry=nil to clear back
-- to defaults (the entry is removed from storage entirely).
function Regions.write(key, entry)
    if not isRegionKey(key) then return end
    if _preview and _preview.key == key then _preview = nil end
    local stored = readRaw()
    stored[key] = entry
    require("lib/bookshelf_settings_store").save(Regions.SETTINGS_KEY, stored)   -- flushes
    Regions.invalidateCache()
end

-- The fresh-install / "Reset book detail area to defaults" hero layout. This
-- is the maintainer's tuned configuration copied verbatim from the reference
-- device, with one portability fix: bundled-font faces are stored as bare
-- filenames ("Inter-ExtraBold.ttf", "Caveat-Regular.ttf") which resolve via
-- the scanned font dir on any device (the reference device had stored the
-- title as an absolute /mnt/us/fonts path). Regions not listed here (e.g.
-- "rating") fall through to Regions.DEFAULTS.
Regions.FRESH_INSTALL = {
    status = {
        -- The disk figure gets the same drive glyph the other readings have,
        -- so the row reads as icon-and-value throughout instead of one bare
        -- number among four labelled ones. U+F0A0, the glyph Regions.DEFAULTS
        -- already uses for it; Private Use Area, which the bundled symbols
        -- face covers.
        template  = "%time_12h %spacer  \xEF\x82\xA0 %disk[if:batt]  %batt_icon%batt[/if][if:light]  %light_icon%light_pct[/if]  %wifi_icon",
        font_size = 14, bold = true, uppercase = false, alignment = "right",
    },
    title = {
        template    = "%title",
        font_face   = "Inter-ExtraBold.ttf", font_size = 32, bold = false,
        uppercase   = false, alignment = "left", line_height = 0.05,
    },
    author = {
        template  = "%authors_short",
        font_face = "Caveat-Regular.ttf", font_size = 26, bold = false,
        uppercase = false, alignment = "left",
    },
    -- OFF. The series it prints is already a pill in the tags line below, so
    -- on this layout it was the same fact twice. The template stays, waiting
    -- in the editor for anyone who enables the line.
    metadata = {
        disabled  = true,
        template  = "[if:series]%series_name[if:series_num] / #%series_num[/if][/if]",
        font_size = 14, bold = true, uppercase = false, alignment = "right",
    },
    description = {
        template  = "[if:rating]%rating \xC2\xB7 [/if]%description",
        font_size = 16, bold = false, alignment = "left",
    },
    -- Series and genre only, one row. Author already has its own line
    -- directly above; collections and folder say where the file lives rather
    -- than what the book is. One row because the panel is a summary -- a
    -- second row costs the description a line to show what the "+N" button
    -- already reaches.
    tags = {
        disabled         = false,
        show_author      = false,
        show_series      = true,
        show_collections = false,
        show_genres      = true,
        show_folder      = false,
        max_rows         = 1,
    },
    progress = {
        template   = "%book_pct  %bar  [if:book_time_left]%book_time_left[/if]",
        font_size  = 14, bold = true, uppercase = false, alignment = "left",
        bar_style  = "rounded",
    },
}

-- Re-seed the hero/detail area to the fresh-install look (the FRESH_INSTALL
-- layout above). Writes the whole region set in one flush. Used by the
-- first-run seed and by "Reset book detail area to defaults".
function Regions.applyFreshInstallDefaults()
    local stored = {}
    for _, key in ipairs(Regions.ORDER) do
        local cfg = Regions.FRESH_INSTALL[key]
        if cfg then
            local entry = {}
            for k, v in pairs(cfg) do entry[k] = v end   -- copy, don't alias the template table
            stored[key] = entry
        end
    end
    require("lib/bookshelf_settings_store").save(Regions.SETTINGS_KEY, stored)   -- flushes
    Regions.invalidateCache()
end

-- snapshot(key) — deep-copy the *raw* stored entry for a region (or nil
-- if there is none). Cheap because the schema is one level deep.
function Regions.snapshot(key)
    if not isRegionKey(key) then return nil end
    local raw = readRaw()
    return shallowCopy(raw[key])
end

-- restore(key, snap) — opposite of snapshot. Pass the table returned by
-- snapshot; nil clears the entry. Used by the line editor's Cancel path.
function Regions.restore(key, snap)
    Regions.write(key, snap)
end

-- Which books show the reader's own stars in the Rating row (issue 484), the
-- row's `show` field. In menu order; "all" is the default and stores nothing.
--   all             every book, rated or not (five empty stars to tap)
--   rated_finished  books with a rating, and finished books waiting for one
--   rated           books with a rating only (rate from the book menu)
Regions.RATING_SHOW = { "all", "rated_finished", "rated" }

-- ratingShown(mode, book) -> does this book show the reader's own stars?
function Regions.ratingShown(mode, book)
    if mode ~= "rated_finished" and mode ~= "rated" then return true end
    if type(book) ~= "table" then return false end
    if (tonumber(book.rating) or 0) > 0 then return true end
    if mode == "rated" then return false end
    -- The repository names it "finished"; KOReader's own word is "complete".
    return book.status == "finished" or book.status == "complete"
end

return Regions
