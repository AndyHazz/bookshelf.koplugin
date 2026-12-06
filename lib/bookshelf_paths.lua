-- lib/bookshelf_paths.lua
-- Where bookshelf keeps its files, in two folders (maintainer: "back up that
-- folder to back up bookshelf"):
--
--   settings/bookshelf/  the reader's own: preferences, micro-module data,
--                        Hardcover links and cache, page counts; and their
--                        content folders (wallpapers, ornaments, quotes,
--                        micro-modules). This is the folder to back up.
--   cache/bookshelf/     what rebuilds itself: cover caches, the OPDS feed
--                        cache, updater downloads, cached release notes.
--
-- Not ours, and left where they are: KOReader's own files (history,
-- collections, book sidecars, settings.reader.lua), other plugins' settings,
-- and the fonts KOReader needs in its fonts folder. The three status-line
-- settings that were in settings.reader.lua are now in our settings file
-- (lib/bookshelf_settings_store moves them).
--
-- The folders are made on first use; lib/bookshelf_storage_move brings files
-- over from the old flat layout.
local M = {}

local function ds() return require("datastorage") end

function M.settingsDir() return ds():getSettingsDir() .. "/bookshelf" end
function M.cacheDir() return ds():getDataDir() .. "/cache/bookshelf" end

local _made = {}
local function ensure(dir)
    if _made[dir] then return end
    local ok, fs = pcall(require, "lib/bookshelf_fs")
    if ok and fs and fs.ensureDir and fs.ensureDir(dir) then _made[dir] = true end
end

-- settingsFile(name) / cacheFile(name) -> the path of `name` in that folder,
-- which is made if it is not there yet.
function M.settingsFile(name)
    local d = M.settingsDir(); ensure(d)
    return d .. "/" .. name
end
function M.cacheFile(name)
    local d = M.cacheDir(); ensure(d)
    return d .. "/" .. name
end

-- hideFromGallery() -- on Android, a .nomedia in each of the two folders, so
-- the gallery and every app's photo picker leave out the images kept there
-- (covers, MangaDex pages, pack art). Both folders sit in shared storage, and
-- the MangaDex cover cache, a folder per title named by its id, filled the
-- picker on the maintainer's phone. Android hides a folder that holds a
-- .nomedia and everything under it, so one in each covers every subfolder
-- (the plugin's own pictures have one shipped in assets/). Only these two:
-- never KOReader's folders above them, nor the reader's books or MangaDex
-- downloads, where they may keep pictures they do want to see. One already
-- there is left alone. Android does not rescan for KOReader's own writes
-- (it has all-files access), so images it listed before go at its next full
-- scan: a restart, or its nightly upkeep while charging.
--
-- Once a session: KOReader starts the plugin afresh for every book opened
-- and closed.
local _hidden = false
function M.hideFromGallery()
    if _hidden then return end
    _hidden = true
    local ok_d, Device = pcall(require, "device")
    if not (ok_d and Device and Device.isAndroid and Device:isAndroid()) then return end
    for _i, dir in ipairs({ M.cacheDir(), M.settingsDir() }) do
        ensure(dir)
        local path = dir .. "/.nomedia"
        local have = io.open(path, "r")
        if have then
            have:close()
        else
            local f, err = io.open(path, "w")
            if f then
                f:close()
            else
                -- Said, so a phone where it did not take leaves a trace.
                local ok_l, logger = pcall(require, "logger")
                if ok_l and logger then
                    logger.warn("[bookshelf] could not hide from the gallery:", path, tostring(err))
                end
            end
        end
    end
end

return M
