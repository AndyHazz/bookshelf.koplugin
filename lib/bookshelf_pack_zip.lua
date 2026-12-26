-- Checks the entry list of an uploaded shop zip before anything is written to
-- disk, and reads image sizes from file headers. Pure Lua, no KOReader
-- dependencies, so the rules can be tested exhaustively.
--
-- The gate is strict on anything that could escape the destination folder or
-- exhaust the device (odd paths, links, devices, huge or numerous files) and
-- lenient on files it simply will not install (they are counted and skipped).

local PackZip = {}

PackZip.LIMITS = {
    entries = 2000,
    total   = 400 * 1024 * 1024,
    file    = 40 * 1024 * 1024,
    path    = 255,
    depth   = 3,
    image   = 4096,
}

-- Seam for tests: the theme pack module, loaded on first use.
PackZip._tp = nil

local PACK_EXT = { png = true, jpg = true, jpeg = true, svg = true, json = true }
local SLEEP_EXT = { png = true, jpg = true, jpeg = true }
-- Readme files loose at the top of a zip (the shop puts Instructions.txt
-- there), or a top folder holding only readmes (a bundle's "Pack
-- instructions"): never a pack, so they are left out of the skipped list.
local README_EXT = { txt = true, md = true, pdf = true, html = true, htm = true, rtf = true }
local FALLBACK_RESERVED = { mine = true, plain = true, none = true, own = true }

-- The reader's own file in the packs folder (Ornaments.JSON_NAME): a pack
-- folder of that name would stand where it is read and written.
local READER_FILE = "ornaments.json"

local function isReserved(name)
    if name:lower() == READER_FILE then return true end
    local tp = PackZip._tp
    if not tp then
        local ok, mod = pcall(require, "lib/bookshelf_theme_pack")
        if ok and type(mod) == "table" and mod.isReserved then tp = mod end
    end
    if tp then return tp.isReserved(name) == true end
    return FALLBACK_RESERVED[name:lower()] == true
end

-- One path component: safe to use as a file or folder name on any platform.
-- safeName(s) -> true | false, kind. kind "storage": a character the FAT
-- storage of most e-readers refuses (named apart, so the reader is told why).
function PackZip.safeName(s)
    if type(s) ~= "string" or s == "" or #s > PackZip.LIMITS.path then return false end
    if s == "." or s == ".." then return false end
    if s:sub(1, 1) == "." then return false end
    if s:find("[/\\%c]") then return false end
    if s:find('[:*?"<>|]') then return false, "storage" end
    -- vfat strips trailing dots and spaces, so "A." would land on "A".
    if s:find("[. ]$") then return false end
    return true
end

local function ext(name)
    local e = name:match("%.([^.]+)$")
    return e and e:lower() or nil
end

local function validSize(n)
    return type(n) == "number" and n == n and n >= 0 and n < math.huge
end

-- check(entries) -> plan | nil, reason
function PackZip.check(entries)
    local L = PackZip.LIMITS
    if type(entries) ~= "table" then return nil, "No file list" end
    if #entries > L.entries then
        return nil, "Too many files in the zip (limit " .. L.entries .. ")"
    end

    local seen, total = {}, 0
    local items = {}
    local files, dirs = {}, {}
    local plan = { packs = {}, pack_names = {}, sleep = {}, skipped = {}, skipped_files = 0 }
    for _, e in ipairs(entries) do
        local path = e and e.path
        if type(path) ~= "string" or path == "" then
            return nil, "A file in the zip has no name"
        end
        local shown = path
        -- macOS re-zips add a __MACOSX folder of "._" shadow files. It is
        -- never extracted, so it is skipped before the path rules apply.
        local mac = path:match("^([^/]*)/")
        if mac and mac:lower() == "__macosx" then
            plan.skipped[mac] = "macOS metadata"
            goto continue
        end
        -- A link of either kind refuses, whatever type its entry claims.
        if (e.mode ~= "file" and e.mode ~= "directory") or e.link then
            return nil, "Not a plain file or folder: " .. shown
        end
        local clean = path
        if e.mode == "directory" then clean = clean:gsub("/$", "") end
        local parts = {}
        for comp in (clean .. "/"):gmatch("([^/]*)/") do parts[#parts + 1] = comp end
        -- Hidden files (.DS_Store, .git ...) are skipped like __MACOSX and
        -- never extracted: under a folder they count as skipped files, at the
        -- top they are a skipped item (so a dot folder is never a pack).
        -- "." and ".." are not hidden names; they still refuse the zip below.
        local hidden = false
        for _, comp in ipairs(parts) do
            if comp == "." or comp == ".." then hidden = false; break end
            if comp:sub(1, 1) == "." then hidden = true end
        end
        if hidden then
            if parts[1]:sub(1, 1) == "." then
                plan.skipped[parts[1]] = "Hidden file"
            elseif e.mode == "file" then
                plan.skipped_files = plan.skipped_files + 1
            end
            goto continue
        end
        if #clean > L.path then return nil, "Path too long: " .. shown end
        for _, comp in ipairs(parts) do
            local ok, kind = PackZip.safeName(comp)
            if not ok then
                if kind == "storage" then
                    return nil, "Name not allowed on e-reader storage: " .. shown
                end
                return nil, "Unsafe path: " .. shown
            end
        end
        local key = clean:lower()
        if seen[key] then return nil, "Duplicate path: " .. shown end
        seen[key] = true
        -- Every ancestor is a folder; a file may not share its key.
        for i = 1, #parts - 1 do
            dirs[table.concat(parts, "/", 1, i):lower()] = true
        end
        if e.mode == "directory" then dirs[key] = true else files[key] = true end

        local size = 0
        if e.mode == "file" then
            if not validSize(e.size) then return nil, "Bad size for: " .. shown end
            if e.size > L.file then return nil, "File too big: " .. shown end
            total = total + e.size
            if total > L.total then return nil, "Zip unpacks to too much data" end
            size = e.size
        end
        items[#items + 1] = { path = clean, parts = parts, mode = e.mode, size = size }
        ::continue::
    end
    for key in pairs(files) do
        if dirs[key] then return nil, "A file and a folder share a name: " .. key end
    end

    -- Group by top-level folder; find which have theme/.
    local tops, order = {}, {}
    local topkeys = {}
    for _, it in ipairs(items) do
        local top = it.parts[1]
        if #it.parts == 1 and it.mode == "file" then
            if not README_EXT[ext(top) or ""] then plan.skipped[top] = "Not in a folder" end
        else
            local tk = top:lower()
            if topkeys[tk] and topkeys[tk] ~= top then
                return nil, "Two folders differ only by case: " .. top
            end
            topkeys[tk] = top
            if not tops[top] then
                tops[top] = { has_theme = false, items = {} }
                order[#order + 1] = top
            end
            local g = tops[top]
            g.items[#g.items + 1] = it
            if it.parts[2] == "theme" and (#it.parts > 2 or it.mode == "directory") then
                g.has_theme = true
            end
        end
    end

    for _, top in ipairs(order) do
        local g = tops[top]
        local low = top:lower()
        if low == "screensaver" or low == "screensavers" then
            for _, it in ipairs(g.items) do
                if it.mode == "file" and #it.parts == 2 and SLEEP_EXT[ext(it.parts[2]) or ""] then
                    plan.sleep[#plan.sleep + 1] = { path = it.path, name = it.parts[2], size = it.size }
                end
            end
        elseif g.has_theme then
            if isReserved(top) then
                return nil, "Reserved pack name: " .. top
            end
            local files = {}
            for _, it in ipairs(g.items) do
                if it.mode == "file" then
                    if PACK_EXT[ext(it.parts[#it.parts]) or ""] then
                        local depth = #it.parts - 2
                        if depth > L.depth then
                            return nil, "Folders nested too deeply: " .. it.path
                        end
                        files[#files + 1] = {
                            path = it.path,
                            rel = table.concat(it.parts, "/", 2),
                            size = it.size,
                        }
                    else
                        plan.skipped_files = plan.skipped_files + 1
                    end
                end
            end
            plan.packs[top] = files
            plan.pack_names[#plan.pack_names + 1] = top
        else
            -- A bundle's "Pack instructions" folder: only readmes, never a pack.
            local files, readmes = 0, 0
            for _, it in ipairs(g.items) do
                if it.mode == "file" then
                    files = files + 1
                    if README_EXT[ext(it.parts[#it.parts]) or ""] then readmes = readmes + 1 end
                end
            end
            if files == 0 or readmes < files then plan.skipped[top] = "No theme folder" end
        end
    end
    table.sort(plan.pack_names)
    return plan
end

local function be16(s, i) return s:byte(i) * 256 + s:byte(i + 1) end
local function be32(s, i)
    return ((s:byte(i) * 256 + s:byte(i + 1)) * 256 + s:byte(i + 2)) * 256 + s:byte(i + 3)
end

-- imageSize(head) -> w, h | nil. PNG IHDR or JPEG SOF0/SOF2 (also the other
-- baseline/progressive SOF markers) from the first bytes of a file.
function PackZip.imageSize(head)
    if type(head) ~= "string" then return nil end
    if head:sub(1, 8) == "\137PNG\r\n\26\n" then
        if #head >= 24 and head:sub(13, 16) == "IHDR" then
            return be32(head, 17), be32(head, 21)
        end
        return nil
    end
    if head:sub(1, 2) == "\255\216" then
        -- Walked strictly: anything a decoder might read differently from
        -- this walk is unreadable, so a decoy size cannot hide a real one.
        local i, n = 3, #head
        while i + 1 <= n do
            if head:byte(i) ~= 0xFF then return nil end
            local m = head:byte(i + 1)
            if m == 0xFF then
                i = i + 1
            elseif m == 0x01 or (m >= 0xD0 and m <= 0xD7) then
                i = i + 2
            elseif m == 0x00 or (m >= 0x02 and m <= 0xBF) or m == 0xD8 or m == 0xDA or m == 0xD9 then
                return nil
            else
                if i + 3 > n then return nil end
                local len = be16(head, i + 2)
                if (m >= 0xC0 and m <= 0xCF) and m ~= 0xC4 and m ~= 0xC8 and m ~= 0xCC then
                    if i + 8 > n then return nil end
                    return be16(head, i + 7), be16(head, i + 5)
                end
                if len < 2 then return nil end
                i = i + 2 + len
            end
        end
    end
    return nil
end

-- Seams for tests. All default to the real KOReader pieces, loaded on first use.
PackZip._open = nil        -- path -> reader {iterate, seek, read, close, err} (ZipReader below)
PackZip._fs = nil          -- lfs-like: attributes, mkdir, dir, rmdir
PackZip._io = nil          -- io-like: open
PackZip._rename = nil      -- os.rename
PackZip._remove = nil      -- os.remove
PackZip._decode = nil      -- JSON decoder
PackZip._rescan = nil      -- called once packs changed
PackZip._invalidate = nil  -- called once packs changed

local function fsys() return PackZip._fs or require("libs/libkoreader-lfs") end
local function iolib() return PackZip._io or io end
local function rename(a, b) return (PackZip._rename or os.rename)(a, b) end
local function removeFile(p) return (PackZip._remove or os.remove)(p) end

-- ZipReader: libarchive through its FFI, zip format only, reading entry data
-- in bounded chunks into one reusable buffer. KOReader's ffi/archiver is not
-- used: it opens every format and filter, its extractToPath hands the
-- entry's own metadata (type, links) to a disk writer, and extractToMemory
-- mallocs a buffer the size of the file. Here nothing from the archive but
-- bytes reaches the disk, into files this module opens at names it checked.
--   ZipReader.open(path) -> reader | nil
--   reader:iterate() -> iterator of { path, mode, size, link } from the
--       start; size is nil when the entry sets none; link is true for a
--       hard or symbolic link. reader.err is set when a header fails.
--   reader:seek(path) -> true once positioned at that entry's data
--   reader:read(max) -> a string of at most max bytes, "" at the entry's
--       end, or nil on a read error
--   reader:close()
PackZip.CHUNK = 64 * 1024

PackZip._lib = nil         -- seam for tests: () -> library, ffi

local la, la_ffi
local function libarchive()
    if PackZip._lib then return PackZip._lib() end
    if la then return la, la_ffi end
    local ffi = require("ffi")
    require("ffi/loadlib")
    require("ffi/libarchive_h")
    -- Not in KOReader's header; declared one by one, each only if missing.
    for _, decl in ipairs({
        "int archive_read_support_format_zip(struct archive *);",
        "const char *archive_entry_hardlink(struct archive_entry *);",
        "const char *archive_entry_symlink(struct archive_entry *);",
        "int archive_entry_size_is_set(struct archive_entry *);",
    }) do
        pcall(ffi.cdef, decl)
    end
    la, la_ffi = ffi.loadlib("archive", "13"), ffi
    return la, la_ffi
end

-- optional(lib, name) -> the function, or nil when this KOReader has none.
-- Its Android build links every library into one that offers only what is in
-- KOReader's own headers, so the four declared above are not there, and only
-- asking for one raises (issue 661).
local function optional(lib, name)
    local ok, fn = pcall(function() return lib[name] end)
    return ok and fn or nil
end

local ENTRY_MODE = { [32768] = "file", [16384] = "directory", [40960] = "link" }

local ZipReader = {}
ZipReader.__index = ZipReader

function ZipReader.open(path)
    local self = setmetatable({ path = path }, ZipReader)
    if not self:_reopen() then return nil end
    return self
end

function ZipReader:_reopen()
    local lib, ffi = libarchive()
    self:_closeArchive()
    local a = lib.archive_read_new()
    if a == nil then return false end
    a = ffi.gc(a, lib.archive_free)
    -- Without the zip-only call, every format is on: the caller has seen the
    -- file start as a zip, and what is in it is checked the same either way.
    local zip_only = optional(lib, "archive_read_support_format_zip")
    if zip_only then zip_only(a) else lib.archive_read_support_format_all(a) end
    if lib.archive_read_open_filename(a, self.path, PackZip.CHUNK) ~= lib.ARCHIVE_OK then
        self.err = "Could not open"
        return false
    end
    self.a = a
    self.entry = self.entry or ffi.gc(lib.archive_entry_new(), lib.archive_entry_free)
    self.buf = self.buf or ffi.new("uint8_t[?]", PackZip.CHUNK)
    self.cur, self.at_end = nil, false
    return true
end

-- Freed at once, not left to the finaliser.
function ZipReader:_closeArchive()
    if self.a then
        local lib, ffi = libarchive()
        local a = self.a
        self.a = nil
        lib.archive_read_close(a)
        ffi.gc(a, nil)
        lib.archive_free(a)
    end
end

-- The next header, as a plain table, or nil at the end (err set on failure).
function ZipReader:_next()
    local lib, ffi = libarchive()
    if not self.a then return nil end
    local rc = lib.archive_read_next_header2(self.a, self.entry)
    if rc ~= lib.ARCHIVE_OK then
        if rc ~= lib.ARCHIVE_EOF then self.err = "Could not read a header" end
        self.cur, self.at_end = nil, true
        return nil
    end
    local e = self.entry
    local p = lib.archive_entry_pathname(e)
    -- Not on Android: a symbolic link still shows as one by its file type.
    local hardlink, symlink = optional(lib, "archive_entry_hardlink"), optional(lib, "archive_entry_symlink")
    local size_is_set = optional(lib, "archive_entry_size_is_set")
    local hard, sym = hardlink and hardlink(e), symlink and symlink(e)
    local info = {
        path = p ~= nil and ffi.string(p) or nil,
        mode = ENTRY_MODE[tonumber(lib.archive_entry_filetype(e))] or "other",
        size = (not size_is_set or size_is_set(e) ~= 0) and tonumber(lib.archive_entry_size(e)) or nil,
        link = ((hardlink and hard ~= nil) or (symlink and sym ~= nil)) or nil,
    }
    self.cur = info.path
    return info
end

function ZipReader:iterate()
    self.err = nil
    if not self:_reopen() then return function() return nil end end
    return function() return self:_next() end
end

function ZipReader:_scan(path)
    while true do
        local e = self:_next()
        if not e then return false end
        if e.path == path then
            self.started = false
            return true
        end
    end
end

function ZipReader:seek(path)
    if self.cur == path and not self.started then return true end
    -- At the end (the listing just ran), straight from the start. Otherwise
    -- forward first (jobs come in archive order), then once from the start.
    if not self.at_end and self:_scan(path) then return true end
    if not self:_reopen() then return false end
    return self:_scan(path)
end

function ZipReader:read(max)
    local lib, ffi = libarchive()
    if not self.a then return nil end
    self.started = true
    local n = tonumber(lib.archive_read_data(self.a, self.buf, math.min(max or PackZip.CHUNK, PackZip.CHUNK)))
    if n < 0 then
        self.err = "Could not read data"
        return nil
    end
    return ffi.string(self.buf, n)
end

function ZipReader:close()
    self:_closeArchive()
    if self.entry then
        local lib, ffi = libarchive()
        ffi.gc(self.entry, nil)
        lib.archive_entry_free(self.entry)
        self.entry = nil
    end
end

PackZip.ZipReader = ZipReader

local function defaultOpen(path) return ZipReader.open(path) end

local function isDir(p)
    return fsys().attributes(p, "mode") == "directory"
end

local function exists(p)
    return fsys().attributes(p, "mode") ~= nil
end

-- Creates p and any missing parents.
local function mkdirp(p)
    if isDir(p) then return true end
    local parent = p:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and not mkdirp(parent) then return false end
    local ok = fsys().mkdir(p)
    return ok and true or isDir(p)
end

-- Removes a file or a folder and everything in it. Links are removed, not followed.
local function removeTree(p)
    local fs = fsys()
    local attr = fs.symlinkattributes or fs.attributes
    local mode = attr(p, "mode")
    if mode == nil then return end
    if mode == "directory" then
        local names = {}
        for n in fs.dir(p) do
            if n ~= "." and n ~= ".." then names[#names + 1] = n end
        end
        for _, n in ipairs(names) do removeTree(p .. "/" .. n) end
        fs.rmdir(p)
    else
        removeFile(p)
    end
end

local function readHeadOf(path)
    local f = iolib().open(path, "rb")
    if not f then return nil end
    local d = f:read(4)
    f:close()
    return d
end

-- The decoder, or nil when none can be loaded.
local function getDecode()
    if PackZip._decode then return PackZip._decode end
    local ok, rj = pcall(require, "rapidjson")
    return ok and rj and rj.decode or nil
end

-- Fails closed: a png or jpeg must have a readable size within the limit.
-- SVG is not size-checked. Returns nil or a reason.
local function checkImage(data, rel)
    local e = ext(rel)
    if e ~= "png" and e ~= "jpg" and e ~= "jpeg" then return nil end
    local w, h = PackZip.imageSize(data)
    if not w or w < 1 or h < 1 then return "Image size unreadable: " .. rel end
    local limit = PackZip.LIMITS.image
    if w > limit or h > limit then return "Image too large: " .. rel end
    return nil
end

local function readAll(path)
    local fh = iolib().open(path, "rb")
    if not fh then return nil end
    local data = fh:read("*a")
    fh:close()
    return data
end

-- Reads back a staged pack and checks what a sloppy zip could break: a theme
-- folder, JSON that parses, images within the size limit. Returns nil or a
-- reason. after_read(bytes) runs after each file read and returns true to
-- stop (a cancel): verifyPack then returns false.
local function verifyPack(staged, files, after_read)
    if not isDir(staged .. "/theme") then return "No theme folder" end
    local decode = getDecode()
    for _, f in ipairs(files) do
        local e = ext(f.rel)
        local full = staged .. "/" .. f.rel
        local why, n
        if e == "json" then
            if not decode then return "No JSON decoder available" end
            local data = readAll(full)
            if not data then return "Could not read " .. f.rel end
            n = #data
            local ok, doc = pcall(decode, data)
            if not ok or type(doc) ~= "table" then why = "Bad JSON: " .. f.rel end
        elseif e == "png" or e == "jpg" or e == "jpeg" then
            local data = readAll(full)
            if not data then return "Could not read " .. f.rel end
            n = #data
            why = checkImage(data, f.rel)
        end
        if why then return why end
        if n and after_read and after_read(n) then return false end
    end
    return nil
end

-- Moves src to dest. An existing dest is moved to a backup first and put back
-- if the move fails. The backup is base, or base.1, base.2 ... (first free), so
-- a copy kept by an earlier failure never blocks this swap.
-- Returns ok, replaced, backup, kept, reason. kept: the old copy could not be
-- put back and stays at backup. A folder only ever replaces a folder, and a
-- file a file: anything else in the way is not an older copy, and stays.
local function swapIn(src, dest, base)
    local had = exists(dest)
    if had and isDir(dest) ~= isDir(src) then
        return false, false, nil, false, "Something else has that name"
    end
    local backup = base
    if had then
        if not mkdirp(base:match("^(.*)/[^/]+$")) then return false, true, nil, false, "Could not make a backup folder" end
        local n = 0
        while exists(backup) do
            n = n + 1
            if n > 100 then
                return false, true, nil, false,
                    "Too many old copies kept in " .. base:match("^(.*)/[^/]+$")
            end
            backup = base .. "." .. n
        end
        if not rename(dest, backup) then return false, true, nil, false, "Could not move the old copy aside" end
    end
    if not rename(src, dest) then
        if had and not rename(backup, dest) then return false, true, backup, true end
        return false
    end
    if had then removeTree(backup) end
    return true, had, backup
end

-- Files are read in CHUNK-sized pieces through one reusable buffer and
-- written by this module. KOReader's extractToMemory mallocs a buffer the
-- size of each file, freed only when its cdata is collected, which LuaJIT's
-- GC does not count; keeping that in check took forced full collections,
-- about 540 ms each on a PW5 with a 48 MB heap (a 155 MB bundle spent most
-- of two minutes in them). The chunks and the verify reads are Lua strings,
-- which the GC paces itself, so no collection is forced.
-- A file stops being written the moment it passes its declared size (or
-- the whole passes LIMITS.total): a lying entry can't fill the disk.
-- STEP_BYTES: a file bigger than this yields between chunks too.
PackZip.STEP_BYTES = 1024 * 1024
PackZip.LIST_BATCH = 25       -- entries listed per step at most
PackZip.LIST_BUDGET = 0.05    -- seconds of listing per step at most
PackZip._clock = nil          -- seam for tests: a clock in seconds

local function clock()
    if not PackZip._clock then
        local ok, socket = pcall(require, "socket")
        PackZip._clock = (ok and type(socket) == "table" and socket.gettime) or os.clock
    end
    return PackZip._clock()
end

-- The install itself, run inside a coroutine by installSteps. pause() yields
-- one unit of work and returns true once the job is cancelled; every pause
-- comes between whole steps, so a cancel never interrupts a swap. ctx holds
-- what the job must undo if the body fails: the reader and clearWork.
local function installBody(zip_path, opts, job, ctx, pause)
    local packs_dir, sleep_dir, work = opts.packs_dir, opts.sleep_dir, opts.work_dir
    local head = readHeadOf(zip_path)
    if head ~= "PK\3\4" then return nil, "Not a zip file" end
    local reader = (PackZip._open or defaultOpen)(zip_path)
    if not reader then return nil, "Could not open the zip" end
    ctx.reader = reader
    local function closeReader()
        if ctx.reader then ctx.reader = nil; reader:close() end
    end
    job.phase = "list"

    -- The listing, in batches: libarchive reads a block at every entry's
    -- local header (64 KB each; 21 MB for a 415-entry bundle, about 3 s on a
    -- PW5), so it yields every LIST_BATCH entries or LIST_BUDGET seconds.
    -- One reader, one pass: what check() sees is exactly what was listed.
    local entries, order = {}, {}
    job.listed = 0
    local next_entry = reader:iterate()
    local batch_n, batch_t = 0, clock()
    while true do
        local e = next_entry()
        if not e then break end
        if #entries >= PackZip.LIMITS.entries then
            closeReader()
            return nil, "Too many files in the zip (limit " .. PackZip.LIMITS.entries .. ")"
        end
        entries[#entries + 1] = { path = e.path, mode = e.mode, size = e.size and tonumber(e.size), link = e.link }
        if e.mode == "file" then order[e.path] = #entries end
        job.listed = #entries
        batch_n = batch_n + 1
        if batch_n >= PackZip.LIST_BATCH or clock() - batch_t >= PackZip.LIST_BUDGET then
            batch_n = 0
            if pause() then
                closeReader()
                return nil, "Cancelled"
            end
            batch_t = clock()
        end
    end
    -- A corrupt header ends the listing early and looks like the end of the zip.
    if reader.err then
        closeReader()
        return nil, "Could not read the zip"
    end
    if pause() then
        closeReader()
        return nil, "Cancelled"
    end
    local plan, reason = PackZip.check(entries)
    if not plan then
        closeReader()
        return nil, reason
    end

    local result = {
        installed = {}, replaced = {}, bad = {}, sleep = {}, sleep_bad = {},
        skipped = plan.skipped, skipped_files = plan.skipped_files,
    }
    -- Only staging and sleep are cleared in bulk, never work_dir itself (the
    -- caller keeps the uploaded zip in it). Old copies under old/ and old_sleep/
    -- go one by one, right after their own swap succeeded, so a copy that could
    -- not be put back survives later installs.
    ctx.result = result
    local stage, sleep_stage = work .. "/staging", work .. "/sleep"
    local function clearWork()
        for _, d in ipairs({ "staging", "sleep" }) do
            removeTree(work .. "/" .. d)
        end
        -- The now-empty holders go too; a holder with a kept copy stays.
        for _, d in ipairs({ "old", "old_sleep" }) do
            local p = work .. "/" .. d
            if isDir(p) then
                local empty = true
                for n in fsys().dir(p) do
                    if n ~= "." and n ~= ".." then empty = false; break end
                end
                if empty then fsys().rmdir(p) end
            end
        end
    end
    ctx.clear = clearWork
    clearWork()

    local function announce()
        if ctx.announced then return end
        ctx.announced = true
        if #result.installed > 0 then
            local rescan = PackZip._rescan or function()
                require("lib/bookshelf_theme_pack").rescan()
            end
            local invalidate = PackZip._invalidate or function()
                require("lib/bookshelf_ornaments").invalidate()
            end
            pcall(rescan)
            pcall(invalidate)
        end
    end
    ctx.announce = announce
    -- A cancel: the reader closed, staging and sleep cleared. Packs already
    -- swapped in are complete and stay (and are announced); nothing is ever
    -- half swapped, since a swap runs whole between two pauses.
    local function cancelled()
        closeReader()
        clearWork()
        announce()
        return nil, "Cancelled", result
    end

    -- The plan is the allowlist: only these paths are ever extracted, and every
    -- destination is built from the checked names, never from the archive path.
    local jobs = {}
    for _, name in ipairs(plan.pack_names) do
        local files = plan.packs[name]
        if #files == 0 then
            result.bad[name] = "No usable files"
        else
            for _, f in ipairs(files) do
                jobs[#jobs + 1] = { pack = name, file = f, dest = stage .. "/" .. name .. "/" .. f.rel }
            end
        end
    end
    for _, f in ipairs(plan.sleep) do
        jobs[#jobs + 1] = { sleep = true, file = f, dest = sleep_stage .. "/" .. f.name }
    end
    -- Archive order keeps the reader moving forward.
    table.sort(jobs, function(a, b) return (order[a.file.path] or 0) < (order[b.file.path] or 0) end)
    job.total = #jobs
    -- The second phase, as a count of its own: one read back per file
    -- verified, one swap per pack, one per sleep screen.
    local units = {}
    local check_total = 0
    for _, name in ipairs(plan.pack_names) do
        local n = 1
        for _, f in ipairs(plan.packs[name]) do
            local e = ext(f.rel)
            if e == "json" or e == "png" or e == "jpg" or e == "jpeg" then n = n + 1 end
        end
        units[name] = n
        check_total = check_total + n
    end
    job.checked, job.check_total = 0, check_total + #plan.sleep
    job.phase = "extract"
    if pause() then return cancelled() end

    local sleep_ok = {}
    local written = 0
    for i, j in ipairs(jobs) do
        local f = j.file
        if j.sleep or not result.bad[j.pack] then
            local fail
            local parent = j.dest:match("^(.*)/[^/]+$")
            local out = mkdirp(parent) and iolib().open(j.dest, "wb")
            ctx.out = out or nil
            if not out then
                fail = "Could not write " .. f.path
            elseif not reader:seek(f.path) then
                fail = "Could not read " .. f.path
            else
                local got, since = 0, 0
                while true do
                    local chunk = reader:read(PackZip.CHUNK)
                    if chunk == nil then fail = "Could not read " .. f.path; break end
                    if chunk == "" then break end
                    got, since = got + #chunk, since + #chunk
                    written = written + #chunk
                    if got > f.size then fail = "Size mismatch: " .. f.path; break end
                    if written > PackZip.LIMITS.total then
                        out:close(); ctx.out = nil
                        removeTree(j.dest)
                        closeReader()
                        clearWork()
                        return nil, "Zip unpacks to too much data"
                    end
                    if not out:write(chunk) then fail = "Could not write " .. f.path; break end
                    chunk = nil
                    if since >= PackZip.STEP_BYTES then
                        since = 0
                        if pause() then
                            out:close(); ctx.out = nil
                            return cancelled()
                        end
                    end
                end
                if not fail and got ~= f.size then fail = "Size mismatch: " .. f.path end
            end
            if out then out:close() end
            ctx.out = nil
            if fail then
                if j.sleep then
                    removeTree(j.dest)
                else
                    result.bad[j.pack] = fail
                    removeTree(stage .. "/" .. j.pack)
                end
            elseif j.sleep then
                sleep_ok[#sleep_ok + 1] = f.name
            end
        end
        job.done = i
        if opts.on_progress then opts.on_progress(i, #jobs) end
        if pause() then return cancelled() end
    end
    closeReader()

    -- Verify, then swap each good pack in.
    job.phase = "check"
    local done_units = 0
    for _, name in ipairs(plan.pack_names) do
        local staged = stage .. "/" .. name
        if not result.bad[name] then
            local why = verifyPack(staged, plan.packs[name], function()
                job.checked = job.checked + 1
                return pause()
            end)
            if why == false then return cancelled() end
            if why then
                result.bad[name] = why
                removeTree(staged)
            end
        end
        if not result.bad[name] then
            if not mkdirp(packs_dir) then
                result.bad[name] = "Could not write the packs folder"
            else
                local backup = work .. "/old/" .. name
                local ok, had, used, kept, why = swapIn(staged, packs_dir .. "/" .. name, backup)
                if kept then
                    result.bad[name] = "Could not move the pack into place; the previous copy is kept at " .. used
                elseif why then
                    result.bad[name] = why
                elseif not ok then
                    result.bad[name] = "Could not move the pack into place"
                else
                    result.installed[#result.installed + 1] = name
                    if had then result.replaced[#result.replaced + 1] = name end
                end
            end
        end
        -- A pack left out early, or stopped by a bad file, still counts whole.
        done_units = done_units + units[name]
        job.checked = done_units
        if pause() then return cancelled() end
    end

    if #sleep_ok > 0 and mkdirp(sleep_dir) then
        for _, name in ipairs(sleep_ok) do
            local staged = sleep_stage .. "/" .. name
            local data = readAll(staged)
            local why
            if data then why = checkImage(data, name) else why = "Could not read " .. name end
            data = nil
            if why then
                result.sleep_bad[name] = why
            else
                local backup = work .. "/old_sleep/" .. name
                local ok, _, used, kept, why2 = swapIn(staged, sleep_dir .. "/" .. name, backup)
                if kept then
                    result.sleep_bad[name] = "Could not move into place; the previous copy is kept at " .. used
                elseif why2 then
                    result.sleep_bad[name] = why2
                elseif not ok then
                    result.sleep_bad[name] = "Could not move into place"
                else
                    result.sleep[#result.sleep + 1] = name
                end
            end
            job.checked = job.checked + 1
            if pause() then return cancelled() end
        end
    end

    clearWork()
    announce()
    return result
end

-- installSteps(zip_path, opts) -> job: the install in small steps, so the
-- caller can run it from a timer and keep the UI answering in between.
-- opts as install's.
--   job:step() -> finished, result, reason. Does one unit of work: the open
--       and the check of the entry list, then one file extracted and written,
--       one file read back to verify, one pack or sleep screen swapped in.
--       Once finished, result and reason are install's (and stay so).
--       Raises what the install raised (the reader closed, staging cleared).
--   job:cancel() -> stops at once: the reader closed, staging and sleep
--       cleared (never old/ or old_sleep/). Packs already swapped in stay.
--       Finished with nil, "Cancelled".
--   job.phase: "list" (reading the entry list, job.listed so far), "extract",
--       then "check"
--       (reading back, verifying, swapping in).
--   job.done, job.total: files extracted so far, of how many (0 until known).
--   job.checked, job.check_total: the check phase's steps done, of how many.
--   job.partial: after a raise, the result so far, its installed packs and
--       sleep screens already in place and announced (rescan, invalidate).
function PackZip.installSteps(zip_path, opts)
    local job = { done = 0, total = 0, checked = 0, check_total = 0, finished = false }
    local ctx = {}
    local cancel_flag = false
    local function pause() return coroutine.yield() or cancel_flag end
    local co = coroutine.create(function()
        return installBody(zip_path, opts, job, ctx, pause)
    end)
    local started = false
    local function finish(r, why)
        job.finished, job.result, job.reason = true, r, why
        return true, r, why
    end
    function job.step()
        if job.finished then return true, job.result, job.reason end
        if cancel_flag and not started then return finish(nil, "Cancelled") end
        started = true
        local ok, r, why = coroutine.resume(co, cancel_flag)
        if not ok then
            job.finished = true
            if ctx.out then pcall(ctx.out.close, ctx.out); ctx.out = nil end
            if ctx.reader then pcall(ctx.reader.close, ctx.reader); ctx.reader = nil end
            if ctx.clear then pcall(ctx.clear) end
            -- Packs swapped in before the failure are complete: announced
            -- and handed back, so they can be listed and applied.
            if ctx.announce then pcall(ctx.announce) end
            job.partial = ctx.result
            error(r, 0)
        end
        if coroutine.status(co) == "dead" then return finish(r, why) end
        return false
    end
    function job.cancel()
        if job.finished then return end
        cancel_flag = true
        return job.step()
    end
    return job
end

-- install(zip_path, opts) -> result | nil, reason. All of installSteps in one
-- go (tests, and any caller that can hold the UI).
-- opts: packs_dir, sleep_dir, work_dir, on_progress(done, total)
function PackZip.install(zip_path, opts)
    local job = PackZip.installSteps(zip_path, opts)
    while true do
        local finished, r, why = job.step()
        if finished then return r, why end
    end
end

return PackZip
