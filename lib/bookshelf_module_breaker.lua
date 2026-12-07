--[[
Open-crash breaker for the start menu.

A micro-module's render runs on every menu open. Two cheap protections:

  * guard(fn): runs the render under pcall, so a Lua error degrades to a
    fallback "(error)" row instead of taking down the whole build. It does NO
    disk writes - this is the hot path (once per module per open) and the
    earlier per-render arm/disarm of a persisted marker flushed the 100 KB+
    bookshelf.lua to e-ink storage twice per module, which dominated the menu's
    open time (~115ms floor per module on PW5). Prevention now lives in
    safeText (lib/bookshelf_text_safe), so per-module crash pinning isn't worth
    a flush per render.

  * armOpen / endOpen / openCrashed: ONE persisted "open in progress" marker.
    Armed before the menu is shown, cleared once the first paint returns. If a
    paint-pass segfault (or a render hard-crash safeText didn't prevent) kills
    the app before the clear, the marker survives on disk and the next open
    detects it and comes up in SAFE MODE (all modules suppressed) so the user
    can still get in. The marker is a 0-byte file, as the hero's is below: it
    was a key in the settings file, and arming and clearing it rewrote the
    whole file twice on every open (dump's sorted serialisation of every
    key, which on a PW5 also kept LuaJIT compiling traces for it).

The store is injected (read/delete, matching lib/bookshelf_settings_store)
for the marker an earlier version kept there, and the marker's path can be
injected, so the logic is unit-testable without KOReader.
]]

local M = {}

-- "An open is in progress and hasn't completed a paint yet." The settings
-- key an earlier version kept it in: still read once, then removed.
M.OPEN_KEY = "start_menu_open_inflight"

-- openMarkerPath() -> the marker file's path, or nil without DataStorage
-- (the standalone test runner).
local _open_marker
function M.openMarkerPath()
    if _open_marker then return _open_marker end
    local ok, DataStorage = pcall(require, "datastorage")
    if ok and DataStorage then
        _open_marker = require("lib/bookshelf_paths").cacheFile("start_menu_inflight")
    end
    return _open_marker
end

-- Run a module render under pcall. Returns (true, result) or (false, err).
-- No store access: the hot path stays off disk.
function M.guard(fn)
    local ok, res = pcall(fn)
    if not ok then return false, res end
    return true, res
end

-- Mark that an open is in progress (before the menu is shown). Durable: the
-- file survives a crash before the first paint. path: the marker's (tests);
-- by default openMarkerPath(). The old settings key goes, if it is there
-- (one settings write, once).
function M.armOpen(store, path)
    if store and store.read(M.OPEN_KEY) ~= nil then store.delete(M.OPEN_KEY) end
    M.armFile(path or M.openMarkerPath())
end

-- Clear the open marker once the first paint has succeeded. No settings write.
function M.endOpen(_store, path)
    M.endFile(path or M.openMarkerPath())
end

-- True if an open armed but never completed a paint (it crashed). Read at the
-- start of the next open, BEFORE armOpen re-arms it. The old settings key
-- counts too: a crash just before an upgrade still opens in safe mode.
function M.openCrashed(store, path)
    if M.fileCrashed(path or M.openMarkerPath()) then return true end
    return store ~= nil and store.read(M.OPEN_KEY) == true
end

--[[
Light-touch crash marker for the HOME-SCREEN hero micro-module grid.

The hero repaints on every shelf render - far more often than the start menu
opens - so a key in the 100KB+ settings store, flushed to e-ink on every save,
is too heavy here (the start menu's marker has since become a file too). The
hero marker is a 0-byte sentinel FILE: arming creates it, surviving the paint
removes it. That's a
directory-entry write, not a settings flush, and it's just as durable against a
segfault (the kernel keeps buffered writes across a process crash; only a power
cut would lose them, which this doesn't defend against).

Semantics mirror armOpen/endOpen/openCrashed: arm before the hero paints, clear
once the paint returns; if the file survives to the next launch the paint
crashed, so the home screen comes up with the cover hero (modules suppressed)
instead of locking the user out (issue #163). Path is resolved lazily and
guarded so the standalone test runner (no DataStorage) can still load this.
]]
function M.heroMarkerPath()
    local ok, DataStorage = pcall(require, "datastorage")
    if ok and DataStorage then
        return require("lib/bookshelf_paths").cacheFile("hero_inflight")
    end
    return nil
end

-- Create the sentinel (arm). No-op if the path is unavailable. Its folder is
-- made again when it has gone (the cache cleared while KOReader runs): the
-- paths module makes a folder only on its first use, so without this every
-- arm after the clear failed quietly and the crash net was off until restart.
function M.armFile(path)
    if not path then return end
    local f = io.open(path, "w")
    if not f then
        local dir = path:match("^(.*)/[^/]+$")
        local ok, fs = pcall(require, "lib/bookshelf_fs")
        if dir and ok and fs and fs.ensureDir and fs.ensureDir(dir) then
            f = io.open(path, "w")
        end
    end
    if f then f:close() end
end

-- Remove the sentinel - the paint survived (or we're recovering from a crash).
function M.endFile(path)
    if path then os.remove(path) end
end

-- True if the sentinel survived a previous arm, i.e. the paint crashed before
-- endFile ran. Uses lfs when present, else an io.open probe.
function M.fileCrashed(path)
    if not path then return false end
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok_lfs and lfs and lfs.attributes then
        return lfs.attributes(path, "mode") ~= nil
    end
    local f = io.open(path, "r")
    if f then f:close(); return true end
    return false
end

return M
