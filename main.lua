-- main.lua
-- Plugin entry point. Registers start_with=bookshelf, hooks close-document,
-- and takes over the home screen on launch when configured to do so.
--
-- KOReader API notes (verified against KOReader source):
--
--   * FileManagerMenu.menu_items is an *instance* attribute built lazily in
--     setUpdateItemTable(), which is called the first time the menu opens.
--     The class table itself has no menu_items — so we cannot patch it via
--     FMMenu.menu_items at init time.
--
--   * The start_with sub_item_table is constructed inside
--     FileManagerMenu:getStartWithMenuTable() and assigned to
--     self.menu_items.start_with only *after* addToMainMenu callbacks have
--     already fired (addToMainMenu runs at line ~458, start_with is set at
--     line ~491 in filemanagermenu.lua).
--
--   * Therefore we monkey-patch FileManagerMenu.getStartWithMenuTable at the
--     *class* level so that every instance builds the table with our entry
--     already included. The patch is idempotent (duplicate-guard on "bookshelf").
--
--   * onCloseDocument is dispatched via ReaderUI:handleEvent(Event:new(
--     "CloseDocument")) which propagates to all registered child widgets
--     (plugins are inserted via registerModule → table.insert(self, ...)). So
--     defining Bookshelf:onCloseDocument() is sufficient — no manual subscribe
--     needed.
--
--   * is_doc_only = false — plugin loads in both FileManager and Reader contexts,
--     which is required so the close-document hook fires inside the Reader.

-- Before the caches are read: a start that never settled (froze, crashed)
-- has them cleared now (lib/bookshelf_start_guard, issue 621).
pcall(function() require("lib/bookshelf_start_guard").arm() end)
-- Before any module of ours: they load from compiled bytecode kept on the
-- device (lib/bookshelf_bytecode), not parsed from source on every start.
-- Unless that is switched off (Performance tweaks, or by the start guard).
pcall(function()
    if require("lib/bookshelf_start_guard").bytecodeOn() then
        require("lib/bookshelf_bytecode").install()
        -- New copies wait for the shelf to be on screen (Bookshelf:init).
        require("lib/bookshelf_bytecode").hold()
    end
end)

local WidgetContainer = require("ui/widget/container/widgetcontainer")
-- First of all: a KOReader older than Bookshelf needs gets a stub plugin that
-- says so, instead of a crash somewhere in what follows.
do
    local Gate = require("lib/bookshelf_version_gate")
    if Gate.tooOld() then return Gate.stub(WidgetContainer) end
end
-- Before ANY store opens its file: bring bookshelf's files over from the old
-- flat layout into settings/bookshelf/ and cache/bookshelf/ (5.3).
require("lib/bookshelf_storage_move").run()
local BookshelfSettings = require("lib/bookshelf_settings_store")
local UIManager       = require("ui/uimanager")
pcall(function() require("lib/bookshelf_start_guard").watchQuit(UIManager) end)
local logger          = require("logger")
local _               = require("lib/bookshelf_i18n").gettext
local T               = require("ffi/util").template

-- Shared wall-clock for [bookshelf perf] timestamps (and elapsed-time
-- bookkeeping); see lib/bookshelf_gettime.lua for the fallback contract.
local _gettime = require("lib/bookshelf_gettime")

local Bookshelf = WidgetContainer:extend{
    name        = "bookshelf",
    is_doc_only = false, -- must be false: hook fires in Reader context
}

-- Canonical order of the plugin's main-menu entries. Consumed by the
-- KOMenu order hook below AND by the start menu's "Bookshelf menu"
-- action, which probes addToMainMenu and hosts these in this order.
-- Display order, banded with separators (set on the last item of each band in
-- addToMainMenu): actions (Open) | customise (Shelf size, Chips) | configure
-- (Online tools, Settings) | meta (Updates, About). The reader's own look
-- joined the customise band in 5.1: it is what a reader changes to make the
-- shelf look like theirs, and it was buried two levels down under Settings. The detail-view editor and
-- collection manager moved under Settings in 4.0, and the selection-mode
-- toggle left the menu entirely - it stays reachable from a book's Edit tab
-- ("Select"), the stack menus ("Select N") and the assignable gesture action.
local MenuIcons = require("lib/bookshelf_menu_icons")

Bookshelf.MENU_ORDER = {
    "bookshelf_toggle",
    "bookshelf_shelf_size",
    "bookshelf_shelf_tabs",
    "bookshelf_theme",
    "bookshelf_online",
    "bookshelf_settings",
    "bookshelf_updates",
    "bookshelf_about",
}

-- Color picker UI: attached lazily on first use. The palette module
-- pulls ~two dozen widget modules (InputText among them) for a dialog
-- most sessions never open; requiring it at plugin load taxed every
-- boot. attach() overwrites this stub with the real method, so the
-- lazy hop happens at most once per session.
function Bookshelf:showColorPicker(...)
    require("lib/bookshelf_color_palette").attach(Bookshelf)
    return Bookshelf.showColorPicker(self, ...)
end
-- The pair picker's, the same way: it may be a session's first picker.
function Bookshelf:showColorPairPicker(...)
    require("lib/bookshelf_color_palette").attach(Bookshelf)
    return Bookshelf.showColorPairPicker(self, ...)
end

-- Tracks the live BookshelfWidget singleton across plugin instances. Two
-- Bookshelf instances exist — one attached to FM, one to Reader — but the
-- widget itself is a single shared overlay. The tracker lets either
-- instance's onCloseWidget find and dismiss the overlay during a KOReader
-- exit, so the UIManager window stack can drain to zero.
local _live_widget = nil

-- afterFirstPaint(delay, fn): fn, delay seconds after the shelf has first
-- painted -- for startup chores that must not hold the shelf back. When
-- the shelf isn't shown this session (started into a book, say), after
-- 30 s anyway.
local function afterFirstPaint(delay, fn)
    local waited = 0
    local function poll()
        local w = _live_widget
        if (w and w._first_paint_done) or waited >= 30 then
            UIManager:scheduleIn(delay, fn)
            return
        end
        waited = waited + 0.5
        UIManager:scheduleIn(0.5, poll)
    end
    UIManager:scheduleIn(0.5, poll)
end
-- The FileManager path the overlay was sitting over when it last (re)appeared.
-- onPathChanged compares against this so the PathChanged that FileManager
-- fires during our OWN takeover (the onShow chain, same path) is ignored,
-- while a genuine navigation underneath (folder shortcut, "go to parent", a
-- "go home" gesture) -- which moves to a DIFFERENT path -- triggers a drill.
local _overlay_open_path = nil
-- Suppresses Bookshelf:onCloseDocument's nextTick(show) for the duration
-- of a _safeShow call. _safeShow already schedules its own show() after
-- onClose+showFileManager, so onCloseDocument's parallel schedule would
-- be a duplicate, producing an extra EPDC commit (visible as an extra
-- flash on color panels). Set true during the gesture-exit critical
-- section, false again before our deferred work runs the show. (Pattern
-- adapted from komadorirobin's fork.)
local _suppress_close_document_show = false
-- True once the cold-boot start_with=bookshelf takeover has run. Only the
-- first FileManager init of the session (app start) should auto-raise
-- Bookshelf; later FM inits are reader-close re-instantiations, where the
-- destination is decided by the close path (onCloseDocument / _safeShow,
-- both keyed on _isShowing()). This is what lets a user who closed Bookshelf
-- and opened a book from the raw FileManager stay in the FileManager on
-- close, while a cold boot still lands on Bookshelf (issue #110).
local _did_initial_takeover = false
-- One-shot POSITIVE gate for onShow's takeover. A Show event alone does not
-- prove Bookshelf is the destination: another home UI (SimpleUI et al) may be
-- about to claim the freshly shown FileManager, and its close pipeline can be
-- slow enough (>2s observed on PW5) that any timed "skip the next takeover"
-- flag expires before the Show arrives -- expiry then HIJACKED the home
-- (SimpleUI regression). Inverting the gate makes expiry fail safe: takeover
-- happens only when a path that KNOWS bookshelf is the destination announced
-- it (init's cold boot; onCloseDocument closing a book that BOOKSHELF opened),
-- and a stale flag can at worst cause a missed takeover (a brief FM flash),
-- never a wrong one. Timed clears are backstops for announcements that never
-- get consumed (a boot/close that opens no FileManager).
local _expect_onshow_takeover = false

-- One-shot, set by onCloseDocument: while a book is closing, KOReader's file
-- manager fires PathChanged echoes as it restores the folder around the
-- just-closed book. onPathChanged must NOT follow those (they would drill the
-- shelf to the file manager's folder and clobber the restored drilldown -- #204).
-- Cleared deterministically when the shelf next re-shows (Bookshelf:show), with
-- a scheduled backstop so a close that opens no shelf can't leave it stuck.
local _restoring_from_reader = false

-- One-shot, set by onCloseDocument on the path that WILL re-show the shelf,
-- consumed by onCloseWidget a moment later in the same close. ReaderUI:onClose
-- dispatches CloseDocument first and closes its own widget second, so our two
-- handlers run back to back: the first schedules the return to a shelf that is
-- still parked on the stack, the second used to close that very shelf. The
-- scheduled show() then had nothing live to adopt and cold-created a
-- replacement -- a full _rebuild (hero, a getAll hydrate of the visible page,
-- every shelf row) on the close path, where the warm branch runs the much
-- lighter softRefresh instead (issue 422).
--
-- Set only after every early return in onCloseDocument, so the closes that DO
-- need the shelf gone still get it: KOReader exiting needs the window stack to
-- drain (#302), and closeShelfToFileManager's destination is the raw file
-- browser. Timed backstop for a close whose CloseWidget never reaches us.
local _close_returns_to_shelf = false

-- Close a TouchMenu we received as the first callback argument. Used
-- whenever a menu callback changes the visible UI layer (e.g. opens or
-- closes the bookshelf widget, switches start_with) — without this, the
-- menu lingers above the new layer and can end up orphaned in the stack.
local function _closeTouchMenu(touchmenu_instance)
    if touchmenu_instance and touchmenu_instance.closeMenu then
        touchmenu_instance:closeMenu()
    end
end

-- ---------------------------------------------------------------------------
-- init
-- ---------------------------------------------------------------------------

-- Tag every event delivered via UIManager:broadcastEvent so BookshelfWidget's
-- "forward to FM" path can distinguish broadcasts (which already reach FM
-- via the broadcast loop) from sendEvents (which only reach the topmost
-- widget and DO need our forward). See BookshelfWidget:handleEvent for the
-- consumer side. Fixes issue #19 (Night Mode toggle double-handled).
--
-- Install is idempotent: if the plugin's init runs again (second host
-- context, plugin reload), we skip the wrap. The wrapper delegates to the
-- original so other listeners and any future KOReader changes are
-- unaffected.
local function _installBroadcastTag()
    if UIManager._bookshelf_broadcast_wrapped then return end
    UIManager._bookshelf_broadcast_wrapped = true
    local orig = UIManager.broadcastEvent
    UIManager.broadcastEvent = function(self_um, event, ...)
        -- type-guard: some upstream plugins (autodim's ramp_task etc.)
        -- call broadcastEvent with a bare string as the event name.
        -- Reading fields from a string returns nil (Lua string metatable),
        -- so the rest of the broadcast pipeline tolerates it -- but
        -- WRITING a field to a string crashes the VM. Issue #39: the
        -- autodim dimmer fired every 3 minutes and tore down KOReader
        -- with "attempt to index local 'event' (a string value)".
        if type(event) == "table" then
            event._bookshelf_from_broadcast = true
        end
        return orig(self_um, event, ...)
    end
end

-- Remove leftover v1.1.x bookshelf_*.lua files from the plugin root that
-- KOReader's archive extractor (Device:unpackArchive) leaves behind when a
-- user upgrades over the top of an older install. Every helper now lives
-- in lib/, so any bookshelf_*.lua sitting at the root after a v1.2 upgrade
-- is dead code. Idempotent: a fresh v1.2 install has nothing matching, so
-- this is a no-op on clean installs. Safe: only removes files matching
-- "bookshelf_*.lua" at the koplugin root -- main.lua / _meta.lua / lib/
-- contents / README / LICENSE are untouched.
local _legacy_clean_done = false
local function _cleanLegacyLayout()
    -- Once per session: init() re-runs on every FM/Reader re-instantiation
    -- (each book open and close), and the v1.1 leftovers can't reappear
    -- mid-session, so repeating the lfs.dir scan buys nothing.
    if _legacy_clean_done then return end
    _legacy_clean_done = true
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok_lfs or not lfs or not lfs.dir then return end
    local DataStorage = require("datastorage")
    local plugin_dir = DataStorage:getDataDir() .. "/plugins/bookshelf.koplugin"
    local ok, iter, dir_obj = pcall(lfs.dir, plugin_dir)
    if not ok or type(iter) ~= "function" then return end
    local removed = 0
    for entry in iter, dir_obj do
        if entry:match("^bookshelf_.+%.lua$") then
            -- These are leftovers from the v1.1.x flat layout. The new
            -- helpers all live in lib/. Removing the root copy prevents
            -- accidental shadowing if any old code still did
            -- require("bookshelf_X") without the lib/ prefix.
            if os.remove(plugin_dir .. "/" .. entry) then
                removed = removed + 1
            end
        end
    end
    if removed > 0 then
        logger.dbg(string.format(
            "[bookshelf] cleaned %d legacy v1.1 files from %s",
            removed, plugin_dir))
    end
end

-- Tell the reader when a big metadata.calibre is being read.
--
-- The parse is synchronous and, on a PW5, costs roughly 100ms per MB, so a
-- large library stalls the shelf for a second or more with nothing on screen
-- to explain it. calibre_metadata calls this above its own size threshold; it
-- stays UI-free itself because that file is vendored byte-identical into
-- bookends (see CalibreMeta.notify).
--
-- forceRePaint is the point of the exercise: the parse blocks the event loop
-- the moment this returns, so without painting here the message would only
-- appear after the wait it is meant to explain.
local function _installCalibreNotice()
    local ok, CalibreMeta = pcall(require, "lib/calibre_metadata")
    if not (ok and CalibreMeta) then return end
    if CalibreMeta.notify then return end          -- already installed
    local shown
    CalibreMeta.notify = function(state)
        if state == "start" then
            if shown then return end
            local ok_im, InfoMessage = pcall(require, "ui/widget/infomessage")
            if not ok_im then return end
            shown = InfoMessage:new{ text = _("Importing calibre metadata\xE2\x80\xA6") }
            pcall(function()
                UIManager:show(shown)
                UIManager:forceRePaint()
            end)
        elseif shown then
            pcall(function() UIManager:close(shown) end)
            shown = nil
        end
    end
end

-- The shelf source API for other plugins (issue 452). A plugin that wants a
-- shelf of its own registers a source instead of replacing Bookshelf's
-- functions:
--
--     local bs = self.ui.bookshelf
--     if bs and bs.registerSource and (bs.SOURCE_API or 0) >= 1 then
--         bs:registerSource("komga", { api = 1, label = ..., available = ..., list = ... })
--     end
--
-- The spec is documented at the top of lib/bookshelf_sources.lua. The registry
-- lives for the whole KOReader session, across the file browser and the reader,
-- so registering once is enough; registering the same id again replaces it.
-- Returns true, or false and the reason the spec was refused.
Bookshelf.SOURCE_API = require("lib/bookshelf_sources").API
function Bookshelf:registerSource(id, spec)
    return require("lib/bookshelf_sources").register(id, spec)
end
function Bookshelf:unregisterSource(id)
    require("lib/bookshelf_sources").unregister(id)
end
-- Buttons on an OPDS book's details window from other plugins (PR 496). The
-- contract is at the top of lib/bookshelf_record_actions.lua.
Bookshelf.RECORD_ACTIONS_API = require("lib/bookshelf_record_actions").API
function Bookshelf:registerRecordActions(id, fn)
    return require("lib/bookshelf_record_actions").register(id, fn)
end
-- Tokens a user patch or plugin adds to every template (PR 515); the spec is
-- at Tokens.register in lib/bookshelf_tokens.lua.
Bookshelf.TOKENS_API = require("lib/bookshelf_tokens").API
function Bookshelf:registerTokens(id, defs)
    return require("lib/bookshelf_tokens").register(id, defs)
end
-- Extra multi-select filters. See lib/bookshelf_filter_dimensions.lua.
Bookshelf.FILTER_DIMENSIONS_API = require("lib/bookshelf_filter_dimensions").API
function Bookshelf:registerFilterDimension(key, spec)
    return require("lib/bookshelf_filter_dimensions").register(key, spec)
end
-- Placeholders for books without a cover (PR 515): a provider returns a
-- widget to draw in the card instead of bookshelf's lettering. The contract,
-- and how a user patch registers without this instance, are at the top of
-- lib/bookshelf_placeholders.lua.
Bookshelf.PLACEHOLDER_API = require("lib/bookshelf_placeholders").API
function Bookshelf:registerPlaceholder(id, fn)
    return require("lib/bookshelf_placeholders").register(id, fn)
end
-- sourceChanged(id): a fetch-mode source has more to show (a page it was
-- fetching in the background has landed); the shelf redraws if it is showing
-- that source.
function Bookshelf:sourceChanged(id)
    require("lib/bookshelf_sources").changed(id)
end

function Bookshelf:init()
    _installBroadcastTag()
    -- KOReader's menu closes over the shelf without a full-screen flash.
    pcall(function() require("lib/bookshelf_menu_close_refresh").install() end)
    -- KOReader's own dialogs over the shelf: Ghostbusters' full refresh as
    -- they close (lib/bookshelf_dialog_close_refresh).
    pcall(function() require("lib/bookshelf_dialog_close_refresh").install() end)
    -- The panel's night-mode inversion flag is kernel-side and outlives the
    -- KOReader process, but Device:init() only ever sets it, never clears it.
    -- A session that ended without Device:exit() can therefore leave the
    -- panel inverting while this one thinks it is in day mode, which paints
    -- every cover negative. One comparison, and only ever a write when the
    -- two genuinely disagree. See lib/bookshelf_night_mode_sync.lua.
    pcall(function()
        local NightModeSync = require("lib/bookshelf_night_mode_sync")
        if NightModeSync.repair(require("device").screen) then
            logger.info("[bookshelf] panel night-mode flag was out of step with "
                .. "Screen.night_mode; reset it to match")
        end
    end)
    -- Run once per init -- no settings flag needed because the clean is
    -- idempotent and cheap (one lfs.dir scan over the plugin root).
    _cleanLegacyLayout()
    _installCalibreNotice()
    -- Bundled fonts: install (best-effort, for pickers) and seed fresh-install
    -- defaults exactly once. Must run before any other settings write so the
    -- "settings file present" fresh-install signal is accurate.
    local Fonts = require("lib/bookshelf_fonts")
    Fonts.maybeSeedFreshInstall()
    Fonts.ensureInstalled()
    -- Themes became layers over the reader's own look in 5.4: the old
    -- applied-theme record is turned into the new keys, once, before any
    -- menu or shelf reads them (bookshelf_theme_pack.migrate).
    pcall(function() require("lib/bookshelf_theme_pack").migrate() end)
    -- Android: keep the cached covers and pack art out of the gallery and
    -- every app's photo picker (lib/bookshelf_paths). The fresh-install check
    -- looks for settings.lua alone, so the file this adds beside it is not
    -- taken for a settings file.
    pcall(function() require("lib/bookshelf_paths").hideFromGallery() end)

    -- Version marker, written every init. v5 is the FIRST build that
    -- writes it, which makes it the upgrade detector: settings present
    -- but marker absent = this install ran a pre-v5 build. Future
    -- migrations get the stored version to compare against instead of
    -- inventing their own flags.
    local prior_version   = BookshelfSettings.read("last_run_version")
    local was_fresh       = not BookshelfSettings.wasPresent()
    local pre_v5_upgrade  = (not was_fresh) and prior_version == nil
    do
        local v = "unknown"
        pcall(function()
            local meta = dofile(self.path .. "/_meta.lua")
            if type(meta) == "table" and meta.version then v = meta.version end
        end)
        BookshelfSettings.save("last_run_version", v)
    end

    -- One-time upgrade notice: enrichment cached before v5 could carry
    -- narrators/translators in the author field (Hardcover's
    -- cached_contributors joined role-blind), which split books across
    -- extra author cards. The fix only applies to FRESH fetches, so users
    -- with an existing cache are offered the bulk details refresh once.
    -- Gated to PRE-V5 UPGRADERS: a fresh v5 install's cache was built
    -- with the role filter and never needs the prompt, and future
    -- upgrades carry the version marker so it can never re-fire. The
    -- prompt itself does no network -- the refresh only runs if the
    -- user asks (no-auto-network rule); either answer retires the notice.
    if pre_v5_upgrade
            and not BookshelfSettings.isTrue("hardcover_author_roles_notice") then
        UIManager:scheduleIn(3, function()
            pcall(function()
                local ok_hc, Hardcover = pcall(require, "lib/bookshelf_hardcover")
                local affected = ok_hc and Hardcover
                    and Hardcover.isAvailable and Hardcover.isAvailable()
                    and Hardcover.hasData and Hardcover.hasData()
                if not affected then return end
                BookshelfSettings.save("hardcover_author_roles_notice", true)
                local ConfirmBox = require("ui/widget/confirmbox")
                UIManager:show(ConfirmBox:new{
                    text = _("Bookshelf update: cached Hardcover book details from earlier versions can list audiobook narrators and translators as authors, which shows extra author cards.\n\nRefresh the details for your linked books now? (Contacts Hardcover, rate-limited, cancellable. Also available later under Hardcover > Manage Hardcover data.)"),
                    ok_text = _("Refresh now"),
                    cancel_text = _("Later"),
                    ok_callback = function()
                        UIManager:nextTick(function()
                            pcall(function()
                                self:refreshHardcoverDetails()
                            end)
                        end)
                    end,
                })
            end)
        end)
    end

    -- Cache update-related settings on the instance for the menu's text_func
    -- closures. Defaults match bookends: branch empty, source = "release",
    -- background check OFF (opt-in via the menu toggle).
    self.dev_branch          = BookshelfSettings.read("dev_branch") or ""
    self.last_install_source = BookshelfSettings.read("last_install_source") or "release"
    self.check_updates       = BookshelfSettings.isTrue("check_updates")

    -- Patch the start_with menu so users can pick Bookshelf as their home.
    self:_registerStartWithMenu()

    -- Add bookshelf anchors to the FM menu_order so our entries don't get
    -- the "NEW:" prefix MenuSorter applies to anything orphan-positioned.
    self:_extendMenuOrder()

    -- Register "Open Bookshelf" in the main menu (works in both FM and Reader).
    self.ui.menu:registerToMainMenu(self)

    -- In reader context, swap the file-browser menu-tab callback for our
    -- fast-path version so the user gets the same raise-to-top + toast UX
    -- as the gesture path. No-op when self.ui.menu hasn't built its
    -- menu_items yet — but ReaderMenu:init populates them synchronously
    -- during registerModule, before plugins load, so it's safe here.
    self:_wireFastFileBrowserTab()
    -- File browser context: the "previous book" opens (issue 617).
    self:_wirePreviousBookOpen()

    -- Re-assert ownership of that callback AFTER the reader is shown.
    -- Another home-screen-replacement plugin can wrap the same
    -- items.filemanager.callback from inside a UIManager.show patch (firing
    -- during ReaderUI's UIManager:show, i.e. after our init-time wrap above)
    -- and re-point it at its own home view, ignoring "Start with". Whoever
    -- writes the callback last wins. A nextTick scheduled here runs after the
    -- reader's show (where such a plugin would wrap) but long before any tap,
    -- so re-wrapping with force=true makes Bookshelf the deterministic final
    -- writer. With no competing plugin this is a harmless re-install of our
    -- own callback. Reader context only (self.ui.document set); a no-op in FM.
    if self.ui and self.ui.document then
        -- Issue 610: this runs inside ReaderUI:init, with input off for the
        -- load. Taps made meanwhile wait unread in the kernel's queue, and on
        -- a slow device KOReader lifts the guard before reading them, so
        -- they turned pages. Drop them when the guard lifts.
        pcall(function() require("lib/bookshelf_input_guard").arm() end)
        UIManager:nextTick(function()
            self:_wireFastFileBrowserTab(true)
        end)
        -- Persistent in-reader Bookshelf launcher (opt-in). Painted into
        -- ReaderView so it survives page turns; a touch zone over it opens the
        -- start menu.
        self:_setupReaderButtons()
        self:_setupReaderStatusLine()
    end

    -- Register Dispatcher actions so users can bind gestures / keys to
    -- Bookshelf show/hide/toggle from KOReader's Gesture Manager. Required
    -- for users who run Bookshelf alongside other home-screen plugins and
    -- want a quick toggle rather than digging through the FM menu.
    self:onDispatcherRegisterActions()

    -- One silent background check per init when the user's opted in. After
    -- the shelf is on screen, not before it: the request (a TLS handshake,
    -- then the reply) ran ahead of the first paint (~0.3 s of it on the PW5).
    afterFirstPaint(5, function() self:backgroundUpdateCheck() end)

    -- One-shot bookinfo_cache staleness sweep. Detects EPUBs whose
    -- on-disk size/mtime has diverged from BIM's cached values (typical
    -- cause: Syncthing pushed an enricher-rewritten file between
    -- KOReader sessions) and purges those rows so the existing kickoff
    -- requeues fresh extraction. Deferred 2s so init isn't blocked and
    -- so BIM's own scan-on-start has settled. Module guards against
    -- double-fire across FM+Reader init contexts.
    -- Counted from the first paint: two seconds from here landed before it
    -- on a device with many plugins (the shelf first paints ~4 s after this
    -- init on the PW5), and the sweep's SQLite pass delayed it.
    afterFirstPaint(2, function()
        local ok, StaleSweep = pcall(require, "lib/bookshelf_stale_sweep")
        if ok and StaleSweep then
            pcall(function() StaleSweep:run() end)
        end
    end)

    -- The compiled copies this start made (all of them, after an install or
    -- an update) go to disk now, a few at a time so nothing waits for them.
    afterFirstPaint(3, function()
        pcall(function() require("lib/bookshelf_bytecode").release(function(fn)
            UIManager:scheduleIn(0.1, fn)
        end) end)
    end)

    -- The start got through: well after the first paint, since the freeze
    -- in issue 621 came once the shelf was on screen (lib/bookshelf_start_guard).
    afterFirstPaint(20, function()
        pcall(function() require("lib/bookshelf_start_guard").settle() end)
    end)
    -- Once, after the guard switched the compiled copies off: say why, and
    -- where to turn them back on.
    afterFirstPaint(1, function()
        local ok, told = pcall(function() return require("lib/bookshelf_start_guard").takeNotice() end)
        if ok and told then
            UIManager:show(require("ui/widget/infomessage"):new{
                text = _("Bookshelf had trouble starting twice in a short time, so it no longer keeps "
                    .. "a compiled copy of its code. Starting may take a little longer. To turn it "
                    .. "back on: Settings > Advanced > Performance tweaks > Compiled code cache."),
            })
        end
    end)

    -- Takeover: if start_with=bookshelf and we're in the FileManager context
    -- (no document currently being opened), close FM and present Bookshelf.
    -- Only on the FIRST FM init of the session (cold boot). Later FM inits are
    -- reader-close re-instantiations; whether Bookshelf returns then is decided
    -- by the close path (onCloseDocument / _safeShow gate on _isShowing()), so a
    -- user who closed Bookshelf and opened a book from the raw FileManager stays
    -- in the FileManager when the book closes (issue #110).
    if G_reader_settings:readSetting("start_with") == "bookshelf"
            and not (self.ui and self.ui.document)
            and not _did_initial_takeover then
        -- Mark the attempt now (before the CoverBrowser bail below) so a
        -- missing-CoverBrowser notification fires once, not on every FM init.
        _did_initial_takeover = true
        -- Bookshelf depends on CoverBrowser's BookInfoManager. If
        -- CoverBrowser is disabled, every code path that touches BIM
        -- throws — pre-#49 this manifested as a crash loop on the
        -- onShow handler. Detect at init and bail with a notification
        -- so the user lands on plain FM and knows why.
        local ok_repo, Repo = pcall(require, "lib/bookshelf_book_repository")
        if ok_repo and Repo and Repo.hasBookInfoManager
                and not Repo.hasBookInfoManager() then
            local Notification = require("ui/widget/notification")
            Notification:notify(_("Bookshelf requires the CoverBrowser plugin. Enable it under Settings > More plugins."),
                Notification.SOURCE_ALWAYS_SHOW)
            return
        end
        -- Capture FileManager.instance at schedule time. By the time the tick
        -- fires we want a known reference, not a fresh require lookup that
        -- could see different state.
        local FileManager = require("apps/filemanager/filemanager")
        local fm_instance = FileManager.instance
        -- Announce the boot takeover so onShow's positive gate lets the
        -- synchronous Show catch beat the first FM paint.
        _expect_onshow_takeover = true
        UIManager:scheduleIn(10, function() _expect_onshow_takeover = false end)
        UIManager:nextTick(function() self:_takeOver(fm_instance) end)
    end
end

-- ---------------------------------------------------------------------------
-- Start-with menu registration
-- ---------------------------------------------------------------------------

function Bookshelf:_registerStartWithMenu()
    local plugin = self  -- captured by the patches below for runtime access

    -- Monkey-patch FileManagerMenu.getStartWithMenuTable at the class level.
    -- This is the only reliable way to inject into the lazy-built start_with
    -- sub_item_table (see API notes at top of file).
    local ok, FMMenu = pcall(require, "apps/filemanager/filemanagermenu")
    if not ok or not FMMenu then
        logger.dbg("[bookshelf] FileManagerMenu not available; skipping start_with registration")
        return
    end

    local orig_fn = FMMenu.getStartWithMenuTable
    if type(orig_fn) ~= "function" then
        logger.dbg("[bookshelf] getStartWithMenuTable not found; skipping start_with registration")
        return
    end

    -- Wrap once — idempotent across multiple plugin init() calls.
    if FMMenu._bookshelf_patched then return end
    FMMenu._bookshelf_patched = true

    FMMenu.getStartWithMenuTable = function(self_fm)
        local result = orig_fn(self_fm)
        -- result = { text_func = ..., sub_item_table = {...} }
        if type(result) ~= "table" or type(result.sub_item_table) ~= "table" then
            return result
        end

        -- Wrap the OTHER start_with options' callbacks: if the user picks
        -- file browser / history / etc. while Bookshelf is currently up,
        -- close it so they immediately see the new home (otherwise they'd
        -- have to manually dismiss Bookshelf and the change wouldn't seem
        -- to take effect until next launch).
        for _i, entry in ipairs(result.sub_item_table) do
            local orig_cb = entry.callback
            entry.callback = function(touchmenu_instance, ...)
                if orig_cb then orig_cb(touchmenu_instance, ...) end
                if _live_widget and UIManager:isWidgetShown(_live_widget) then
                    UIManager:close(_live_widget)
                    -- Close the start_with menu too: the user just chose
                    -- a different home and expects to land on it. Radio
                    -- items go through TouchMenu's updateItems() branch
                    -- (refresh checkmark), not the auto-close branch.
                    _closeTouchMenu(touchmenu_instance)
                end
            end
        end

        -- Duplicate guard (safety net in case patch fires more than once).
        -- NB: do NOT name the loop index `_` — that would shadow the outer
        -- gettext binding and `_("bookshelf")` below would call a number.
        -- Lowercase matches the other "Start with: …" options (file
        -- browser / history / favorites / last file / folder shortcuts),
        -- which all use lowercase initial caps (issue #69).
        local already
        for _i, entry in ipairs(result.sub_item_table) do
            if entry.text == _("bookshelf") then already = true; break end
        end
        if not already then
            table.insert(result.sub_item_table, {
                text    = _("bookshelf"),
                radio   = true,
                checked_func = function()
                    return G_reader_settings:readSetting("start_with") == "bookshelf"
                end,
                callback = function(touchmenu_instance)
                    G_reader_settings:saveSetting("start_with", "bookshelf")
                    G_reader_settings:flush()
                    -- Close the menu BEFORE showing bookshelf — otherwise
                    -- UIManager:show inserts the new widget above the
                    -- still-open menu_container, leaving the menu hidden
                    -- but still on the stack. The orphan would later be
                    -- exposed when the user closes bookshelf and absorb
                    -- input beneath FM.
                    _closeTouchMenu(touchmenu_instance)
                    -- Show Bookshelf immediately if not already showing.
                    if plugin._isShowing and not plugin:_isShowing() then
                        plugin:show()
                    end
                end,
            })
        end

        -- Upstream text_func iterates a hard-coded list of start_with values
        -- (file browser / history / favorites / folder shortcuts / last
        -- file). When the user picks Bookshelf, none match — so the parent
        -- menu row reads "Start with: nil". Wrap text_func to label our
        -- value; defer to the original for everything else.
        local orig_text_func = result.text_func
        result.text_func = function()
            if G_reader_settings:readSetting("start_with") == "bookshelf" then
                return T(_("Start with: %1"), _("bookshelf"))
            end
            return orig_text_func and orig_text_func() or ""
        end
        return result
    end

end

-- ---------------------------------------------------------------------------
-- Auto-refresh on sort change (beta)
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Main menu entry
-- ---------------------------------------------------------------------------

-- Inject a dedicated "bookshelf_tab" top-level tab into the FM menu.
-- Patching the cached order module is safe because addToMainMenu fires
-- before MenuSorter:mergeAndSort runs. Idempotent.
function Bookshelf:_extendMenuOrder()
    local ok, order = pcall(require, "ui/elements/filemanager_menu_order")
    if not ok or type(order) ~= "table"
       or type(order["KOMenu:menu_buttons"]) ~= "table" then
        return
    end
    for _i, id in ipairs(order["KOMenu:menu_buttons"]) do
        if id == "bookshelf_tab" then return end
    end
    -- Position 2: filemanager_settings stays at [1] so MenuSorter's orphan
    -- pass (which hardcodes table.insert([1], v)) doesn't dump unrelated
    -- plugin entries into the Bookshelf tab.
    table.insert(order["KOMenu:menu_buttons"], 2, "bookshelf_tab")
    order.bookshelf_tab = Bookshelf.MENU_ORDER
end

-- True when the BookshelfWidget singleton is in the UIManager window stack
-- (i.e. it's currently shown over FM, regardless of whether a Reader is
-- ALSO on top of it).
--
-- Two Bookshelf plugin instances exist concurrently (one per host: FM and
-- Reader), and several code paths can each be the one that created the
-- widget (Bookshelf:show called from _takeOver, from a menu callback, from
-- the start_with patch, from onShow). Tracking the widget on the
-- per-instance self._widget made the canonical state ambiguous — e.g. the
-- start_with menu callback captures `plugin` from _registerStartWithMenu
-- and the main menu's text_func captures `outer` from addToMainMenu; if
-- those bindings disagree about which instance owns the widget, the menu
-- text drifts out of sync with what's on screen.
--
-- Module-level _live_widget is the only thing every code path agrees on,
-- so use it as the source of truth here.
function Bookshelf:_isShowing()
    if not _live_widget then return false end
    return UIManager:isWidgetShown(_live_widget)
end

-- Hide the touchmenu while a modal dialog is shown on top; returns a
-- callback that restores the menu (re-shows it and refreshes items).
-- Mirrors bookends' DialogHelpers.hideParentMenu so a ported widget that
-- expects bookshelf:hideMenu(touchmenu_instance) works unchanged.
function Bookshelf:hideMenu(touchmenu_instance)
    if not touchmenu_instance then
        return function() end
    end
    -- A real TouchMenu always sets show_parent to a paintable container (or
    -- itself; see KOReader touchmenu.lua "self.show_parent = self.show_parent
    -- or self"). A duck-typed shim -- e.g. bookshelf_menu_shortcut.replay's,
    -- used when a menu-action shortcut is launched from the start menu -- has
    -- neither show_parent nor menu_container. It is a plain table, not a
    -- widget, so it must NOT be treated as the container: re-showing it would
    -- push a table with no paintTo onto the UIManager stack and crash on the
    -- next paint (#288). Only hide/re-show a real container; when there is
    -- none, the restore closure below just refreshes the instance.
    local menu_container = touchmenu_instance.show_parent
        or touchmenu_instance.menu_container
    -- The KOReader menu (file browser's, reader's) holding this container
    -- now. It keeps one and REPLACES it when the menu is opened again (a tap
    -- in its top zone, outside the picker): showing the old one after left
    -- a menu nothing could close, its tap outside closing the new one
    -- (maintainer, PW5). So it comes back only while it is still theirs.
    local owner
    if menu_container then
        for _i, mod in ipairs({ "apps/filemanager/filemanager", "apps/reader/readerui" }) do
            local ok, C = pcall(require, mod)
            local m = ok and type(C) == "table" and C.instance and C.instance.menu
            if m and m.menu_container == menu_container then owner = m end
        end
    end
    if menu_container and UIManager and UIManager.close then
        UIManager:close(menu_container)
    end
    return function()
        local current = not owner or owner.menu_container == menu_container
        if menu_container and current and UIManager and UIManager.show then
            UIManager:show(menu_container)
        end
        if touchmenu_instance and touchmenu_instance.updateItems then
            touchmenu_instance:updateItems()
        end
    end
end

function Bookshelf:addToMainMenu(menu_items)
    -- Skip reader context entirely: bookshelf is a home-screen plugin and has
    -- nothing useful to add to the reader menu. is_doc_only=false is required
    -- only so onCloseDocument fires; self.ui.document is nil in FM context.
    if self.ui.document then return end
    self:buildMenuItems(menu_items)
end

-- buildMenuItems - the real menu body, host-agnostic. Split from
-- addToMainMenu so the start menu's "Bookshelf menu" action
-- (bookshelf_action_exec) can probe it directly in READER context while a
-- book is parked under the shelf (hot parking: no FileManager instance
-- exists then, so fm.bookshelf is gone). addToMainMenu keeps its
-- reader-context bail above, so the actual reading menu stays uncluttered.
function Bookshelf:buildMenuItems(menu_items)
    local outer = self
    local S = require("lib/bookshelf_settings")
    -- Stash plugin ref now so _updateSubItems callbacks resolve correctly.
    S._plugin = outer

    -- Its own icon (issue 548): KOReader's new "Reader" tab took book.opened.
    menu_items.bookshelf_tab = { icon = require("lib/bookshelf_menu_icon").name(self.path), text = _("Bookshelf") }

    menu_items.bookshelf_toggle = {
        -- NO ICON, deliberately. This row and About are the secondary pair:
        -- one toggles a mode, the other is a dead end. Leaving them plain is
        -- what makes the icons above them read as a group of destinations
        -- rather than as decoration on every line (maintainer).
        text_func = function()
            return outer:_isShowing() and _("Close Bookshelf") or _("Open Bookshelf")
        end,
        callback = function(touchmenu_instance)
            if outer:_isShowing() then
                -- Hot parking: with a reader parked underneath, plainly
                -- closing the widget would drop the user back INTO the
                -- book. "Close Bookshelf" means "leave the shelf for the
                -- file manager", so real-close the parked book to raw FM.
                local Park = require("lib/bookshelf_reader_park")
                if Park.closeShelfToFileManager(_live_widget) then
                    _closeTouchMenu(touchmenu_instance)
                    return
                end
                UIManager:close(_live_widget)
                -- Workaround: SimpleUI (since April 2026 v1.5.0
                -- changes) installs a covers_fullscreen=true
                -- "homescreen" widget on the UIManager stack at
                -- plugin init regardless of simpleui_enabled.
                -- KOReader's compositor uses covers_fullscreen as a
                -- paint-skip hint -- everything below the topmost
                -- such widget isn't painted. When SimpleUI is
                -- disabled, the homescreen widget's paintTo is a
                -- no-op, so closing bookshelf leaves the framebuffer
                -- holding the bookshelf pixels with no widget
                -- repainting on top. When SimpleUI is enabled the
                -- same widget IS the intended home screen and paints
                -- correctly. We only force-close it when SUISettings
                -- explicitly says simpleui_enabled = false.
                local ok_sui, SUISettings = pcall(require, "sui_store")
                local sui_disabled = ok_sui and SUISettings
                    and SUISettings.nilOrTrue
                    and not SUISettings:nilOrTrue("simpleui_enabled")
                if sui_disabled and UIManager._window_stack then
                    for i = #UIManager._window_stack, 1, -1 do
                        local w = UIManager._window_stack[i]
                            and UIManager._window_stack[i].widget
                        if w and w.name == "homescreen"
                           and w.covers_fullscreen then
                            UIManager:close(w)
                        end
                    end
                end
                UIManager:setDirty("all", "full")
            else
                outer:show()
            end
            -- Always close the menu so the user lands on the new state.
            _closeTouchMenu(touchmenu_instance)
        end,
        -- End the actions band before the customise entries. (Selection mode
        -- left the top-level menu in 4.0; this row carries the band line now.)
        separator = true,
    }

    -- Shelf size, promoted from Settings (4.0): the layout knob users reach
    -- for most. Live editor, so it needs the shelf on screen - same gating
    -- the detail-view editor had here before it moved under Settings.
    menu_items.bookshelf_shelf_size = {
        text     = MenuIcons.label(MenuIcons.SHELF_SIZE,
                       _("Adjust shelf/top panel size") .. "\xE2\x80\xA6"),
        help_text = _("Open a small overlay that lets you set the number of"
            .. " columns and rows of books on the shelf, with the bookshelf"
            .. " visible behind it. Cover size follows the column count and"
            .. " the top panel fills the space left over. Changes preview in"
            .. " realtime; Accept keeps them, Cancel reverts."),
        enabled_func   = function() return outer:_isShowing() end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            S._bw = _live_widget
            S:_openLayoutEditor(touchmenu_instance)
        end,
    }

    menu_items.bookshelf_shelf_tabs = {
        text                = MenuIcons.label(MenuIcons.SHELVES,
                                  _("Edit shelf menu\xE2\x80\xA6")),
        sub_item_table_func = function()
            S._bw = _live_widget
            return S:_tabsMenuItems()
        end,
        -- Visually separate the customisation entries above (shelf size,
        -- chip editor) from the broader Settings / Updates / About cluster
        -- below. (Manage collections moved to Settings > Library & search
        -- in 4.0 - it stays reachable from its other routes.)
        separator = true,
    }

    -- Everything that decides what the shelf LOOKS like, in one place and at
    -- the top level: the theme, the background (picture, colour, shading), the
    -- ornaments and the accent colours. They used to be split between
    -- Settings > Colors and Settings > Wallpaper and ornaments, which put the
    -- theme, the background colour and the panel shading in three different
    -- menus (maintainer). Text size stays under Settings on purpose.
    -- The Theme menu, ONE row named for the theme of the shelf on screen,
    -- "Theme (Macabre)" (maintainer, 2026-10-09, after Bookends' "Preset
    -- (Name)"): This shelf, Other shelves (each other shelf's theme, a
    -- level down) and Default theme first, then the rows that edit that
    -- theme, all on one page (maintainer, 2026-10-09). It replaced a Theme
    -- menu that chose themes and a My theme menu that edited them.
    local ThemeMenu = require("lib/bookshelf_theme_menu")
    menu_items.bookshelf_theme = {
        text_func = function()
            return MenuIcons.label(MenuIcons.THEME, ThemeMenu.menuText())
        end,
        help_text = ThemeMenu.menuHelp(),
        sub_item_table_func = function()
            S._bw = _live_widget
            return ThemeMenu.items(S)
        end,
    }

    -- Online tools: everything that goes online, each only when chosen
    -- (lib/bookshelf_online_menu): Hardcover (it was the top-level
    -- "Hardcover enrichment"), MangaDex, the theme pack upload page, author
    -- photos and the Search online sources.
    menu_items.bookshelf_online = {
        text                = MenuIcons.label(MenuIcons.ONLINE, _("Online tools")),
        sub_item_table_func = function()
            S._bw = _live_widget
            return require("lib/bookshelf_online_menu").items(S)
        end,
    }

    menu_items.bookshelf_settings = {
        text                = MenuIcons.label(MenuIcons.SETTINGS, _("Settings")),
        sub_item_table_func = function()
            S._bw = _live_widget
            return S:_settingsSubItems()
        end,
        -- End the configure band (Online tools, Settings) before Updates / About.
        separator = true,
    }

    menu_items.bookshelf_updates = {
        -- Light the top-level title up when the background check (or a
        -- manual one) has found a newer release - "Updates" alone made a
        -- known-available update invisible until the submenu was opened.
        text_func = function()
            local ok_u, Updater = pcall(require, "lib/bookshelf_updater")
            local available = ok_u and Updater.getAvailableUpdate()
            if available then
                return MenuIcons.label(MenuIcons.UPDATES,
                    _("Update available") .. ": v" .. available)
            end
            return MenuIcons.label(MenuIcons.UPDATES, _("Updates"))
        end,
        sub_item_table_func = function() return S:_updateSubItems() end,
    }

    menu_items.bookshelf_about = {
        -- No icon: see the toggle above.
        text     = _("About"),
        callback = function() S:_about() end,
    }
end

-- ---------------------------------------------------------------------------
-- Show / takeover
-- ---------------------------------------------------------------------------

-- Show or refresh the BookshelfWidget. We keep a single instance live
-- across the plugin's lifetime so opening a book and closing it doesn't
-- require destroying + recreating + flashing the FileManager underneath.
function Bookshelf:show()
    -- Diag: cradle the whole call so the log shows whether this was a
    -- cold start (new widget) or a warm refresh (existing widget got a
    -- softRefresh). The cold-start path runs BookshelfWidget:init ->
    -- _rebuild -> UIManager:show; warm runs softRefresh which itself
    -- splits paint + deferred shelf reload.
    local _diag_t0 = _gettime()
    local _diag_branch
    -- Backstop for issue #172: an intentional shelf show must always paint, so
    -- lift any leftover transition-paint suppression on the live widget.
    if _live_widget then _live_widget._suppress_transition_paint = false end
    -- Stash the plugin ref for settings callbacks (hideMenu, color picker).
    -- addToMainMenu also stashes it, but FileManagerMenu builds its item
    -- table lazily on first menu open - the start menu's "Bookshelf
    -- settings" host can be reached before that ever happens (e.g.
    -- start_with auto-open), so anchor the ref to the widget's own
    -- lifecycle too.
    require("lib/bookshelf_settings")._plugin = self
    -- Record the FileManager path the overlay is (re)appearing over, so
    -- onPathChanged can tell its own-takeover PathChanged (same path) apart
    -- from a real navigation underneath (different path -> drill in).
    _overlay_open_path = (self.ui and self.ui.file_chooser and self.ui.file_chooser.path) or nil
    -- Discard a stale self._widget without a stack walk. _live_widget
    -- is the canonical "what's actually on screen" pointer (set/cleared
    -- in sync with the widget's _on_close_callback), so anything else
    -- this instance is pointing at can't be the live one.
    if self._widget and self._widget ~= _live_widget then
        self._widget = nil
    end
    -- Idempotency: if a bookshelf widget already exists on the UIManager
    -- stack (created by some other plugin instance — a fresh
    -- bookshelf_fm:init + _takeOver after a reader-return, say — at the
    -- same time onCloseDocument's nextTick(show) was already scheduled),
    -- adopt it instead of creating a second one on top. Two widgets in
    -- the stack would let "Close Bookshelf" remove just the topmost,
    -- leaving its twin visible and fully interactive underneath.
    if not self._widget and _live_widget
            and UIManager:isWidgetShown(_live_widget) then
        self._widget = _live_widget
        -- Rebind the close callback so closing the adopted widget clears
        -- state on THIS plugin instance too (the original callback was
        -- bound to a plugin instance that may now be gone).
        local outer = self
        local widget_instance = _live_widget
        self._widget._on_close_callback = function()
            outer._widget = nil
            if _live_widget == widget_instance then _live_widget = nil end
        end
    end
    if self._widget then
        -- On the stack but under something -- the file browser a book's
        -- close left above it (since issue 422 the shelf survives the close)
        -- -- it is raised: whoever calls show() wants the shelf seen. Our own
        -- routes pair _raiseInPlace() with show() already; a caller from
        -- outside could not know to (Simple UI's "Plugin: Bookshelf" quick
        -- action, Reddit 2026-11-30: it got Simple UI's library). Never over
        -- an active book, which the shelf sits under on purpose (#82); a
        -- PARKED reader sits below the shelf and is no bar.
        -- Under a FULL-SCREEN widget only: a popup open over the shelf is not
        -- burying it, and raising would hide the popup behind the shelf.
        do
            if not Bookshelf._shelfIsFront(self.ui, self._widget) then
                local ok_rui, ReaderUI = pcall(require, "apps/reader/readerui")
                local reading = ok_rui and ReaderUI and ReaderUI.instance
                    and not require("lib/bookshelf_reader_park").isParked()
                if not reading then self:_raiseInPlace() end
            end
        end
        -- Already on the stack (probably underneath the Reader). Refresh data
        -- and request a repaint so freshly-closed books surface in Recent etc.
        -- Restore screen rotation saved before the reader opened — the reader
        -- may have left the display in a different orientation (upside-down,
        -- landscape) and KOReader does not reset it on close. NOT while that
        -- reader is parked underneath (hot parking): the parked reader is
        -- still laid out for its own rotation, and yanking the panel under
        -- it would corrupt the eventual unpark. The restore happens on the
        -- real-close return instead; _pre_read_rotation stays stashed.
        -- ...unless the reader has asked for the rotation to follow them.
        -- "Keep current rotation across views" is KOReader's own setting and
        -- its help says what it promises: "nothing will ever sneak a rotation
        -- behind your back". Putting ours back is exactly that. It only
        -- started to show in 5.1.2, when the ordinary close stopped
        -- cold-creating the shelf and began taking this warm branch, which is
        -- the only one that ever restored (#435: the file manager turned with
        -- the book and the shelf did not).
        local Screen = require("device").screen
        if self._widget._pre_read_rotation ~= nil
                and not require("lib/bookshelf_reader_park").isParked() then
            if G_reader_settings and G_reader_settings:isTrue("lock_rotation") then
                self._widget._pre_read_rotation = nil
            else
                Screen:setRotationMode(self._widget._pre_read_rotation)
                self._widget._pre_read_rotation = nil
                self._widget.width  = Screen:getWidth()
                self._widget.height = Screen:getHeight()
                if self._widget.dimen then
                    self._widget.dimen.w = self._widget.width
                    self._widget.dimen.h = self._widget.height
                end
            end
        end
        -- Whatever happened above, the screen may no longer be the shape this
        -- tree was measured for -- every row width, the hero and the footer
        -- were worked out for the old one. softRefresh swaps content inside
        -- the existing layout and cannot answer that, so the turn earns the
        -- full rebuild the cold path used to give it. Two integers to ask,
        -- and only paid when the screen really did turn.
        if self._widget.width ~= Screen:getWidth()
                or self._widget.height ~= Screen:getHeight() then
            _diag_branch = "warm-reshape"
            self._widget:_rebuild()
            UIManager:setDirty(self._widget, "ui")
            logger.dbg(string.format(
                "[bookshelf perf] Bookshelf:show: branch=%s elapsed=%.0fms",
                _diag_branch, (_gettime() - _diag_t0) * 1000))
            self:_evictHomescreenOverlay()
            return
        end
        -- softRefresh splits the warm-path update so the existing tree
        -- paints immediately and the heavier shelf re-sort runs ~150ms
        -- later — much snappier than the previous full _rebuild() inline.
        _diag_branch = "warm-softRefresh"
        self._widget:softRefresh()
        logger.dbg(string.format(
            "[bookshelf perf] Bookshelf:show: branch=%s elapsed=%.0fms",
            _diag_branch, (_gettime() - _diag_t0) * 1000))
        self:_evictHomescreenOverlay()
        return
    end
    _diag_branch = "cold-create"
    -- Guard the cold-create require: bookshelf_widget pulls in the whole
    -- widget module tree at load time, so a single missing/corrupt lib file
    -- (e.g. after a partial update unpack) throws here. Without this guard the
    -- error propagates through the event dispatcher and panics all of KOReader
    -- (the "Don't Panic" bomb screen) rather than failing to just the shelf.
    local ok_widget, BookshelfWidget = pcall(require, "lib/bookshelf_widget")
    if not ok_widget then
        logger.err("[bookshelf] cold-create failed to load bookshelf_widget: "
            .. tostring(BookshelfWidget))
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{
            text = _("Bookshelf couldn't open. Some of its files may be missing or corrupted after an update. Try reinstalling the plugin."),
        })
        return
    end
    local _t_pre_new = _gettime()
    self._widget = BookshelfWidget:new{}
    local _t_post_new = _gettime()
    -- Clear our reference if the widget is dismissed for any reason, so a
    -- subsequent show() falls back to the create path.
    local outer = self
    local widget_instance = self._widget
    self._widget._on_close_callback = function()
        outer._widget = nil
        if _live_widget == widget_instance then _live_widget = nil end
    end
    _live_widget = self._widget
    -- Pass "ui" so UIManager:show enqueues a full-screen refresh alongside
    -- our paint. Without it, setDirty(widget, nil) marks us dirty but
    -- _refresh(nil) is a no-op, and any small-region refreshes already in
    -- the queue (e.g. CoverMenu's items_update_action firing every 1s after
    -- a BIM "extract and cache" scan) become the ONLY refreshes drained.
    -- The EPDC then updates just those tiny cover-cell regions and leaves
    -- the rest of the panel showing FileManager underneath, even though
    -- Screen.bb is fully bookshelf. The collision-merge pass in _refresh
    -- subsumes the small-region refreshes into our full-screen one. The
    -- existing-widget path below already uses setDirty(..., "ui"); this
    -- keeps the fresh-create path consistent. (Issue #18.)
    UIManager:show(self._widget, "ui")
    logger.dbg(string.format(
        "[bookshelf perf] Bookshelf:show: branch=%s init+rebuild=%.0fms TOTAL=%.0fms (paint follows)",
        _diag_branch,
        (_t_post_new - _t_pre_new) * 1000,
        (_gettime() - _diag_t0) * 1000))
    self:_evictHomescreenOverlay()
    -- #204: the shelf has re-shown and (on a reader return) re-applied its
    -- restored drilldown, so the FM's restore echoes for this transition have
    -- drained. End the suppression on the next tick so any echo still queued in
    -- this cycle is absorbed first; deliberate navigations then follow normally.
    if _restoring_from_reader then
        UIManager:nextTick(function() _restoring_from_reader = false end)
    end
end

-- ---------------------------------------------------------------------------
-- Dispatcher actions
-- ---------------------------------------------------------------------------

-- Register Bookshelf actions in KOReader's Dispatcher so they appear in the
-- Gesture Manager's action picker. Titles all begin with "Bookshelf:" so the
-- two actions read as a related block. IDs are kept stable — renaming would
-- silently break existing bindings users have set up.
function Bookshelf:onDispatcherRegisterActions()
    local Dispatcher = require("dispatcher")
    -- Action ID stays "toggle_bookshelf" to preserve existing user
    -- gesture bindings; only the user-visible title changes to match
    -- what the handler actually does (close the live widget if showing,
    -- otherwise open it). The earlier "toggle visibility" label dated
    -- back to a removed menu option that flipped a hide flag without
    -- closing the widget — the close/open semantics here have nothing
    -- to do with that.
    --
    -- general=true marks the action as "available in every context"
    -- (FM and Reader). The earlier registration used filemanager=true
    -- and reader=true which LOOK like "available in both" but actually
    -- mean the opposite: dispatcher.lua's isActionEnabled() treats
    -- action.reader as "disable everywhere except reader" and
    -- action.filemanager as "disable everywhere except FM". Setting
    -- both meant the action was disabled in BOTH contexts — the gesture
    -- fired, dispatcher ran, isActionEnabled returned false, sendEvent
    -- was skipped, and the user saw a silent no-op. Stock actions like
    -- "File browser" (line 58 of dispatcher.lua) use general=true.
    Dispatcher:registerAction("toggle_bookshelf", {
        category = "none",
        event    = "ToggleBookshelf",
        title    = _("Bookshelf: open or close"),
        general  = true,
    })
    Dispatcher:registerAction("set_bookshelf", {
        category  = "string",
        event     = "SetBookshelf",
        title     = _("Bookshelf: open"),
        general   = true,
        args      = { true, false },
        toggle    = { _("on"), _("off") },
        separator = true,
    })
    Dispatcher:registerAction("bookshelf_next_tab", {
        category = "none",
        event    = "BookshelfNextChip",
        title    = _("Bookshelf: next shelf"),
        general  = true,
    })
    Dispatcher:registerAction("bookshelf_prev_tab", {
        category = "none",
        event    = "BookshelfPrevChip",
        title    = _("Bookshelf: previous shelf"),
        general  = true,
    })
    Dispatcher:registerAction("bookshelf_next_chip_page", {
        category = "none",
        event    = "BookshelfNextChipPage",
        title    = _("Bookshelf: next page of shelves"),
        general  = true,
    })
    Dispatcher:registerAction("bookshelf_prev_chip_page", {
        category = "none",
        event    = "BookshelfPrevChipPage",
        title    = _("Bookshelf: previous page of shelves"),
        general  = true,
    })
    Dispatcher:registerAction("bookshelf_toggle_hero", {
        category = "none",
        event    = "BookshelfToggleHero",
        title    = _("Bookshelf: full screen shelves on or off"),
        general  = true,
    })
    -- The swipe down on the shelf, assignable (issue 541): a reader who turns
    -- that swipe off under Bookshelf gestures, because KOReader's multiswipes
    -- kept setting it off, can still refresh from another gesture or a quick
    -- menu.
    Dispatcher:registerAction("bookshelf_refresh_library", {
        category = "none",
        event    = "BookshelfRefreshLibrary",
        title    = _("Bookshelf: refresh the library"),
        general  = true,
    })
    Dispatcher:registerAction("bookshelf_toggle_selection_mode", {
        category  = "none",
        event     = "BookshelfToggleSelectionMode",
        title     = _("Bookshelf: toggle bulk selection mode"),
        general   = true,
        separator = true,
    })
    Dispatcher:registerAction("bookshelf_select_focused_book", {
        category = "none",
        event    = "BookshelfSelectFocusedBook",
        title    = _("Bookshelf: toggle selection on focused book"),
        general  = true,
    })
    -- Select every book in the current shelf view (issue #320). Assignable so
    -- a flat, filter-built chip - which has no tile to long-press - can be
    -- selected wholesale in one gesture, as well as from the bulk menu.
    Dispatcher:registerAction("bookshelf_select_all_in_view", {
        category = "none",
        event    = "BookshelfSelectAllInView",
        title    = _("Bookshelf: select all books in this shelf"),
        general  = true,
    })
    Dispatcher:registerAction("bookshelf_add_focused_stack_to_selection", {
        category = "none",
        event    = "BookshelfAddFocusedStackToSelection",
        title    = _("Bookshelf: add focused stack to selection"),
        general  = true,
    })
    Dispatcher:registerAction("bookshelf_open_bulk_menu", {
        category = "none",
        event    = "BookshelfOpenBulkMenu",
        title    = _("Bookshelf: open bulk action menu"),
        general  = true,
    })
    -- Open the start menu / full-screen micro-module view by gesture, so they're
    -- reachable in the reader without the launcher buttons shown (or in the
    -- library). A bound gesture is an explicit request, so it opens regardless
    -- of the button-visibility settings AND the Off settings (start menu = Off,
    -- micro placement = Off) -- see the force flag in the handlers.
    Dispatcher:registerAction("bookshelf_open_start_menu", {
        category = "none",
        event    = "BookshelfOpenStartMenu",
        title    = _("Bookshelf: open start menu"),
        general  = true,
    })
    Dispatcher:registerAction("bookshelf_open_micro_modules", {
        category = "none",
        event    = "BookshelfOpenMicroModules",
        title    = _("Bookshelf: open modules"),
        general  = true,
    })
    -- "Take me to the main screen" (#223). Distinct from "Bookshelf: open",
    -- which only re-shows and leaves you in whatever stack/folder you had
    -- drilled into: this also drops the drilldown and returns to page 1, so a
    -- gesture bound to it always lands on the same view -- the home-screen
    -- gesture other home-replacement plugins offer.
    -- A fresh deal of the ornaments, same books (maintainer: "a gesture to
    -- shuffle ornaments to get a new layout without having to change
    -- anything else"). An action to bind, not a built-in gesture.
    Dispatcher:registerAction("bookshelf_shuffle_ornaments", {
        category = "none",
        event    = "BookshelfShuffleOrnaments",
        title    = _("Bookshelf: shuffle ornaments"),
        general  = true,
    })
    -- A new random pick of face-out books on the shelf on screen (issue 626),
    -- as the shelf editor's Face out > Shuffle does.
    Dispatcher:registerAction("bookshelf_shuffle_face_out", {
        category = "none",
        event    = "BookshelfShuffleFaceOut",
        title    = _("Bookshelf: shuffle face-out books"),
        general  = true,
    })
    Dispatcher:registerAction("bookshelf_go_home", {
        category = "none",
        event    = "BookshelfGoHome",
        title    = _("Bookshelf: go to home screen"),
        general  = true,
    })
end

-- Go to the top-level shelf, from wherever we are (mid-book included).
-- The reset happens BEFORE the show so the shelf's first paint is already at
-- home -- resetting afterwards would flash the old drilldown first.
function Bookshelf:onBookshelfGoHome()
    -- Whether the reset below changed what the shelf shows.
    local reset = false
    if _live_widget then
        -- A live widget (visible, parked, or sitting under the Reader) is the
        -- one that will be re-shown, so reset it directly.
        -- Quietly: every route below rebuilds the shelf itself, and a refresh
        -- queued now could land on the book page still on top.
        if _live_widget._drilldown_path and #_live_widget._drilldown_path > 0 then
            _live_widget:_drillBackTo(0, true)
            reset = true
        end
        -- And out of any shelf of shelves, to the top-level shelf.
        if _live_widget.chip then
            local ok_tm, TabModel = pcall(require, "lib/bookshelf_tab_model")
            if ok_tm and TabModel and TabModel.rootOf then
                local root = TabModel.rootOf(_live_widget.chip)
                if root ~= _live_widget.chip then reset = true end
                _live_widget.chip = root
            end
        end
        _live_widget._pending_restore_drill = nil
        if _live_widget._goToItem then _live_widget:_goToItem(1) else _live_widget._cursor = 1 end
        if _live_widget._syncPageFromCursor then
            _live_widget:_syncPageFromCursor()
        end
    else
        -- Nothing on the stack yet: the widget about to be created restores its
        -- saved drilldown during its first _rebuild. Tell it not to.
        local ok, BW = pcall(require, "lib/bookshelf_widget")
        if ok and BW then BW.go_home_pending = true end
    end
    -- Hot parking: the shelf is already the visible layer over a parked
    -- reader, so the reset above is all that was needed.
    local Park = require("lib/bookshelf_reader_park")
    -- The breadcrumb (a drill, a sub-shelf) becomes the shelf menu again:
    -- Ghostbusters flashes it away below the hero, as the way back up by the
    -- crumb does (_rebuildRefreshBelowHero, Anti-ghosting).
    if Park.isParked() then
        if _live_widget then _live_widget:_rebuildRefreshBelowHero() end
        return true
    end
    -- In a book, or not currently showing: same route the open gesture uses
    -- (parks or closes the book, then shows the shelf).
    if (self.ui and self.ui.document) or not self:_isShowing() then
        -- That show swaps the hero and the rows into the tree it finds and
        -- never rebuilds the shelf menu, so after a reset the old breadcrumb
        -- stayed painted over the top-level shelf; and the reset was not
        -- saved, so a real close re-created the shelf from the saved drill.
        -- Rebuild now, with no refresh (the book page is still on top), and
        -- leave the tree stale so the show still brings the hero up to date
        -- with the book being closed.
        if reset and _live_widget then
            _live_widget:_rebuild()
            _live_widget._tree_fresh = nil
        end
        self:_safeShow()
    elseif _live_widget then
        _live_widget:_rebuildRefreshBelowHero()
    end
    return true
end

-- _raiseInPlace — splice the live BookshelfWidget to the top of
-- UIManager's window stack and mark it dirty for a partial repaint.
--
-- Used by _safeShow's fast path. When the user is inside a book opened
-- from bookshelf, the widget sits on the stack underneath the Reader.
-- Painting it in place lets the user see bookshelf within one EPDC
-- refresh (~700ms on Kindle) instead of waiting through the full
-- onClose + FM rebuild + paint cycle (~2–4s of EPDC + disk I/O).
--
-- Does NOT call forceRePaint — the caller is expected to queue any
-- additional widgets (e.g. a Notification toast) and force the drain
-- once, so both paints land in a single EPDC cycle.
--
-- Returns true if the widget was found and raised; false when bookshelf
-- isn't on the stack (cold-boot `start_with=last` + corner-tap from
-- inside the reader). The caller can still queue a notification and
-- forceRePaint; show() on the create path will land bookshelf on top
-- naturally a tick later.
-- _raiseSlot(stack) -> where a raised shelf goes in a window stack it has
-- been taken out of: above every ordinary window, but under any modal one and
-- any toast, the order UIManager:show keeps (toasts, then modals, then the
-- rest). It used to go to the very top, so a show() while a lock screen was
-- up (a lock screen's PIN pad is modal; issue 635) could put the shelf over
-- it, and so could any modal dialog. A field, not a local: tests run it.
function Bookshelf._raiseSlot(stack)
    local pos = #stack + 1
    for i = #stack, 1, -1 do
        local w = stack[i] and stack[i].widget
        if w and (w.toast or w.modal) then pos = i else break end
    end
    return pos
end

function Bookshelf:_raiseInPlace()
    if not _live_widget then return false end
    local stack = UIManager._window_stack
    if not stack then return false end
    local idx
    for i, entry in ipairs(stack) do
        if entry.widget == _live_widget then
            idx = i
            break
        end
    end
    if not idx then return false end
    -- Returning to the shelf from the reader: lift any issue #172 transition
    -- paint suppression, or the raise below would repaint nothing.
    _live_widget._suppress_transition_paint = false
    local entry = table.remove(stack, idx)
    table.insert(stack, Bookshelf._raiseSlot(stack), entry)
    -- "ui" rather than "partial": on Colorsoft, "partial" of a full-
    -- screen region gets promoted to a full flash refresh by the EPDC
    -- driver. "ui" uses a smoother waveform that doesn't get promoted.
    -- Same type the create path uses (UIManager:show(self._widget, "ui")
    -- at line 454). (#35.)
    -- The refreshfunc runs LATER, inside UIManager's repaint - and between
    -- now and then the widget can be torn down (Reset document settings
    -- closes and reopens the document, and the close callback nils the
    -- upvalue). Close over the WIDGET, not the mutable upvalue, so the
    -- deferred call can never index nil and crash the repaint.
    local w = _live_widget
    UIManager:setDirty(w, function()
        -- Carry the colour-dither hint (#289) so covers keep their saturation
        -- on the warm reopen the same as on cold show; nil on B&W panels.
        return "ui", w.dimen, w.dithered
    end)
    return true
end

-- _safeShow — exit the reader and show bookshelf.
--
-- Adapted from komadorirobin's fork pattern with one Colorsoft-targeted
-- tweak: replace ui:onHome() with ui:onClose(false) + showFileManager(file)
-- so the reader's internal UIManager:close(self.dialog, "full") doesn't
-- queue a full-flash refresh that the merged EPDC commit would inherit.
-- We get the same effect (close reader, restore FM.instance for the
-- screensaver host check, raise bookshelf) but the merged refresh type
-- on commit is "ui" instead of "full" — significantly less visible
-- on color panels (#35).
--
-- A "Closing book…" InfoMessage shows synchronously for feedback during
-- the 1–3s onClose disk-I/O block. _suppress_close_document_show stops
-- onCloseDocument's parallel nextTick(show) so we don't double-trigger.
function Bookshelf:_safeShow()
    if not (self.ui and self.ui.document and self.ui.onHome) then
        self:show()
        return
    end
    -- Hot parking fast path: leave the book open and splice the shelf on
    -- top (lib/bookshelf_reader_park). Falls through to the full close
    -- path below when the setting is off or the shelf is not on the stack
    -- (book opened from the raw FileManager - #110 "return to where you
    -- came from").
    local Park = require("lib/bookshelf_reader_park")
    -- Pass the canonical widget: the orientation guard reads _pre_read_rotation
    -- off it, and the reader-host plugin's own self._widget is nil here.
    if Park.park(self, _live_widget) then return end
    local file = self.ui.document.file
    -- Feedback: centered InfoMessage with scoped partial refresh so the
    -- show doesn't trigger a full-screen flash. Skip when:
    --   a. SimpleUI is set to "always" mode (it'll show its own
    --      equivalent — avoid doubling up).
    --   b. The user has disabled our notice in Settings > Advanced
    --      (escape hatch for color-panel users who see flashing from
    --      the message itself; the close still happens, just silently).
    local our_close_msg = nil
    local sui_mode = G_reader_settings:readSetting("simpleui_hs_closing_notice_mode")
    local show_msg = BookshelfSettings.nilOrTrue("show_close_msg")
    if show_msg and sui_mode ~= "always" then
        local InfoMessage = require("ui/widget/infomessage")
        our_close_msg = InfoMessage:new{
            text = _("Closing book…"),
            timeout = 0.0,
        }
        UIManager:show(our_close_msg)
        UIManager:setDirty(our_close_msg, function()
            return "partial", our_close_msg.dimen
        end)
    end
    UIManager:forceRePaint()  -- commit the InfoMessage before onClose blocks
    _suppress_close_document_show = true
    -- Announce the takeover so onShow's positive gate lets the synchronous
    -- Show catch beat the FileManager's first paint. Nobody else can do it on
    -- this route: onCloseDocument returns early on the suppress flag above,
    -- before it announces, and the FM's own init announces only for the
    -- session's FIRST FileManager, never for a reader-close re-instantiation.
    -- Without this the FM sits ALONE on the window stack between
    -- showFileManager and the raise below, and anything painting in that
    -- window shows it -- #385, the #110 flash class returning once the gate
    -- was inverted to opt-in (e39d639).
    _expect_onshow_takeover = true
    UIManager:scheduleIn(5, function() _expect_onshow_takeover = false end)
    UIManager:nextTick(function()
        self.ui:onClose(false)
        if self.ui and self.ui.showFileManager then
            self.ui:showFileManager(file)
        end
        self:_raiseInPlace()
        self:show()
        if our_close_msg then
            UIManager:close(our_close_msg, "partial", our_close_msg.dimen)
        end
        -- Keep the suppress flag set through the NEXT nextTick too so the
        -- FM-side _takeOver (scheduled by the freshly-instantiated FM
        -- plugin in showFileManager → FM:init → Bookshelf:init) sees it
        -- and skips its own self:show() call. Without this, _takeOver
        -- fires one iteration after ours, calls softRefresh again, and
        -- queues a separate EPDC commit visible as a second flash.
        UIManager:nextTick(function()
            _suppress_close_document_show = false
        end)
    end)
end

-- Wrap the reader-side filemanager tab callback so it routes through
-- bookshelf's path WHEN bookshelf is the user's live home (its widget is on
-- the stack — true when the book was opened from Bookshelf). For users in
-- plain FM, the FM tab should take them to plain FM, not bookshelf. This is
-- independent of the "Start with" restart setting (issue #98).
--
-- The default tab callback (readermenu.lua:47-54) inlines
-- onTapCloseMenu + onClose + showFileManager. We keep onTapCloseMenu
-- (otherwise the menu overlay lingers above the new layer) and replace
-- the rest based on whether Bookshelf is the live home.
-- `force` re-installs the callback even when we've already wrapped this
-- menu instance. Needed because another home-screen-replacement plugin can
-- Persistent in-reader launcher button (opt-in via reader_launcher_button).
-- Registers a ReaderView module that paints the hamburger into the reader frame
-- (survives page turns, no e-ink ghosting -- the Bookends overlay mechanism),
-- plus a touch zone over it that opens the start menu. Reader context only.
-- Re-runnable: also called after a settings change (start-menu position, micro
-- placement, the launcher toggle) so the reader launchers update live instead of
-- only on book reopen. Clears the previous registration first, then sets up the
-- current state.
function Bookshelf:_setupReaderButtons()
    local Device = require("device")
    if not (self.ui and self.ui.view and self.ui.document) then return end
    if not Device:isTouchDevice() then return end
    -- overrides take our small corner zones ahead of the page-turn / highlight /
    -- footer taps; those zones work normally everywhere outside the button.
    local OV = {
        "tap_forward", "tap_backward",
        "readerhighlight_tap", "readerhighlight_tap_select_mode",
        "readerfooter_tap", "readermenu_tap",
    }
    -- Tear down any prior launcher registration so a re-setup reflects the
    -- current settings rather than stacking duplicates / stale-position zones.
    pcall(function()
        self.ui:unRegisterTouchZones({
            { id = "bookshelf_launcher_tap", overrides = OV },
            { id = "bookshelf_grid_tap",     overrides = OV } })
    end)
    if self.ui.view.view_modules then
        self.ui.view.view_modules.bookshelf_launcher = nil
    end
    self._reader_buttons = nil

    local ok, ReaderButtons = pcall(require, "lib/bookshelf_reader_buttons")
    if not ok or not ReaderButtons then return end
    -- Reader-mode config is now independent of the shelf: its own side, and a
    -- separate on/off per button, so you can (say) show only the modules button
    -- on the right while reading without touching the home screen. Each
    -- accessor falls back to the old shared settings when unset, so installs
    -- that never touch them are unaffected.
    local show_hamburger = ReaderButtons.showMenu()
    local show_grid      = ReaderButtons.showModules()
    if not (show_hamburger or show_grid) then return end -- nothing to show
    local side      = ReaderButtons.side()
    local grid_side = (side == "left") and "right" or "left"
    self._reader_buttons = ReaderButtons:new{
        side = side, grid_side = grid_side,
        show_hamburger = show_hamburger, show_grid = show_grid }
    self.ui.view:registerViewModule("bookshelf_launcher", self._reader_buttons)
    local Screen = Device.screen
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local function zone(id, rect, handler)
        return {
            id = id, ges = "tap",
            screen_zone = { ratio_x = rect.x / sw, ratio_y = rect.y / sh,
                            ratio_w = rect.w / sw, ratio_h = rect.h / sh },
            handler = function(_ges) handler(); return true end,
            overrides = OV,
        }
    end
    local zones = {}
    if show_hamburger then
        zones[#zones + 1] = zone("bookshelf_launcher_tap", ReaderButtons.tapRect(side),
            function() self:_openReaderStartMenu() end)
    end
    if show_grid then
        zones[#zones + 1] = zone("bookshelf_grid_tap",
            ReaderButtons.gridTapRect(grid_side),
            function() self:_openReaderMicroModules() end)
    end
    self.ui:registerTouchZones(zones)
end

--- Register the in-reader status line, if the user asked for it.
---
--- Separate from the launcher buttons on purpose: it is its own opt-in, and
--- _setupReaderButtons returns early when neither button is enabled, which
--- would otherwise take the status line down with it.
---
--- Bookshelf draws this itself rather than leaving it to bookends, so it works
--- with bookends disabled or absent, the same way the launcher buttons do.
function Bookshelf:_setupReaderStatusLine()
    if not (self.ui and self.ui.view) then return end
    if self.ui.view.view_modules then
        self.ui.view.view_modules.bookshelf_status = nil
    end
    self._reader_status = nil
    local ok, ReaderStatus = pcall(require, "lib/bookshelf_reader_status")
    if not ok or not ReaderStatus then return end
    -- Drop the cached book record on every re-setup: this also runs on book
    -- open, and a record held over from the previous book would be shown for
    -- the rest of its TTL.
    pcall(ReaderStatus.invalidate)
    if not ReaderStatus.enabled() then
        -- Say so. The height is published when we PAINT, so switching the line
        -- off would otherwise leave the last value standing and bookends would
        -- keep reserving room for a strip nobody draws.
        pcall(ReaderStatus.publishHeight, 0)
        return
    end
    self._reader_status = ReaderStatus:new{}
    self.ui.view:registerViewModule("bookshelf_status", self._reader_status)
end

-- Re-align the reader launcher after a screen-geometry change (device rotation
-- or a desktop window resize -- issue #196). The painted glyph self-heals (the
-- view module repaints from the current screen size, and footer_geom drops a
-- remembered rect captured at a different geometry), but the touch zones were
-- registered from the old-geometry anchor, so re-register them. Coalesced onto
-- one nextTick: a desktop resize-drag fires many events, and deferring lets the
-- Screen dimensions settle before we recompute. _setupReaderButtons self-guards
-- to the reader+touch context, so this is a no-op elsewhere.
function Bookshelf:_scheduleReaderButtonResetup()
    if self._reader_resetup_pending then return end
    self._reader_resetup_pending = true
    UIManager:nextTick(function()
        self._reader_resetup_pending = false
        self:_setupReaderButtons()
        self:_setupReaderStatusLine()
    end)
end

-- Relayout the open shelf after the screen geometry changes under it.
--
-- The shelf is a TOP-LEVEL widget on the UIManager stack, not a child of the
-- `ui` (FileManager / ReaderUI) the plugin hangs off. DeviceListener dispatches
-- rotation with `self.ui:handleEvent(Event:new("SetRotationMode", ...))`, which
-- walks only that tree -- so the shelf never hears it, stays laid out for the
-- old geometry, and the screen appears not to rotate until something else
-- happens to force a repaint. Reported for "Toggle orientation" invoked from a
-- start-menu system action, where the menu closes first and leaves the shelf
-- as the only thing on screen with nothing to trigger that repaint.
--
-- Routed through the widget's own onScreenResize rather than its
-- onSetRotationMode: by the time this fires, `ui` has already applied the new
-- mode, so the widget's rotation handler would compare mode against the
-- current one, find them equal and do nothing. onScreenResize compares
-- GEOMETRY, which really has changed, and already coalesces onto nextTick so a
-- desktop resize storm rebuilds once.
function Bookshelf:_relayoutLiveShelf()
    local bw = _live_widget
    if not bw or not bw.onScreenResize then return end
    if not UIManager:isWidgetShown(bw) then return end
    local ok, err = pcall(function() bw:onScreenResize() end)
    if not ok then logger.warn("[bookshelf] shelf relayout failed:", err) end
end

-- NOTE: these must NOT return true -- the events also drive ReaderView's own
-- rotation/resize handling, so we observe and let them propagate.
function Bookshelf:onSetRotationMode()
    self:_scheduleReaderButtonResetup()
    self:_relayoutLiveShelf()
end

function Bookshelf:onScreenResize()
    self:_scheduleReaderButtonResetup()
    self:_relayoutLiveShelf()
end

-- Open the full-screen micro-module overlay from the reader (v1). No bookshelf
-- widget exists here, so a minimal context shim stands in for `bw`: enough for
-- the overlay to render + navigate the grid, position its close-X / hamburger,
-- and open the start menu, plus the shelf's status line for the book being
-- read, kept current by its own minute tick (the shelf's does not run in the
-- reader). Widget-dependent module taps no-op (HeroModules._tap pcalls
-- on_tap). pcall'd so a context gap can't crash the reader.
function Bookshelf:_openReaderMicroModules()
    local ok, Mod = pcall(require, "lib/bookshelf_micro_fullscreen")
    if not ok or not Mod then return end
    local Screen     = require("device").screen
    local FooterGeom = require("lib/bookshelf_footer_geom")
    local ReaderButtons = require("lib/bookshelf_reader_buttons")
    local outer = self
    -- Reader-only side, so the overlay's glyphs sit where the launcher does.
    local side = ReaderButtons.side()
    local grid_side = (side == "left") and "right" or "left"
    local shim = {
        FOOTER_HIT_EXTENSION = FooterGeom.hitExtension(),
        FOOTER_STROKE_W      = FooterGeom.barMetrics().bar_t,
        _hero_cells          = {},
        -- Tells the overlay it is covering the READER, not the shelf: it then
        -- repaints its close-X / hamburger at the launcher's exact painted boxes
        -- (ReaderButtons.paintSpec) and clears the band the launcher really
        -- occupies, instead of the shelf footer's.
        _reader_context      = true,
        -- Use the REAL footer button frames (remembered from shelf mode) so the
        -- overlay's close-X / hamburger land exactly where they do on the home
        -- screen -- the close glyph centres in the full frame (h minus the hit
        -- extension), not the small tap box. Fall back to the tap rects only
        -- before the bookshelf has been shown this session.
        -- overlayRect prefers the remembered shelf frame, but falls back to the
        -- computed rect once the user has moved/resized the reader launcher
        -- (#279) -- otherwise the overlay glyphs land where the buttons used to be.
        _micromod_dimen      = ReaderButtons.gridOverlayRect(grid_side),
        _burger_dimen        = ReaderButtons.overlayRect(side),
        -- The overlay hides its hamburger when this returns "off"; in reader
        -- context that must follow the reader's own menu-button toggle, not the
        -- shelf's start_menu_position.
        _startMenuPosition   = function()
            if not ReaderButtons.showMenu() then return "off" end
            return ReaderButtons.side()
        end,
        _openStartMenu = function() outer:_openReaderStartMenu() end,
    }
    -- The status line: the shelf's own answers for the current book (the
    -- one being read) and the device state. Neither needs a shelf.
    local ok_bw, BW = pcall(require, "lib/bookshelf_widget")
    if ok_bw and type(BW) == "table" then
        shim._currentHeroBook  = function(s) return BW._currentHeroBook(s) end
        shim._buildDeviceState = function(s) return BW._buildDeviceState(s) end
    end
    pcall(function() Mod.open(shim, shim._micromod_dimen, Screen:scaleBySize(48)) end)
    -- Minute tick while the view is up: the status line and clock cells.
    local tick
    tick = function()
        local view = shim._micro_fullscreen
        if not (view and UIManager:isWidgetShown(view)) then return end
        pcall(function()
            if BW and BW.invalidateDeviceState then BW.invalidateDeviceState() end
            require("lib/bookshelf_hero_modules").tickClocks(shim)
            if view.refreshStatus then view:refreshStatus() end
        end)
        local delay = 60 - os.date("*t").sec
        UIManager:scheduleIn(delay > 0 and delay or 60, tick)
    end
    if shim._micro_fullscreen then
        local delay = 60 - os.date("*t").sec
        UIManager:scheduleIn(delay > 0 and delay or 60, tick)
    end
end

-- Open the start menu from the reader. No bookshelf widget exists here, but
-- StartMenu tolerates a nil bw (setDirty falls back to the menu itself, footer
-- constants fall back to defaults); pcall'd so a context gap can't crash the
-- reader. burger_dimen = the launcher rect, so the close-X lands on it.
function Bookshelf:_openReaderStartMenu()
    local ok, StartMenu = pcall(require, "lib/bookshelf_start_menu")
    if not ok or not StartMenu then return end
    local Screen = require("device").screen
    local RBcfg = require("lib/bookshelf_reader_buttons")
    -- Reader-only side + visibility (see ReaderButtons.side/showMenu).
    local side = RBcfg.side()
    -- Is the persistent launcher hamburger actually on screen? Same gate as
    -- _setupReaderButtons, so the close-X is only drawn over a glyph that exists.
    local button_showing = RBcfg.showMenu()
    if button_showing then
        -- A hamburger is visible to morph into the close-X; pass its real frame
        -- (remembered from shelf mode) so the X lands on it, and keep the inset
        -- that clears the footer band.
        local RB = require("lib/bookshelf_reader_buttons")
        local g = RB.overlayRect(side)
        -- Pass the launcher's real art size so the close-X mask matches a
        -- user-scaled glyph (#279) instead of the unscaled footer default.
        local art = require("lib/bookshelf_footer_geom").barMetrics(RB.scalePct()).art
        -- anchor_top: when the launcher sits at the top, open downward from it.
        local top_edge = BookshelfSettings.read("reader_launcher_top", false) == true
        -- side: the panel hangs off the side the LAUNCHER is on, which in reader
        -- mode is its own setting -- so a right-hand launcher opens a right-hand
        -- menu even when the shelf's footer button is on the left.
        pcall(function()
            StartMenu.open(nil, Screen:scaleBySize(48), g, "reader", art, top_edge, side)
        end)
    else
        -- Gesture-opened with no visible button: nil burger_dimen => StartMenu
        -- skips the close-X box entirely (nothing white collides with the reader
        -- page / bookends bars) AND balances the bottom margin to its side margin
        -- (the passed inset is ignored in that case). Closes via tap-outside or
        -- Back as usual.
        pcall(function()
            StartMenu.open(nil, 0, nil, "reader", nil,
                BookshelfSettings.read("reader_launcher_top", false) == true, side)
        end)
    end
end

-- re-wrap this same callback when the reader is shown — AFTER our init-time
-- wrap — routing the File-browser tab to its own home view. Re-asserting on
-- a post-show nextTick makes Bookshelf the deterministic last writer. See the
-- scheduling site in init().
function Bookshelf:_wireFastFileBrowserTab(force)
    if not (self.ui and self.ui.document and self.ui.menu) then return end
    local menu_ref = self.ui.menu
    local plugin = self
    -- Newer KOReader (nightlies from October 2026) rebuilds the top-menu
    -- buttons from getDefaultMenuButtons the first time the menu opens,
    -- replacing the item wrapped below with a fresh one: the File browser tab
    -- then went straight to the file browser (issue 617). Wrap each fresh
    -- copy as it is made. Older KOReader has no such method; nothing to do.
    if menu_ref.getDefaultMenuButtons and not rawget(menu_ref, "_bookshelf_defaults_hooked") then
        menu_ref._bookshelf_defaults_hooked = true
        local orig_defaults = menu_ref.getDefaultMenuButtons
        menu_ref.getDefaultMenuButtons = function(m, ...)
            local buttons = orig_defaults(m, ...)
            if type(buttons) == "table" and type(buttons.filemanager) == "table" then
                plugin:_wrapFileBrowserItem(menu_ref, buttons.filemanager)
            end
            return buttons
        end
    end
    if menu_ref._bookshelf_fm_tab_wrapped and not force then return end
    local items = menu_ref.menu_items
    if not (items and items.filemanager) then return end
    self:_wrapFileBrowserItem(menu_ref, items.filemanager)
    menu_ref._bookshelf_fm_tab_wrapped = true
end

-- KOReader's file browser opens the previous book from several places: the
-- top menu's Reader icon (newer KOReader), the "Previous: ..." menu item and
-- the "Open previous document" gesture. All of them call
-- FileManager:onOpenLastDoc, which knows nothing of the shelf, so a book opened
-- that way over the shelf closed back to the file browser instead (issue 617).
-- When the shelf is what the user is looking at, open the book the shelf's
-- way, so it is marked as opened from here (and a parked book is reused).
-- Anywhere else, and for a missing file (KOReader's own message), KOReader's
-- method runs unchanged.
function Bookshelf:_wirePreviousBookOpen()
    local fm = self.ui
    if not fm or fm.document or type(fm.onOpenLastDoc) ~= "function" then return end
    if rawget(fm, "_bookshelf_lastdoc_wrapped") then return end
    fm._bookshelf_lastdoc_wrapped = true
    local orig = fm.onOpenLastDoc
    fm.onOpenLastDoc = function(fm_self, ...)
        local w = _live_widget
        local last = G_reader_settings:readSetting("lastfile")
        if w and type(last) == "string" and Bookshelf._shelfIsFront(fm_self, w)
                and require("libs/libkoreader-lfs").attributes(last, "mode") == "file" then
            w:_openBook({ filepath = last }, nil, { no_effect = true })
            return true
        end
        return orig(fm_self, ...)
    end
end

-- True when the shelf is the full-screen layer on top: the topmost
-- covers_fullscreen widget, not counting the file browser's own menu (its
-- "Previous" item runs before the menu closes). False when the shelf is
-- buried under another home screen or a reader. past_ours: look past a
-- full-screen window of our own over it too (the full-screen modules), which
-- closes with the shelf (lib/bookshelf_own_windows).
function Bookshelf._shelfIsFront(fm, shelf, past_ours)
    local stack = UIManager._window_stack
    if not (stack and shelf) then return false end
    local menu_container = fm and fm.menu and fm.menu.menu_container
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if w == shelf then return true end
        if w and w.covers_fullscreen and w ~= menu_container
                and not (past_ours and require("lib/bookshelf_own_windows").isOurs(w)) then
            return false
        end
    end
    return false
end

function Bookshelf:_wrapFileBrowserItem(menu_ref, item)
    local plugin = self
    local prev_callback = item.callback
    item.callback = function()
        if menu_ref.onTapCloseMenu then menu_ref:onTapCloseMenu() end
        -- Decoupled from "Start with" (issue #98): route back to Bookshelf
        -- whenever it is the live home — i.e. its widget is on the stack,
        -- which is true exactly when the book was opened from Bookshelf. This
        -- makes the reader-close destination independent of the restart
        -- setting, so a user who keeps "Start with: History" still lands on
        -- Bookshelf after finishing a book.
        --
        -- "Return to where you came from" (issue #110): if the book was opened
        -- from the raw FileManager (Bookshelf not on the stack — e.g. the user
        -- closed Bookshelf, browsed FM and opened a book there), the File
        -- browser tab takes them back to the FileManager, not Bookshelf, even
        -- when Start with = Bookshelf. The session-once takeover guard keeps
        -- the cold-boot FM init from re-raising Bookshelf behind this.
        if plugin:_isShowing() then
            -- Hot parking: the menu was opened OVER the parked shelf (the
            -- shelf is the visible layer and the reader menu is hosting
            -- for it). "File browser" here means the actual file manager,
            -- not the shelf the user is already looking at - real-close
            -- the parked book out to raw FM.
            local Park = require("lib/bookshelf_reader_park")
            if Park.isParked() and Park.closeShelfToFileManager(_live_widget) then
                return
            end
            -- Bookshelf is home: same fast-path as the gesture.
            plugin:_safeShow()
        elseif prev_callback then
            -- Another home-screen plugin (e.g. SimpleUI) wrapped this
            -- callback before us. We won the last-writer race but should
            -- not discard their logic: defer to them so their home-restore
            -- path (e.g. closeReaderToHomescreen) runs instead of our plain
            -- onClose + showFileManager, which would bypass their HS show.
            -- onTapCloseMenu has already been called above; calling it
            -- again inside prev_callback is harmless (idempotent).
            prev_callback()
        else
            -- No prior callback: plain go-to-FM.
            -- onClose(false) suppresses the reader's internal full refresh;
            -- showFileManager re-instantiates FM.
            local file = plugin.ui and plugin.ui.document
                and plugin.ui.document.file
            UIManager:nextTick(function()
                if plugin.ui and plugin.ui.onClose then
                    plugin.ui:onClose(false)
                end
                if plugin.ui and plugin.ui.showFileManager then
                    plugin.ui:showFileManager(file)
                end
            end)
        end
    end
end

-- Close the live widget if showing, otherwise safe-show. Mirrors the
-- "Open Bookshelf" / "Close Bookshelf" menu entry.
function Bookshelf:onToggleBookshelf()
    -- Hot parking: while a reader is parked under the visible shelf, the
    -- toggle is an instant flip back into the book.
    local Park = require("lib/bookshelf_reader_park")
    if Park.isParked() then
        Park.unpark(_live_widget)
        return true
    end
    -- Inside a book, the BookshelfWidget is still on the UIManager stack
    -- (left there by _openBook so the close-book path can reuse it) but
    -- is visually covered by the Reader. UIManager:isWidgetShown reports
    -- stack membership, not visibility, so _isShowing() returns true —
    -- and we'd silently close the hidden widget on first press, forcing
    -- the user to fire the gesture twice. Treat any in-book context as
    -- "not visible to user" and let _safeShow drop the reader. (Issue #27.)
    if self.ui and self.ui.document then
        self:_safeShow()
        return true
    end
    if self:_isShowing() and Bookshelf._shelfIsFront(self.ui, _live_widget, true) then
        UIManager:close(_live_widget)
    elseif self:_isShowing() then
        -- On the stack but out of sight (under the file browser a book's close
        -- left over it): what the reader sees is "closed", so the toggle opens
        -- it. Closing it there changed nothing on screen and took the home
        -- overlay with it (Simple UI, Reddit 2026-11-30).
        self:show()
    else
        self:_safeShow()
    end
    return true
end

-- KOReader's native "File browser" system action (dispatcher `filemanager` =
-- event "Home") - fired from a bound gesture or the quick menu - lands here
-- before ReaderUI:onHome (child modules handle events before the container).
-- Route it through the same instant-close fast path as the reader top-menu
-- "File browser" tab so those exits park the book instead of doing the full
-- pre-v3.10 close/rebuild (Reddit: instant close only worked from the icon).
--
-- Gated exactly like that tab's callback: only in the reader with a live
-- document (in the FileManager self.ui.document is nil, so "Home" = go to home
-- dir passes through untouched), and only when the shelf is the home the book
-- was opened from - a book opened from the raw FileManager (#110 "return to
-- where you came from") is left to ReaderUI:onHome so it lands back on the
-- FileManager, not the shelf. Returning true consumes the event; nil lets it
-- fall through to the default handler.
function Bookshelf:onHome()
    if not (self.ui and self.ui.document) then return end
    if not self:_isShowing() then return end
    local Park = require("lib/bookshelf_reader_park")
    -- Shelf visible with the reader parked underneath: "Home" means the real
    -- file manager, not the shelf already on screen (tab-callback parity).
    if Park.isParked() and Park.closeShelfToFileManager(_live_widget) then
        return true
    end
    self:_safeShow()
    return true
end

-- Gesture actions: open the start menu / full-screen micro-module view. In the
-- reader they use the self-contained reader openers (no widget needed); in the
-- library they open over the live widget, forcing past the Off guards since a
-- bound gesture is an explicit request. From the raw FileManager with bookshelf
-- closed there's no widget to open onto, so it's a no-op.
function Bookshelf:onBookshelfOpenStartMenu()
    if self.ui and self.ui.document then
        self:_openReaderStartMenu()
    elseif _live_widget and _live_widget._openStartMenu then
        _live_widget:_openStartMenu(true)
    end
    return true
end

function Bookshelf:onBookshelfOpenMicroModules()
    if self.ui and self.ui.document then
        self:_openReaderMicroModules()
    elseif _live_widget and _live_widget._openMicroModulesFullscreen then
        _live_widget:_openMicroModulesFullscreen(true)
    end
    return true
end

-- Explicit show/hide — used by the Set Bookshelf action with on/off args.
-- Hide is a no-op when nothing's showing, mirroring how Set Bookends behaves.
function Bookshelf:onSetBookshelf(visible)
    -- Hot parking: the shelf is already the visible layer over a parked
    -- reader. "on" is a no-op; "off" returns to the parked book.
    local Park = require("lib/bookshelf_reader_park")
    if Park.isParked() then
        if not visible then Park.unpark(_live_widget) end
        return true
    end
    -- Same stack-shown ≠ visually-shown caveat as onToggleBookshelf. From
    -- a book: "on" routes through _safeShow; "off" is a no-op because
    -- nothing is visible to hide. (Issue #27.)
    if self.ui and self.ui.document then
        if visible then self:_safeShow() end
        return true
    end
    if visible then
        if not self:_isShowing() then
            self:_safeShow()
        elseif not Bookshelf._shelfIsFront(self.ui, _live_widget) then
            -- On the stack but out of sight: show() raises it (see the toggle).
            self:show()
        end
    else
        if self:_isShowing() then UIManager:close(_live_widget) end
    end
    return true
end

function Bookshelf:_takeOver(fm_instance)
    -- Skip when _safeShow has already shown bookshelf in the current
    -- close-cycle. showFileManager re-instantiated FM, which spun up
    -- this fresh plugin instance and scheduled us via init's
    -- nextTick(_takeOver). _safeShow's show() already painted; calling
    -- show() again here would softRefresh + queue an extra EPDC commit
    -- (visible as a second flash on color panels). (#35.)
    if _suppress_close_document_show then
        return
    end
    -- Same skip for the hot-parking finish-close: its own _raiseInPlace +
    -- show() pair already handles the fresh FM (see _fireFinish).
    if require("lib/bookshelf_reader_park").isFinishingClose() then
        return
    end
    -- Leave FileManager loaded *underneath* Bookshelf — don't close it. Two
    -- reasons:
    --   1. KOReader's standard menu (FileManagerMenu top-zone tap/swipe) is
    --      registered against the FM instance via touch zones; if we close
    --      FM, those gestures have nowhere to land and the system menu
    --      stops working anywhere on the home screen.
    --   2. Closing back out of Bookshelf (e.g. user dismisses it through a
    --      future "show file browser" path) hits FM directly with no need
    --      to re-instantiate.
    -- Bookshelf paints fully opaque (white page bg) over FM, so there's no
    -- visible bleed-through; the only cost is a few hundred KB of FM widget
    -- tree in memory, which is acceptable on every target device.
    -- fm_instance is kept in the signature for diagnostic use only —
    -- closing it is intentional dead code now.
    self:show()
end

-- Bookshelf:onShow — fired when our host (FileManager) is shown via
-- UIManager:show. Propagates SYNCHRONOUSLY through the host's children,
-- before anything outside the show call has a chance to run.
--
-- The reader→home path goes: ReaderUI:onClose → ... → showFileManager →
-- FileManager:new (which instantiates this plugin instance and runs init,
-- scheduling _takeOver on a nextTick) → UIManager:show(fm). After
-- UIManager:show returns, the synchronous chain continues with various
-- event handling (PathChanged, etc), and at some point a forceRePaint
-- fires (e.g. CoverBrowser's BookInfoManager scanning Calibre metadata)
-- which paints FileManager onto Screen.bb before our nextTick has a
-- chance to add bookshelf on top. The user sees FileManager briefly.
--
-- Catching Show synchronously creates the bookshelf widget on top of
-- FileManager before any forceRePaint can fire. The
-- init+nextTick(_takeOver) path becomes a no-op fallback via show()'s
-- idempotency check.
function Bookshelf:onShow()
    -- NOT gated on "Start with". Where the shelf goes when a book CLOSES was
    -- decoupled from that setting deliberately (#98): the destination is
    -- whatever opened the book, not a restart preference. This handler never
    -- got the memo, so for a reader whose Start with is History the takeover
    -- was refused, the file manager stood alone, and the repaint that landed
    -- on it was the flash (#385 -- their own trace shows it at 645ms).
    --
    -- Nothing is lost by dropping it: the ANNOUNCEMENT is the gate now, and
    -- only a route that means to take this Show sets one. Cold boot still
    -- announces just for Start with = Bookshelf, so an unannounced Show is
    -- still left alone whatever the setting says.
    if self.ui and self.ui.document then return end
    if _live_widget and UIManager:isWidgetShown(_live_widget) then
        -- Shown is not the same as on top. Since issue 422 the shelf survives
        -- a book's close, and KOReader's own close route (the end-of-book
        -- "Return to file browser", issue 460) then shows a fresh file browser
        -- ABOVE it. Standing down here let that file browser paint -- the
        -- flash -- until onCloseDocument's next-tick raise. An announced
        -- takeover raises the buried shelf now, before the first paint;
        -- onCloseDocument's scheduled show() then finds it on top and warm.
        local stack = UIManager._window_stack
        local top = stack and stack[#stack] and stack[#stack].widget
        if top ~= _live_widget and _expect_onshow_takeover then
            _expect_onshow_takeover = false
            self:_raiseInPlace()
        end
        return
    end
    if not _expect_onshow_takeover then
        -- Nobody announced bookshelf as this Show's destination (see the
        -- gate's declaration comment): stand down. Covers #110 (books
        -- opened from the raw FileManager close back to it) and the
        -- SimpleUI case (their home claims the FM after this event).
        return
    end
    _expect_onshow_takeover = false
    -- CoverBrowser disabled: every code path that touches BIM crashes.
    -- Bail silently here (init showed the notification once); just let
    -- FM stay visible. (#49.)
    local ok_repo, Repo = pcall(require, "lib/bookshelf_book_repository")
    if not (ok_repo and Repo and Repo.hasBookInfoManager
            and Repo.hasBookInfoManager()) then
        return
    end
    self:show()
end

-- ---------------------------------------------------------------------------
-- Close-document hook
-- ---------------------------------------------------------------------------

-- KOReader's main loop only quits when the UIManager window stack empties
-- (uimanager.lua:1474-1478). BookshelfWidget is a separate top-level window,
-- so when the user picks Exit, the host (FM or Reader) is removed but the
-- overlay remains and the loop keeps running. (Issue #15.)
--
-- We disambiguate exit from FM↔Reader transitions via `tearing_down`:
-- KOReader sets it on the host that's transitioning to the other
-- (filemanager.lua:837, readerui.lua:588) but not on a real exit. The
-- Reader→Home path (folder tab) doesn't set it either, but that's fine:
-- onCloseDocument schedules a nextTick(show) for that case and show()'s
-- idempotency check adopts whatever live widget already exists. So
-- closing the widget here is safe — either a fresh one comes back on
-- the next tick, or the stack drains and KOReader exits.
-- Bookshelf:onPathChanged(path) — fired when the FileManager underneath us
-- navigates (filemanager.lua emits PathChanged on changeToPath). This fires
-- for any folder navigation while our overlay is up: folder shortcuts, the
-- parent/home gestures, or any plugin/gesture that jumps to a folder. Rather
-- than leave the user staring at a stale overlay covering the folder they just
-- navigated to, follow the navigation: drill the bookshelf into that folder so
-- browsing stays inside the library view. The folder is pushed onto the
-- breadcrumb stack, so a swipe-back returns to where the user was before.
--
-- Guards: never while a document is open (we're not the home view then), only
-- when the overlay is actually shown, and only when the path differs from
-- where the overlay opened -- the last check skips the PathChanged that
-- FileManager fires during our own takeover (same path).
function Bookshelf:onPathChanged(path)
    if self.ui and self.ui.document then return end
    if not (_live_widget and UIManager:isWidgetShown(_live_widget)) then return end
    if not path or path == "" then return end
    -- #204: ignore the file manager's restore echoes during a reader return.
    -- Keep _overlay_open_path in sync so the normal same-path dedup stays
    -- consistent once following resumes.
    if _restoring_from_reader then
        _overlay_open_path = path
        return
    end
    -- Absorb the single PathChanged that FileManager fires while Bookshelf is
    -- taking over the home screen (same path the overlay opened over).
    -- Consume it ONCE, then forget. Previously the snapshot stayed set for the
    -- rest of the session, so re-selecting that same folder later (e.g. a
    -- folder shortcut to a folder you'd visited before, after switching chips)
    -- was silently swallowed -- it looked like nothing happened (issue #88
    -- follow-up). changeToPath re-emits PathChanged even for the current
    -- folder, so this guard was the only thing suppressing the re-navigation.
    if path == _overlay_open_path then
        _overlay_open_path = nil
        return
    end
    -- Don't re-drill the folder we're already showing: a redundant PathChanged
    -- echo for the current drilldown would push a duplicate breadcrumb entry.
    -- (Reading the widget's drilldown stack here mirrors how this file already
    -- reaches into _live_widget for _expandFolder / the window-stack walk.)
    local dd  = _live_widget._drilldown_path
    local top = dd and dd[#dd]
    if top and top.kind == "folder" and top.payload and top.payload.path == path then
        return
    end
    if _live_widget._expandFolder then
        local label = path:match("([^/]+)/?$") or path
        _live_widget:_expandFolder{ path = path, label = label }
    end
end

function Bookshelf:onCloseWidget()
    if not _live_widget then return end
    if self.ui and self.ui.tearing_down then return end
    -- Hot parking finish: the parked reader is real-closing BEHIND the
    -- live shelf (Park._finishCore) - the shelf must survive this close.
    -- Without the guard, the reader's CloseWidget cascade closed the
    -- shelf here, and onShow then cold-created a replacement mid-finish:
    -- a 200ms+ rebuild and two full repaints, visible as a flash ~30s
    -- after leaving a book.
    if require("lib/bookshelf_reader_park").isFinishingClose() then return end
    -- The reader closing back to US (onCloseDocument set this one statement
    -- earlier in the same ReaderUI:onClose). Keeping the shelf on the stack is
    -- the whole point: the scheduled re-show then adopts it and takes show()'s
    -- warm branch -- a hero column swap, one spine repaint, and a shelf
    -- re-sort only where the chip's sort depends on read state -- instead of
    -- cold-creating a replacement and rebuilding the page from scratch while
    -- the user waits (issue 422).
    if _close_returns_to_shelf then
        _close_returns_to_shelf = false
        return
    end
    if not UIManager:isWidgetShown(_live_widget) then return end
    UIManager:close(_live_widget)
end

function Bookshelf:onCloseDocument()
    -- Hot parking: any real close (different-book open tearing down the
    -- parked reader, History switch, KOReader exit) invalidates parking.
    require("lib/bookshelf_reader_park").noteRealClose()
    -- The shelf that sat under this book is stale now; a shelf built after
    -- this point (the onShow takeover's cold create) stays fresh, so the
    -- next-tick re-show below finds nothing to repaint. The dither hint
    -- onShowingReader took off goes back on here: CloseDocument is handled
    -- before UIManager:close(reader, "full"), so the close refresh that
    -- repaints the shelf underneath carries it and covers come back through
    -- the panel's dither waveform, not the plain one.
    if _live_widget then
        _live_widget._tree_fresh = nil
        if _live_widget._refreshDitherFlag then _live_widget:_refreshDitherFlag() end
    end
    -- #204: enter the reader-return transition. The file manager will fire
    -- PathChanged echoes restoring its folder around the just-closed book;
    -- onPathChanged ignores them while this is set so the restored drilldown
    -- stands. Cleared when the shelf re-shows (Bookshelf:show); the scheduled
    -- backstop guards a close that opens no shelf (same idiom as the flags above).
    _restoring_from_reader = true
    UIManager:scheduleIn(2, function() _restoring_from_reader = false end)

    -- The walk cache has a 30s TTL; sideloaded / moved / mtime-changed files
    -- surface within that window without an explicit invalidate. Skipping
    -- invalidation here avoids re-walking the entire library + per-candidate
    -- meta build on every close-book → home transition (the common case).

    -- The just-closed file's stats DID change (new pages read), so its
    -- cached enrichStats fields should be dropped — the hero rebuild that
    -- follows must see the new totals. Targeted to the closed file only.
    local Repo = require("lib/bookshelf_book_repository")
    if Repo and self.ui and self.ui.document and self.ui.document.file then
        local fp = self.ui.document.file
        if Repo.invalidateStatsCache then Repo.invalidateStatsCache(fp) end
        -- Same reasoning for the progress cache: percent_finished /
        -- summary.status are now stale for this file specifically.
        if Repo.invalidateProgressCache then Repo.invalidateProgressCache(fp) end
        -- A MangaDex chapter read to the end is marked read there, for a
        -- signed-in reader (lib/bookshelf_mangadex_source). A CBZ only, and
        -- only with MangaDex switched on, so no other close pays for it.
        if fp:lower():match("%.cbz$") then
            pcall(function()
                if require("lib/bookshelf_settings_store").read("mangadex_enabled") ~= true then return end
                local ds = self.ui.doc_settings
                local summary = ds and ds:readSetting("summary")
                local pct = ds and ds:readSetting("percent_finished")
                local finished = (type(summary) == "table" and summary.status == "complete")
                    or (type(pct) == "number" and pct >= 0.99)
                require("lib/bookshelf_mangadex_source").bookClosed(fp, finished)
            end)
        end
    end
    -- The just-closed book jumped to the top of ReadHistory and its progress
    -- moved, so any chip whose SORT depends on read state has a stale cached
    -- order. The Recent chip is the visible casualty (issue 85): its tab sort
    -- {last_opened, reverse} routes through the predicate/cache path, so the
    -- book didn't pop to the top until a manual swipe-down. Drop just those
    -- read-state-sorted cache entries (walk cache stays warm) so the
    -- softRefresh shelf-swap on return re-sorts with current read times.
    if Repo and Repo.invalidateReadStateCache then
        Repo.invalidateReadStateCache()
    end

    -- Only re-show Bookshelf if the user is actually returning to "home"
    -- — not if the Reader is closing this document only to immediately
    -- open another. ReaderUI sets tearing_down=true (readerui.lua:588)
    -- when it's about to be replaced by a new ReaderUI; on a real home
    -- transition (folder tab, "File browser" end-of-doc action) it stays
    -- false, which is exactly the case where we want to show.
    --
    -- (The previous gate here was "self.ui.document is still set" — but
    -- the CloseDocument event fires inside ReaderUI:onClose *before*
    -- closeDocument() nils self.document, so that check always returned
    -- early and the nextTick(show) below never fired. The result was an
    -- FM flash whenever bookshelf wasn't already on the stack.)
    --
    -- Re-show Bookshelf on close only when it is the live home — i.e. its
    -- widget is on the stack, which is true exactly when the book was opened
    -- from Bookshelf (issue #98 decouple; #110 "return to where you came
    -- from"). This covers a user on any "Start with" who opened Bookshelf via
    -- gesture and read from it. A user who closed Bookshelf and opened a book
    -- from the raw FileManager matches neither and falls through to KOReader's
    -- normal file-browser path — so they stay in the FileManager on close,
    -- even with Start with = Bookshelf. Cold boot still lands on Bookshelf via
    -- the session-once init takeover, not this handler.
    local showing   = self:_isShowing()
    local switching = self.ui and self.ui.tearing_down
    if switching then
        -- Reader→Reader switch (History/Collections/Book shortcuts/prev-next),
        -- not a return home. The old reader is closing here and a new one is
        -- about to load; KOReader shows a visible "Opening file…" message with a
        -- forced repaint in the gap, which would paint the parked shelf
        -- full-screen for ~1s (issue #172). Flag the widget to skip that paint.
        -- Cleared on the new reader's onReaderReady (and by show()/_raiseInPlace
        -- as a backstop); a timed clear covers a switch that opens no reader.
        -- Only meaningful when the shelf is actually parked underneath.
        if showing and _live_widget then
            _live_widget._suppress_transition_paint = true
            UIManager:scheduleIn(5, function()
                if _live_widget then _live_widget._suppress_transition_paint = false end
            end)
        end
        return
    end
    -- Consume the "bookshelf opened this book" provenance here, on every
    -- NON-SWITCH close path. Two placement constraints, both learned the
    -- hard way:
    --   * NOT at the top: a shelf-launched open of book B while book A is
    --     parked real-closes A first (ShowingReader teardown, the
    --     switching branch above) - consuming there would eat the flag
    --     _launchReader just set FOR B. Switches inherit provenance.
    --   * NOT only in the final re-show branch: the park finish and the
    --     explicit exits return early below, leaving the flag stale - a
    --     book later opened from History then closed against the previous
    --     book's TRUE and hijacked the return home.
    local opened_here = _live_widget and _live_widget._opened_book or false
    if _live_widget then _live_widget._opened_book = false end
    if not showing then
        -- The book was opened from the RAW FileManager (the shelf was not
        -- parked underneath) and is closing back to the home view. No
        -- takeover announcement is made, so onShow's positive gate keeps
        -- the FileManager in charge (#110 intent).
        return
    end
    -- Hot parking: an explicit "Close Bookshelf" / File-browser exit from
    -- a parked shelf (Park.closeShelfToFileManager). That path manages the
    -- shelf widget itself and the destination is the raw FileManager -
    -- skip the re-show and stand the next onShow takeover down, same #110
    -- idiom as the not-showing branch above.
    if require("lib/bookshelf_reader_park").consumeClosingToFM() then
        return
    end
    -- Hot parking: the deferred finish-close is running (the parked book
    -- really closing behind the opaque shelf). It raises and shows the
    -- shelf itself after showFileManager - our re-show here would stack a
    -- duplicate softRefresh/EPDC commit (#35 double flash).
    if require("lib/bookshelf_reader_park").isFinishingClose() then
        return
    end
    -- KOReader is exiting (or restarting): our own onCloseWidget has just
    -- closed the shelf in the CloseWidget cascade from ui:onClose, leaving the
    -- window stack empty - exactly what the main loop needs to quit. Scheduling
    -- the re-show below would resurrect the shelf before the loop's empty-stack
    -- check and keep KOReader alive, turning the user's "Exit" into a silent
    -- "close book" on a hostless shelf. See Park.noteExit for the full ordering
    -- (issue #302).
    if require("lib/bookshelf_reader_park").isExiting() then
        return
    end
    -- _safeShow already scheduled its own show() after the close+showFM
    -- work; skipping ours here avoids a duplicate show()+softRefresh
    -- which would queue an extra EPDC commit (visible as a second
    -- flash on color panels). Pattern adapted from komadorirobin's
    -- fork.
    if _suppress_close_document_show then
        return
    end
    -- "You return to whatever opened the book": the shelf can be ON the
    -- stack yet buried under another home UI (SimpleUI et al bury rather
    -- than close). Stack presence alone therefore over-claims - only
    -- re-show when BOOKSHELF launched this book (_launchReader / unpark
    -- set the flag; KOReader- or other-plugin-initiated opens never do).
    if not opened_here then
        return
    end
    -- Normal path (close-document not via _safeShow, e.g. exit-to-FM
    -- from KOReader's own menu): announce the takeover (so onShow's
    -- synchronous catch can beat the FM paint) and schedule show so
    -- bookshelf reappears on the next tick even if no Show fires.
    --
    -- The file has to be read HERE: CloseDocument fires inside ReaderUI:onClose
    -- before closeDocument() nils self.document, so by the tick below it's gone.
    local closed_file = self.ui and self.ui.document and self.ui.document.file
    -- Hold the shelf through the CloseWidget cascade still to come in this
    -- same ReaderUI:onClose, so the show() below finds it live and warm
    -- rather than rebuilding the page on the close path (issue 422).
    _close_returns_to_shelf = true
    UIManager:scheduleIn(2, function() _close_returns_to_shelf = false end)
    _expect_onshow_takeover = true
    UIManager:scheduleIn(5, function() _expect_onshow_takeover = false end)
    UIManager:nextTick(function()
        -- Not every close route leaves a FileManager underneath the shelf, and
        -- without a host the shelf silently swallows every gesture it doesn't
        -- consume itself - no KOReader menu, no brightness swipes (#302). Spawn
        -- one if this route didn't. No-op on the routes that already did.
        local Park = require("lib/bookshelf_reader_park")
        if Park.ensureFileManager(self.ui, closed_file) then
            -- showFileManager raised the fresh FM above the shelf: splice the
            -- shelf back on top, then warm-show - the same pairing _safeShow
            -- and the park finish use. Hold the suppress flag through the next
            -- tick so the new FM's plugin instance stands its own _takeOver
            -- down instead of queueing a second show + EPDC commit (#35).
            _suppress_close_document_show = true
            self:_raiseInPlace()
            self:show()
            UIManager:nextTick(function()
                _suppress_close_document_show = false
            end)
            return
        end
        -- No FileManager was spawned here because KOReader's own close route
        -- (ReaderUI:onHome > showFileManager) already made one, and it went
        -- ON TOP of the shelf. That used to be harmless: the shelf had been
        -- closed in the CloseWidget cascade, so the show() below cold-created
        -- a replacement and UIManager:show stacked it above the FM. Now that
        -- the shelf survives the close (issue 422), the warm show() adopts a
        -- widget sitting UNDER the file browser and paints nothing the user
        -- can see -- so splice it back on top first, the same pairing the
        -- branch above uses.
        self:_raiseInPlace()
        self:show()
    end)
end

-- KOReader's Exit / Restart broadcast before the host tears itself down (the
-- reader menu's Exit tab, a Dispatcher gesture, DeviceListener). Latch it so
-- onCloseDocument doesn't resurrect the shelf on the way out and the window
-- stack can actually drain - without this, "Exit" from inside a book just
-- closed the book and left the user on the shelf (issue #302).
--
-- Must NOT return true: the host's own handlers (DeviceListener, which is what
-- actually performs the exit) still have to see the event.
function Bookshelf:onExit()
    require("lib/bookshelf_reader_park").noteExit()
    -- A scan stopped by a clean exit did not crash on its book (issue 518).
    pcall(function() require("lib/bookshelf_render_guard").clear() end)
    -- Nor did a start that ends in a clean exit (lib/bookshelf_start_guard).
    pcall(function() require("lib/bookshelf_start_guard").settle() end)
    -- MangaDex downloads run in children of their own: stop them with us.
    local jobs = package.loaded["lib/bookshelf_mangadex_jobs"]
    if jobs then pcall(jobs.shutdown) end
    -- And its databases written, checkpointed and closed.
    local mdx_store = package.loaded["lib/bookshelf_mangadex_store"]
    if mdx_store then pcall(mdx_store.close) end
    -- The book facts and OPDS cache too: close() flushes the facts' pending
    -- writes (flushSoon waits 3 s, and an exit inside that lost them) and
    -- cuts each -wal to nothing, so the next start does not read it back.
    for _i, m in ipairs({ "lib/bookshelf_book_facts_db", "lib/bookshelf_opds_db" }) do
        local db = package.loaded[m]
        if db then pcall(db.close) end
    end
end
Bookshelf.onRestart = Bookshelf.onExit

-- Going to sleep, or powering off: every database is checkpointed and
-- closed, as on exit (a battery that dies asleep loses nothing committed).
-- Each opens again on its next use. Must NOT return true: other handlers
-- still have to see the event.
function Bookshelf:onSuspend()
    local mdx_store = package.loaded["lib/bookshelf_mangadex_store"]
    if mdx_store then pcall(mdx_store.close) end
    for _i, m in ipairs({ "lib/bookshelf_book_facts_db", "lib/bookshelf_opds_db" }) do
        local db = package.loaded[m]
        if db then pcall(db.close) end
    end
end
Bookshelf.onPowerOff = Bookshelf.onSuspend
Bookshelf.onReboot = Bookshelf.onSuspend

-- KOReader broadcasts ShowingReader just before ANY reader spins up (from
-- the shelf, History, Collections, another plugin). If the shelf is on the
-- stack, every repaint between now and the reader's arrival exposes it -
-- e.g. the History menu closing over a parked shelf flashed the shelf for
-- the whole document-load gap. Same suppression as the #172 reader-switch
-- fix, engaged for every reader open; onReaderReady below lifts it, with
-- show()/_raiseInPlace as backstops plus a timed clear for an open that
-- never completes. Suppression only skips REpaints - pixels already on
-- screen stay, so an open from the visible shelf is unaffected.
function Bookshelf:onShowingReader()
    -- A book is opening over the shelf: whatever it does to progress and
    -- read state, the tree underneath is no longer current, so the next
    -- warm show() must run its softRefresh (see _tree_fresh in _rebuild).
    -- The dither hint comes off at the same time, as FileManager:onShowingReader
    -- and ReaderUI:onShowingReader do with theirs: UIManager treats the flag
    -- as viral (a setDirty("all"), or a close that leaves us underneath, tags
    -- the whole queue), so a shelf left flagged paints the book's first page
    -- through our covers' hint. Back on in onCloseDocument, before the
    -- close's full refresh, and on any rebuild or warm show.
    if _live_widget then
        _live_widget._tree_fresh = nil
        _live_widget.dithered = nil
        -- Leaving the shelf for a book: its place is written now, a natural
        -- boundary, not by the nav timer, which would fire in the book.
        if _live_widget._flushNavStateNow then
            pcall(_live_widget._flushNavStateNow, _live_widget)
        end
    end
    if _live_widget and UIManager:isWidgetShown(_live_widget) then
        _live_widget._suppress_transition_paint = true
        UIManager:scheduleIn(10, function()
            if _live_widget then _live_widget._suppress_transition_paint = false end
        end)
    end
    -- The full-screen micro-modules view holds its opening pose the same way
    -- (MicroFullscreen.hold_paint). Only when it is loaded: requiring it here
    -- would load it for every book opened from anywhere.
    local MF = package.loaded["lib/bookshelf_micro_fullscreen"]
    if type(MF) == "table" then
        MF.hold_paint = true
        UIManager:scheduleIn(10, function() MF.hold_paint = nil end)
    end
end

-- New ReaderUI has finished loading after a Reader→Reader switch — the new
-- reader now covers the parked shelf, so lift the issue #172 paint suppression
-- set in onCloseDocument. Fires on the new reader's plugin instance; the shelf
-- widget is the shared singleton, so clearing it here unblocks the eventual
-- return-to-shelf paint when this book is closed.
function Bookshelf:onReaderReady()
    -- A MangaDex download opened, by any route: download ahead (the setting).
    -- After the first page is up, and only for a CBZ with MangaDex on.
    local fp = self.ui and self.ui.document and self.ui.document.file
    if type(fp) == "string" and fp:lower():match("%.cbz$") then
        UIManager:scheduleIn(5, function()
            pcall(function()
                if require("lib/bookshelf_settings_store").read("mangadex_enabled") ~= true then return end
                require("lib/bookshelf_mangadex_source").bookOpened(fp)
            end)
        end)
    end
    local MF = package.loaded["lib/bookshelf_micro_fullscreen"]
    if type(MF) == "table" then MF.hold_paint = nil end
    -- The page-count scan lays books out as the reader does; the status bar's
    -- reserve at the bottom of the page is only knowable from a real reader.
    if self.ui and self.ui.view then
        pcall(function() require("lib/bookshelf_reader_layout").recordFooter(self.ui) end)
    end
    if _live_widget then
        _live_widget._suppress_transition_paint = false
        -- Seamless open (opening-badge path): the reader arrived with a
        -- "ui" refresh instead of the stock "full". One full refresh now
        -- clears any shelf ghosting under the freshly painted page.
        if _live_widget._seamless_open_full_pending then
            _live_widget._seamless_open_full_pending = nil
            UIManager:setDirty("all", "full")
        end
    end
end

-- ---------------------------------------------------------------------------
-- Updates / dev-branch install
-- ---------------------------------------------------------------------------
-- Mirrors bookends's flow (bookends_updater.lua + Bookends:checkForUpdates,
-- editDevBranch, resetToStableRelease, backgroundUpdateCheck). Lets the user
-- bring new bookshelf code onto the device without an SSH push from the
-- laptop — useful when away from the home network.
--
-- Settings written here all use the bookshelf_ prefix on G_reader_settings:
--   bookshelf_dev_branch          — empty for stable, branch name for branch path
--   bookshelf_last_install_source — "release" or "branch:<name>"
--   bookshelf_check_updates       — boolean: silent wake-time check

-- Lazy-required inside each entry point: the updater is menu/wake-time
-- functionality most sessions never reach, so it shouldn't cost plugin
-- load time. require() memoizes, so repeat calls are table lookups.
local function _updater()
    return require("lib/bookshelf_updater")
end

-- Branch-aware update entry: if a dev branch is configured, install that
-- branch's latest tip (no release needed). Otherwise hit the GitHub
-- releases API and offer the latest stable. Both paths share the same
-- download / unpack / restart-prompt pipeline inside Updater.install.
-- checkForUpdates() -- ALWAYS the release check. It used to divert to the dev
-- branch whenever one was set, which quietly broke updating for exactly the
-- users who help test: a branch name typed once (to try a fix) is never
-- cleared, so "Check for updates" stopped checking for releases forever after.
-- The background check ignores dev_branch, so those users were told an update
-- was available and then, on tapping, silently got the old branch reinstalled
-- instead of the release - restoring that branch's version and leaving the
-- notification to reappear on the next check, round and round. Only "Reset to
-- latest stable release" escaped it, because it is the one path that clears
-- dev_branch. Installing a branch has its own row under Developer updates, so
-- the diversion bought nothing.
function Bookshelf:checkForUpdates()
    _updater().check(function()
        self.last_install_source = "release"
        BookshelfSettings.save("last_install_source", "release")
        -- A stable install supersedes the branch the user was testing: leave
        -- dev_branch set and the NEXT "Install branch" row would still offer
        -- it (fine), but last_install_source must not claim a branch. Clearing
        -- the setting here also means a user who updates normally after
        -- testing a branch cannot be left in the old hijacked state.
        if self.dev_branch and self.dev_branch ~= "" then
            self.dev_branch = ""
            BookshelfSettings.save("dev_branch", "")
        end
        G_reader_settings:flush()
    end)
end

-- Install the tip of the configured dev branch. Reached ONLY from the
-- Developer updates row that names the branch, never from "Check for
-- updates" (see above).
function Bookshelf:installDevBranch()
    local branch = self.dev_branch
    if not branch or branch == "" then
        -- The row that calls this shows "Check for updates" when no branch is
        -- set, so fall back to the release check rather than doing nothing.
        return self:checkForUpdates()
    end
    _updater().installBranch(branch, function()
        self.last_install_source = "branch:" .. branch
        BookshelfSettings.save("last_install_source", self.last_install_source)
        G_reader_settings:flush()
    end)
end

-- Open a single-line dialog to set / change / clear the dev branch.
function Bookshelf:editDevBranch(touchmenu_instance)
    local InputDialog = require("ui/widget/inputdialog")
    local dlg
    dlg = InputDialog:new{
        title       = _("Development branch"),
        input       = self.dev_branch or "",
        input_hint  = _("Branch name (leave empty for stable)"),
        buttons = {{
            {
                text     = _("Cancel"),
                id       = "close",
                callback = function() UIManager:close(dlg) end,
            },
            {
                text             = _("Save"),
                is_enter_default = true,
                callback         = function()
                    local raw = dlg:getInputText() or ""
                    local trimmed = raw:gsub("^%s+", ""):gsub("%s+$", "")
                    self.dev_branch = trimmed
                    BookshelfSettings.save("dev_branch", trimmed)
                    G_reader_settings:flush()
                    UIManager:close(dlg)
                    if touchmenu_instance and touchmenu_instance.updateItems then
                        touchmenu_instance:updateItems()
                    end
                end,
            },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

-- Trigger a full BIM metadata scan of the library directory. Uses
-- extractBooksInDirectory which provides interactive progress dialogs and
-- handles recursive/refresh/prune choices. After completion, invalidates
-- Repo's caches so the next Bookshelf open picks up the fresh data.
function Bookshelf:scanAllMetadata()
    local ok, BIM = pcall(require, "bookinfomanager")
    if not ok or not BIM or type(BIM.extractBooksInDirectory) ~= "function" then
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{
            text    = _("Book metadata scanner not available.\nInstall the CoverBrowser plugin to enable it."),
            timeout = 4,
        })
        return
    end
    local home = require("lib/bookshelf_home_dir").get() or "/"
    -- BIM:extractBooksInDirectory uses Trapper:confirm for four prompts
    -- in fixed order: Continue / Recursive / Refresh / Prune. We don't
    -- need to ask the user about the first two — they already chose
    -- this menu item (= Continue), and we always want to recurse into
    -- subdirectories under home_dir (= Here and under). So we
    -- auto-answer the first two and let the user respond to the
    -- meaningful Refresh and Prune prompts.
    --
    -- Trapper:confirm requires running inside a coroutine started by
    -- Trapper:wrap — otherwise it silently returns true for EVERY
    -- prompt. That's how the first run of this menu item silently
    -- enabled "Refresh existing", which combined with INSERT OR
    -- REPLACE wiped all has_cover / cover_bb rows.
    --
    -- cover_specs MUST be supplied even if the user only wants a
    -- metadata pass: with cover_specs = nil and Refresh = true, every
    -- existing row's cover columns get replaced with NULLs. Hero card
    -- covers are ~30% of screen width × 1.5 aspect — match those.
    local Screen  = require("device").screen
    local Trapper = require("ui/trapper")
    local hero_w  = math.floor(Screen:getWidth() * 0.30)
    local hero_h  = math.floor(hero_w * 1.5)
    Trapper:wrap(function()
        local original_confirm = Trapper.confirm
        local prompt_idx = 0
        Trapper.confirm = function(self, text, cancel_text, ok_text)
            prompt_idx = prompt_idx + 1
            -- 1: "This will extract metadata…" → Continue
            -- 2: "Also extract from subdirectories?" → Here and under
            if prompt_idx <= 2 then return true end
            -- 3: Refresh, 4: Prune — pass through to the user.
            return original_confirm(self, text, cancel_text, ok_text)
        end
        -- KOReader's scanner passes ngettext a nil count when not
        -- refreshing, which throws in French and other languages.
        local unguard = require("lib/bookshelf_plural_guard").guard(require("gettext"))
        local ok, err = pcall(BIM.extractBooksInDirectory, BIM, home, {
            max_cover_w = hero_w,
            max_cover_h = hero_h,
        })
        unguard()
        Trapper.confirm = original_confirm
        if not ok then error(err) end
        local Repo = require("lib/bookshelf_book_repository")
        Repo.invalidateWalkCache()
        -- Read the new rows now: the rows in memory are from before the
        -- scan, so its new books would have no series until the background
        -- refresh (issue 581).
        if Repo.reloadLightMeta then Repo.reloadLightMeta() end
        -- Also drop per-chip book-list caches so the next tab render
        -- re-reads from the fresh BIM data rather than the pre-scan
        -- cached order. Without this the user has to switch tabs to
        -- see the newly-populated authors/series come through.
        if Repo.invalidateBookCache then
            Repo.invalidateBookCache("scanAllMetadata")
        end
    end)
end

-- scanPageCounts() — bulk page-count extraction for books that have never
-- been opened (the spine shelf's widths come from page counts, and an
-- unopened reflowable has none until KOReader renders it). Each candidate
-- is opened and rendered IN A SUBPROCESS (Trapper:dismissableRunInSubprocess,
-- the same isolation BIM's extraction uses): a book that crashes the engine
-- kills its own fork, not KOReader, and the progress dialog's dismiss
-- cancels the pass between books. Counts land in the spine shelf's
-- persisted progress table -- deliberately NOT in a sidecar, because
-- creating one marks the book as opened. A rendered count is laid out at the
-- reader's own global settings (lib/bookshelf_reader_layout), so it is close
-- to the count the reader will show, and is shown ("user"). Publisher and
-- Hardcover counts are print pages and are shown too ("print").
-- opts (from lib/bookshelf_page_count_dialog): which sources to use --
-- publisher / hardcover / render, each on unless false -- and recount, which
-- counts every book again instead of only those without a trusted count.
function Bookshelf:scanPageCounts(opts)
    opts = opts or {}
    local Repo       = require("lib/bookshelf_book_repository")
    local SpineShelf = require("lib/bookshelf_spine_shelf")
    local Trapper    = require("ui/trapper")
    local T          = require("ffi/util").template
    local InfoMessage = require("ui/widget/infomessage")

    -- Classify the library up front (user spec, in priority order):
    --   skip   books that already have a count this scan trusts: a prior
    --          scan ("print", "user", "calibre" or "filename") or stable page
    --          numbers,
    --   probe  the rest, through the sources the dialog left ticked, in its
    --          order: publisher page list, Hardcover, render, a Calibre
    --          column, then a p(N) file name. The first that answers wins.
    -- An opened book's own count (KOReader's, from its sidecar) is a count:
    -- "Only books without a page count" skips it (573), though it follows
    -- that book's font where the scan's counts share one layout (issue 387,
    -- SpineShelf.thicknessPages). Recount all probes it; its sidecar, and so
    -- its %pages, are left alone either way.
    -- A count from an older scan ("scan", untagged on a never-opened book,
    -- or "layout": a render at crengine's own defaults, 3-4x short of what
    -- the reader shows) is not shown, so those books are counted again.
    -- Classified inside the job (classify, below), a sidecar read per opened
    -- book, so the shelf answers taps from the first moment instead of
    -- freezing before the status line even appears.
    -- opts.paths scopes the scan to one folder or stack's books (issue 459).
    local fps = opts.paths or (Repo.getAllFilepaths and Repo.getAllFilepaths()) or {}
    local skipped = 0
    local todo = {}

    -- Report names: the light record's title when the batch knows the
    -- book (one map hit), else the de-extensioned filename.
    local function nameFor(fp)
        local rec = Repo.lightMetaFor and Repo.lightMetaFor(fp)
        if rec and type(rec.title) == "string" and rec.title ~= "" then
            return rec.title
        end
        return (fp:match("([^/]+)$") or fp):gsub("%.[^%.]+$", "")
    end

    -- persist(fp, pages, tag): the count lands in bookshelf's own facts
    -- store, tagged "print" or "user" (both served library-wide through
    -- readProgress's fallback) -- and nowhere else. It used to be written into
    -- a sidecar as KOReader's own pagemap_doc_pages too, and to read each
    -- book's sidecar for its status first: main-process work per book that
    -- kept the shelf from answering taps, for a count the store already
    -- serves everywhere it is shown.
    local function persist(fp, pages, tag)
        SpineShelf.persistPages(fp, pages, tag)
    end

    local report = {
        skipped   = skipped,
        filename  = {},
        calibre   = {},
        publisher = {},
        hardcover = {},
        stable    = {},
        rendered  = {},
        failed    = {},
    }

    local function showReport()
        SpineShelf.flushPersist()
        Repo.invalidateProgressCache()
        local ok_tok, Tokens = pcall(require, "lib/bookshelf_tokens")
        if not (ok_tok and Tokens and Tokens.pageCountReportHtml) then return end
        local Screen = require("device").screen
        UIManager:show(require("lib/bookshelf_reviews_modal"):new{
            title     = _("Page count report"),
            html_body = Tokens.pageCountReportHtml(report),
            width  = math.floor(Screen:getWidth() * 0.92),
            height = math.floor(Screen:getHeight() * 0.86),
        })
    end

    -- Progress shows in the shelf's own status line, which leaves the shelf
    -- usable: only its Stop stops the scan (Trapper's own message took a tap
    -- ANYWHERE as cancel, so the scan never really ran in the background).
    local Progress = require("lib/bookshelf_scan_progress")
    if Progress.active() then
        UIManager:show(InfoMessage:new{
            text = _("Page counts are already being extracted."), timeout = 3 })
        return
    end
    -- Hand control back to UIManager for a moment, so the shelf keeps
    -- answering taps and the status line can repaint.
    local function breathe(sec)
        local co = coroutine.running()
        UIManager:scheduleIn(sec or 0, function() coroutine.resume(co) end)
        coroutine.yield()
    end
    -- The Hardcover pass runs in this process (a table lookup and a store
    -- write per book, no file reads): breathe whenever SLICE_S of it has gone
    -- by, so a large linked library cannot hold the shelf up either.
    local SLICE_S = 0.05
    local _gettime_slice = require("lib/bookshelf_gettime")
    local slice_start = _gettime_slice()
    local function maybeBreathe()
        if _gettime_slice() - slice_start < SLICE_S then return end
        breathe()
        slice_start = _gettime_slice()
    end
    local function finish()
        Progress.finish()
        showReport()
    end
    -- "Counting pages in book 30 of 41": the line has no room for the book's
    -- title as well, so it says what is being done instead.
    local function scanTitle(i, n)
        return T(_("Counting pages in book %1 of %2"), i, n)
    end
    -- One bar for the whole scan. The fast passes (publisher pages,
    -- Hardcover) take its first tenth when books are rendered after them --
    -- they are seconds against minutes -- and all of it when not. They show
    -- no book count: it would run to the total and then start again for the
    -- render, which read as two progress bars (device report).
    local FAST_SHARE = (opts.render == false) and 1 or 0.1
    local function fastFraction(f) return FAST_SHARE * f end
    local function renderFraction(f) return FAST_SHARE + (1 - FAST_SHARE) * f end
    local function lookupTitle() return _("Looking up page numbers\xe2\x80\xa6") end
    -- Before it, a book whose pages turn (Progress.BOOK_ICONS).

    local function classify()
        -- Each book's facts read in blocks rather than one cold lookup a book
        -- (a quarter of the database time; audit 2026-12-20), a block at a
        -- time so a slice between breaths stays short on a large library.
        local okF, Facts = pcall(require, "lib/bookshelf_book_facts_db")
        local BLOCK = 500
        for i, fp in ipairs(fps) do
            if okF and Facts.prefetch and i % BLOCK == 1 then
                local block = {}
                for k = i, math.min(i + BLOCK - 1, #fps) do block[#block + 1] = fps[k] end
                pcall(Facts.prefetch, block)
            end
            maybeBreathe()
            local fn = Repo.pageCountFromFilename
                       and Repo.pageCountFromFilename(fp)
            local pp, _ps, _known, psrc, opened = SpineShelf.cachedProgress(fp)
            local _p, _s, _r, pc, _pn, pc_src = Repo.readProgress(fp)
            -- The spine plan used to store a p(N) book's marker as "stable",
            -- as though it were the book's own page numbers; such a row is
            -- the file name's count, and one the reader may be replacing.
            local echo = fn and psrc == "stable" and pp == fn and pc_src ~= "stable"
            -- A p(N) marker is no longer a reason to skip a book: it is one
            -- source among the others, tried in the dialog's order, and a
            -- reader who unticked it wants the other sources to replace it.
            local trusted = not opts.recount and not echo
                            and (psrc == "print" or psrc == "user" or psrc == "calibre"
                                 or psrc == "filename" or psrc == "stable"
                                 or pc_src == "stable"
                                 -- A count from opening the book (KOReader's
                                 -- own, in the sidecar) is a count: "Only
                                 -- books without a page count" leaves it be
                                 -- (573). Recount all still replaces it.
                                 or psrc == "render"
                                 or (pc_src == "render" and (tonumber(pc) or 0) > 0))
            if trusted then
                skipped = skipped + 1
            else
                todo[#todo + 1] = fp
            end
        end
    end

    -- A Lua error mid-scan must still end the job, or the status line would
    -- show its progress until KOReader restarts.
    -- holdAwake(on): a scan runs for minutes, and the device suspended in the
    -- middle of one (issue 459's crash.log). AutoSuspend reads
    -- PluginShare.pause_auto_suspend, not UIManager's standby count, so both
    -- are held; the flag's earlier value (Keep-alive may have set it) comes
    -- back. Idempotent both ways, so a wait can let go and take it again.
    local held_prev
    local function holdAwake(on)
        local ok_ps, PluginShare = pcall(require, "pluginshare")
        if on and held_prev == nil then
            held_prev = (ok_ps and PluginShare.pause_auto_suspend) and true or false
            if ok_ps then PluginShare.pause_auto_suspend = true end
            pcall(function() UIManager:preventStandby() end)
        elseif not on and held_prev ~= nil then
            if ok_ps then PluginShare.pause_auto_suspend = held_prev end
            held_prev = nil
            pcall(function() UIManager:allowStandby() end)
        end
    end

    Trapper:wrap(function()
    -- Every exit below comes back through here.
    holdAwake(true)
    local ok_run, err_run = xpcall(function()
        local job = Progress.begin{
            title  = lookupTitle(),
            icons  = Progress.BOOK_ICONS,
            shelf = function() return _live_widget end,
        }
        classify()
        report.skipped = skipped
        if #todo == 0 then
            Progress.finish()
            UIManager:show(InfoMessage:new{
                text    = _("Every book already has a page count."),
                timeout = 3,
            })
            return
        end
        -- Phase A: publisher page numbers straight from each EPUB's zip
        -- (bookshelf_pagemap_probe) -- the truest count there is, and
        -- milliseconds per book. Stop in the status line cancels.
        report.cancelled = false
        -- With KOReader's Characters per page default set to override
        -- publisher page numbers, a book's own list is not the count it will
        -- show: the render pass counts it the way KOReader will instead.
        local ok_lay, Lay = pcall(require, "lib/bookshelf_reader_layout")
        local cpp_overrides = ok_lay and Lay.charsPerPage and Lay.charsPerPage()
                              and Lay.overridesPublisher() and opts.render ~= false
        if opts.publisher ~= false and not cpp_overrides then
            -- In forked batches, like the render pass: the zip reads leave
            -- the main process, so the shelf keeps answering taps (device
            -- report: swipes queued until this pass finished), and the
            -- libarchive memory that used to need a full collect every 25
            -- books (issue 388: +69MB over 249 EPUBs without) goes back to
            -- the system when each child exits. A batch is one line of
            -- output per book, the count or nothing.
            local BATCH = 40
            local rest = {}
            local i = 1
            while i <= #todo do
                local batch = {}
                for k = i, math.min(i + BATCH - 1, #todo) do batch[#batch + 1] = todo[k] end
                if job.stopped then report.cancelled = true end
                if report.cancelled then
                    for _k, fp in ipairs(batch) do rest[#rest + 1] = fp end
                else
                    Progress.update{
                        title = lookupTitle(),
                        fraction = fastFraction((i - 1) / #todo),
                    }
                    job.in_run = true
                    local completed, out = Trapper:dismissableRunInSubprocess(function()
                        local ok_p, Probe = pcall(require, "lib/bookshelf_pagemap_probe")
                        local lines = {}
                        for k, fp in ipairs(batch) do
                            local ok_n, n = false, nil
                            if ok_p and Probe then ok_n, n = pcall(Probe.publisherPages, fp) end
                            lines[k] = (ok_n and tonumber(n) and n > 0) and tostring(n) or ""
                        end
                        return table.concat(lines, "\n") .. "\n"
                    end, job, true)
                    job.in_run = false
                    if not completed then
                        -- Stopped, or the fork failed: these books are not
                        -- counted, and a failed fork ends the pass.
                        report.cancelled = true
                        if not job.stopped then report.could_not_start = true end
                        for _k, fp in ipairs(batch) do rest[#rest + 1] = fp end
                    else
                        local k = 0
                        for line in (out or ""):gmatch("([^\n]*)\n") do
                            k = k + 1
                            local fp, n = batch[k], tonumber(line)
                            if fp and n and n > 0 then
                                persist(fp, n, "print")
                                report.publisher[#report.publisher + 1] =
                                    { name = nameFor(fp), pages = n }
                            elseif fp then
                                rest[#rest + 1] = fp
                            end
                        end
                        -- A short answer leaves the rest uncounted, not lost.
                        for j = k + 1, #batch do rest[#rest + 1] = batch[j] end
                    end
                end
                i = i + BATCH
            end
            todo = rest
        end
        -- Phase B: Hardcover-linked books carry their matched edition's
        -- page count in the plugin's own settings -- one local read for
        -- the whole library (user insight).
        if not report.cancelled and opts.hardcover ~= false then
            pcall(function()
                local HC = require("lib/bookshelf_hardcover")
                if not (HC and HC.linkedPages) then return end
                local linked = HC.linkedPages()
                if not next(linked) then return end
                local rest = {}
                for _i, fp in ipairs(todo) do
                    maybeBreathe()
                    if job.stopped then report.cancelled = true end
                    if linked[fp] and not report.cancelled then
                        persist(fp, linked[fp], "print")
                        report.hardcover[#report.hardcover + 1] =
                            { name = nameFor(fp), pages = linked[fp] }
                    else
                        rest[#rest + 1] = fp
                    end
                end
                todo = rest
            end)
        end
        -- Last of the sources: a p(N) marker in the file name, when the
        -- reader keeps it. The lowest priority (maintainer): often Calibre's
        -- estimate, so it answers only for books nothing else counted -- all
        -- that is left when the render is off, and the renders that failed
        -- when it is on. A string match per book, in this process.
        -- filenamePass(list) -> the books it could not count.
        -- Next to last: a Calibre custom column (issue 405), when the dialog
        -- found one and the reader kept it. Often an estimate too (the Count
        -- Pages plugin's), so it sits with the file name below the render. A
        -- table lookup per book, in this process.
        -- calibrePass(list) -> the books it could not count.
        local function calibrePass(list)
            if report.cancelled or not opts.calibre then return list end
            local rest = {}
            for _i, fp in ipairs(list) do
                maybeBreathe()
                if job.stopped then report.cancelled = true end
                local n = not report.cancelled and Repo.calibrePagesFor
                          and Repo.calibrePagesFor(fp, opts.calibre)
                if n then
                    persist(fp, n, "calibre")
                    report.calibre[#report.calibre + 1] = { name = nameFor(fp), pages = n }
                else
                    rest[#rest + 1] = fp
                end
            end
            return rest
        end
        local function filenamePass(list)
            if report.cancelled or opts.filename == false then return list end
            local rest = {}
            for _i, fp in ipairs(list) do
                maybeBreathe()
                if job.stopped then report.cancelled = true end
                local n = not report.cancelled and Repo.pageCountFromFilename
                          and Repo.pageCountFromFilename(fp)
                if n and n > 0 then
                    persist(fp, n, "filename")
                    report.filename[#report.filename + 1] = nameFor(fp)
                else
                    rest[#rest + 1] = fp
                end
            end
            return rest
        end
        SpineShelf.flushPersist()
        -- The slow pass was chosen (or not) in the dialog, before any of this.
        if report.cancelled or #todo == 0 or opts.render == false then
            todo = filenamePass(calibrePass(todo))
            SpineShelf.flushPersist()
            report.remaining = #todo
            finish()
            return
        end

        -- Phase C: everything still unknown gets opened and paginated by
        -- the reading engine, one subprocess per book (a crashing book
        -- kills its fork, not KOReader; Stop cancels between books).
        local processed = 0
        local failed = {}
        local _gettime = require("lib/bookshelf_gettime")
        -- A book that took KOReader down with it last time is not rendered
        -- again while the file is unchanged (issue 518): it is reported as
        -- not counted instead, after the other sources have had their try.
        local Guard = require("lib/bookshelf_render_guard")
        local crashed = Guard.takeCrashed(BookshelfSettings)
        if crashed then
            logger.warn("bookshelf: page count render skips a book that stopped KOReader last time:", crashed)
        end
        local skip_list = BookshelfSettings.read(Guard.SETTING)
        -- Every subprocess below is a fork of this one, so it needs room.
        -- The passes above hand their C allocations back only on a full
        -- collect; without this the first fork on a large library can fail
        -- outright, and a failed fork is indistinguishable from the reader
        -- dismissing the book (issue 388).
        collectgarbage("collect")
        for i, fp in ipairs(todo) do
            -- Not while a book is open: each render is seconds of CPU the
            -- reader would feel. A parked reader (under the shelf) is fine.
            -- The reader's session is not the scan's to keep awake.
            if Progress.reading() then
                holdAwake(false)
                while Progress.reading() and not job.stopped do breathe(2) end
                holdAwake(true)
            end
            if job.stopped then
                report.cancelled = true
                break
            end
            if Guard.skipped(BookshelfSettings, fp, skip_list) then
                failed[#failed + 1] = fp
                processed = i
            else
                Progress.update{
                    title  = scanTitle(i, #todo),
                    fraction = renderFraction((i - 1) / #todo),
                    force  = true,
                }
                -- Up to one retry per book: Trapper answers a fork that never
                -- started exactly as it answers a dismissal, and a fork can fail
                -- once on a device short of memory and then start.
                local completed, pages_s
                local elapsed = 0
                -- At info level, before the fork: a scan that stalls on one book
                -- leaves that book as the last line of crash.log (issue 459's
                -- log named nothing).
                logger.info(string.format("bookshelf: page count render %d/%d: %s", i, #todo, fp))
                Guard.mark(fp)
                for attempt = 1, 2 do
                    local t0 = _gettime()
                    job.in_run = true
                    completed, pages_s = Trapper:dismissableRunInSubprocess(
                    function()
                        -- This child, not KOReader, is what runs out of memory.
                        local G = require("lib/bookshelf_render_guard")
                        local ok_g, headroom, avail = pcall(G.childLimits)
                        if not ok_g then headroom, avail = nil, nil end
                        -- And a book that never finishes ends with its child.
                        G.childDeadline()
                        local ok_pc, pc = pcall(function()
                            local DocumentRegistry = require("document/documentregistry")
                            -- Without the two full collections openDocument
                            -- forces: ~1.2 s a book here for nothing.
                            local doc = G.withoutForcedCollect(function()
                                return DocumentRegistry:openDocument(fp)
                            end)
                            if not doc then return nil end
                            -- The reader's own layout, not crengine's defaults:
                            -- the count is shown as the book's page count. Its
                            -- settings go in before the load, as the reader's do.
                            local ok_l, Layout = pcall(require, "lib/bookshelf_reader_layout")
                            if ok_l then pcall(Layout.beforeLoad, doc) end
                            if doc.loadDocument then doc:loadDocument() end
                            if ok_l then pcall(Layout.afterLoad, doc) end
                            if doc.render then doc:render() end
                            local n = doc:getPageCount()
                            -- KOReader's Characters per page default, when it
                            -- applies to this book: the count it will show on
                            -- the first open.
                            local sp
                            if ok_l and Layout.stablePages then
                                local ok_s, v = pcall(Layout.stablePages, doc)
                                if ok_s then sp = v end
                            end
                            pcall(function() doc:close() end)
                            return ok_l and Layout.countLine(n, sp) or n
                        end)
                        if ok_pc and pc ~= nil and require("lib/bookshelf_reader_layout").readCountLine(tostring(pc)) then
                            return tostring(pc)
                        end
                        -- No count: why, for the log (not a number, so the
                        -- parent takes it as a failure).
                        return "!" .. G.failureNote(ok_pc and "no count" or pc, headroom, avail)
                    end,
                    job, true)
                    job.in_run = false
                    elapsed = _gettime() - t0
                    if completed or job.stopped or elapsed > 1.0 then break end
                end
                if not completed then
                    report.cancelled = true
                    -- Only Stop dismisses the job, so an incomplete run without
                    -- it is the fork failing (issue 388), not the reader.
                    if not job.stopped then report.could_not_start = true end
                    break
                end
                processed = i
                logger.info(string.format("bookshelf: page count render %d/%d took %.1fs", i, #todo, elapsed))
                local pages, stable = require("lib/bookshelf_reader_layout").readCountLine(pages_s)
                if pages and stable then
                    -- Characters per page: layout-free like a publisher
                    -- count, and the number the book will show once opened.
                    persist(fp, pages, "print")
                    report.stable[#report.stable + 1] =
                        { name = nameFor(fp), pages = pages }
                elseif pages and pages > 0 then
                    -- A render count is layout-derived, not publisher truth:
                    -- it stays out of sidecars (persist() only writes those
                    -- for publisher counts).
                    persist(fp, pages, "user")
                    report.rendered[#report.rendered + 1] =
                        { name = nameFor(fp), pages = pages }
                elseif Guard.timedOut(elapsed) then
                    -- The deadline ended it. The same file would hold the
                    -- next scan just as long, so it is not tried again.
                    failed[#failed + 1] = fp
                    Guard.skip(BookshelfSettings, fp)
                    logger.warn(string.format(
                        "bookshelf: page count render gave up after %.0fs, skipped from now on: %s", elapsed, fp))
                else
                    failed[#failed + 1] = fp
                    logger.warn("bookshelf: page count render failed:", fp,
                        type(pages_s) == "string" and pages_s:match("^!(.*)") or tostring(pages_s))
                end
                -- Flush every few books: a mid-scan crash or battery death
                -- should not cost the finished work.
                if (#report.rendered + #report.stable) % 10 == 0 then SpineShelf.flushPersist() end
            end
        end
        Guard.clear()
        report.remaining = #todo - processed
        -- A book the render could not lay out may still have a file name
        -- to go by; only what that leaves is reported as failed.
        for _i, fp in ipairs(filenamePass(calibrePass(failed))) do
            report.failed[#report.failed + 1] = nameFor(fp)
        end
        SpineShelf.flushPersist()
        finish()
    end, debug.traceback)
    if not ok_run then
        pcall(function() require("lib/bookshelf_render_guard").clear() end)
        require("logger").warn("bookshelf: page count scan failed:", err_run)
        Progress.finish()
    end
    holdAwake(false)
    end)
end

-- refreshHardcoverDetails() — re-fetch cached enrichment for every linked
-- book, one paced query per book (Hardcover's ~60/min limit). Reached from
-- Manage Hardcover data and from the one-time post-upgrade notice (the
-- pre-v5 cache could hold narrators/translators in the author field; the
-- role filter only applies to fresh fetches). Cancellable via the progress
-- message; same armed-dismiss guard as the settings module's paced scans
-- (the launching tap can bleed onto the fresh message).
function Bookshelf:refreshHardcoverDetails(online)
    -- Connected first: offers Wi-Fi when off, and comes back here once it
    -- is up; declined, nothing runs.
    if not online then
        local ok_hc0, HC = pcall(require, "lib/bookshelf_hardcover")
        if ok_hc0 and HC and HC.whenOnline then
            return HC.whenOnline(function() self:refreshHardcoverDetails(true) end)
        end
    end
    local InfoMessage = require("ui/widget/infomessage")
    local T = require("ffi/util").template
    local ok_hc, Hardcover = pcall(require, "lib/bookshelf_hardcover")
    if not ok_hc or not Hardcover
            or not (Hardcover.isAvailable and Hardcover.isAvailable()) then
        UIManager:show(InfoMessage:new{
            text = _("Not connected to Hardcover"), timeout = 3 })
        return
    end
    local files = Hardcover.linkedFiles and Hardcover.linkedFiles() or {}
    if #files == 0 then
        UIManager:show(InfoMessage:new{
            text = _("No linked books to refresh"), timeout = 3 })
        return
    end
    local st = { i = 0, refreshed = 0, errors = 0, cancelled = false }
    local armed = false
    UIManager:scheduleIn(0.6, function() armed = true end)
    local info
    local function closeInfo()
        if info then
            info.dismiss_callback = nil
            UIManager:close(info)
            info = nil
        end
    end
    local function refresh()
        closeInfo()
        info = InfoMessage:new{
            text = T(_("Refreshing Hardcover details\xe2\x80\xa6 %1 of %2"),
                     st.i, #files),
            dismiss_callback = function()
                if armed then st.cancelled = true end
            end,
        }
        UIManager:show(info)
    end
    -- A paced multi-minute scan must hold the device awake: without this
    -- the screensaver cut in at scan end and the reader woke to an
    -- apparently unchanged shelf (device report).
    pcall(function() UIManager:preventStandby() end)
    local step
    step = function()
        if st.cancelled or st.i >= #files then
            closeInfo()
            pcall(function() UIManager:allowStandby() end)
            pcall(function()
                local Repo = require("lib/bookshelf_book_repository")
                Repo.invalidateLightMeta()
                Repo.invalidateBookCache("hardcover-details-refresh")
            end)
            -- The refreshed metadata must reach the SCREEN, not just the
            -- caches: rebuild the live shelf (its own fetch cache first --
            -- the 30s TTL would happily serve the stale page back).
            pcall(function()
                if _live_widget and UIManager:isWidgetShown(_live_widget) then
                    _live_widget._spine_fetch_cache = nil
                    _live_widget:_rebuild()
                    UIManager:setDirty(_live_widget, "ui")
                end
            end)
            UIManager:show(InfoMessage:new{
                text = T(_("Hardcover details refreshed for %1 of %2 linked books."),
                         st.refreshed, #files),
                timeout = 4,
            })
            return
        end
        st.i = st.i + 1
        local ok = pcall(Hardcover.refreshBook, { filepath = files[st.i] }, {})
        if ok then st.refreshed = st.refreshed + 1
        else st.errors = st.errors + 1 end
        refresh()
        UIManager:scheduleIn(1.2, step)
    end
    refresh()
    UIManager:nextTick(step)
end

-- Clear dev branch + install latest stable release. Used when escaping a
-- broken branch back to a known-good release.
function Bookshelf:resetToStableRelease()
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("This will clear the development branch setting and install the latest stable release of Bookshelf, then restart KOReader. Continue?"),
        ok_text = _("Reset"),
        ok_callback = function()
            self.dev_branch = ""
            BookshelfSettings.save("dev_branch", "")
            G_reader_settings:flush()
            _updater().installLatestStable(function()
                self.last_install_source = "release"
                BookshelfSettings.save("last_install_source", "release")
                G_reader_settings:flush()
            end)
        end,
    })
end

-- Silent background poll: checks at most once an hour, only when the user
-- has opted in via "Notify on wake when update available". Surfaces a
-- short notification if a newer release tag is found.
function Bookshelf:backgroundUpdateCheck()
    if not self.check_updates then return end
    _updater().checkBackground(function(ver)
        local Notification = require("ui/widget/notification")
        Notification:notify(_("Bookshelf update available: v") .. ver,
            Notification.SOURCE_ALWAYS_SHOW)
    end)
end

-- Wake-from-sleep also fires backgroundUpdateCheck, mirroring bookends.
-- The Updater's 1-hour internal cache prevents wake-spam.
function Bookshelf:onResume()
    self:_repaintAfterWake()
    self:backgroundUpdateCheck()
end

-- Some Kindles use a lighter "standby" mode that broadcasts
-- LeaveStandby instead of Resume on wake. Hook both so the screensaver
-- pixels can't linger on top of the home regardless of which path the
-- device took.
function Bookshelf:onLeaveStandby()
    self:_repaintAfterWake()
end

-- NetworkConnected / NetworkDisconnected are broadcast by NetworkMgr
-- on every Wi-Fi state change (manager.lua:68/95/372). Some home-
-- replacement plugins react to these by re-showing their own
-- homescreen widget on top of bookshelf -- see
-- _evictHomescreenOverlay below for the full pattern. Issue #77.
-- ─── Keeping the in-reader status line current ─────────────────────────────
--
-- The strip is a ReaderView view module, so it repaints when ReaderView
-- repaints and at no other time. Changing the frontlight does not repaint the
-- reader, so the line kept its last-painted pixels until the next page turn -
-- reported on a PW5, where bookends' equivalent token updated immediately.
--
-- The shelf has always handled this: BookshelfWidget:onFrontlightStateChanged
-- invalidates the device-state cache and asks for a repaint. None of it ran
-- here, because there is no BookshelfWidget in the reader - the strip calls
-- BookshelfWidget.deviceState() as a plain function. The plugin IS a ReaderUI
-- module and does receive these events, so the handlers belong here.
--
-- Both halves are needed. Asking for a repaint alone would re-render from the
-- 5s device-state cache and paint the value we were trying to replace;
-- invalidating alone would leave nothing to trigger the paint.
local READER_STATUS_TOKENS = {
    -- Wider than the shelf's FRONTLIGHT_TOKENS, which lists only
    -- light/light_icon/warmth. The match is on a token boundary, so "%light"
    -- does not match "%light_pct" - a line using only the percentage would
    -- never have refreshed. Same reasoning for the warmth and battery pairs.
    frontlight = { "light", "light_icon", "light_pct",
                   "warmth", "warmth_pct", "warmth_icon" },
    battery    = { "batt", "batt_icon", "charging" },
    wifi       = { "wifi", "wifi_icon", "connected" },
    nightmode  = { "nightmode" },
}

--- Repaint the strip iff it is showing and its line names one of `tokens`.
---
--- Debounced, and 0.3s is not arbitrary: third-party patches of the
--- 2-dim-during-refresh kind call setIntensity() from inside their own refresh
--- hook, which broadcasts FrontlightStateChanged, which would schedule another
--- refresh here, which the patch dims again. The debounce coalesces the
--- patch's dim/restore pair so any repaint we do schedule lands outside its
--- window. The shelf and bookends both use the same figure for the same
--- reason.
function Bookshelf:_refreshReaderStatus(tokens, debounce)
    -- Not registered means nothing is on screen to refresh.
    if not self._reader_status then return end
    local ok, ReaderStatus = pcall(require, "lib/bookshelf_reader_status")
    if not ok or not ReaderStatus then return end
    if not ReaderStatus.usesTokens(tokens) then return end

    if self._reader_status_repaint then
        UIManager:unschedule(self._reader_status_repaint)
    end
    self._reader_status_repaint = function()
        self._reader_status_repaint = nil
        if not (self.ui and self._reader_status) then return end
        -- Invalidated HERE rather than when the event fired: any paint in
        -- between can re-warm the cache from hardware that has not settled
        -- yet, which is the same trap the shelf documents on its own handlers.
        pcall(function()
            require("lib/bookshelf_widget").invalidateDeviceState()
        end)
        -- Region-scoped where we know the band, so a brightness nudge does not
        -- cost a full-screen e-ink update. nil rect means "the whole thing",
        -- which is the right fallback before the first paint.
        UIManager:setDirty(self.ui, "ui", ReaderStatus.bandRect())
    end
    UIManager:scheduleIn(debounce or 0.3, self._reader_status_repaint)
end

-- NOTE: like the rotation/resize handlers above, these must NOT return true -
-- the events drive KOReader's own frontlight, battery and network handling
-- too, so we observe and let them propagate.
function Bookshelf:onFrontlightStateChanged()
    self:_refreshReaderStatus(READER_STATUS_TOKENS.frontlight)
end
function Bookshelf:onCharging()
    self:_refreshReaderStatus(READER_STATUS_TOKENS.battery)
end
function Bookshelf:onNotCharging()
    self:_refreshReaderStatus(READER_STATUS_TOKENS.battery)
end
function Bookshelf:onToggleNightMode()
    self:_refreshReaderStatus(READER_STATUS_TOKENS.nightmode)
end
function Bookshelf:onSetNightMode()
    self:_refreshReaderStatus(READER_STATUS_TOKENS.nightmode)
end

function Bookshelf:onNetworkConnected()
    self:_evictHomescreenOverlay()
    self:_refreshReaderStatus(READER_STATUS_TOKENS.wifi)
end

function Bookshelf:onNetworkDisconnected()
    self:_evictHomescreenOverlay()
    self:_refreshReaderStatus(READER_STATUS_TOKENS.wifi)
end

-- Some home-replacement plugins react to system broadcasts
-- (NetworkConnected, NetworkDisconnected, Resume, LeaveStandby,
-- ReaderUI close → FM re-init, etc.) by closing and re-showing their
-- own homescreen widget. The re-show pushes onto the TOP of the
-- UIManager stack, BURYING bookshelf underneath. The intruder
-- widget is covers_fullscreen, so it intercepts all input and
-- bookshelf becomes unreachable until the user manually toggles it
-- off and on again from the menu. (SimpleUI's _refreshCurrentView
-- -> _navigate("home", ...) flow is the observed-in-the-wild case;
-- the same pattern can come from any plugin that competes for the
-- home-screen slot.)
--
-- When start_with == "bookshelf", any covers_fullscreen widget above
-- us is unwanted -- bookshelf IS the home, and the intruder is
-- dormant placeholder state that doesn't belong on top. Modals
-- (InfoMessage, ConfirmBox, InputDialog, KOReader's TouchMenu, etc.)
-- don't set covers_fullscreen, so they're naturally excluded by the
-- flag check; we only catch widgets that structurally claim to be a
-- home-screen replacement.
--
-- nextTick deferral is required: the offending plugin's handler and
-- ours often fire in the same broadcastEvent dispatch in non-
-- deterministic order. Running inline can hit the stack BEFORE the
-- intruder has been pushed, finding nothing to close. Deferring
-- past the current dispatch guarantees we see the post-cascade
-- state.
--
-- Closing the offending widget is sufficient -- UIManager:close
-- marks its (fullscreen) dimen dirty automatically and uses a nil
-- refresh type (uimanager.lua:1119) so no explicit refresh is
-- enqueued. The natural repaint pass renders bookshelf in its
-- place via incremental refresh. No setDirty / forceRePaint needed
-- (and "full" would cause an unnecessary flash).
--
-- Call sites: network events (onNetworkConnected /
-- onNetworkDisconnected), wake events (folded into
-- _repaintAfterWake which fires on onResume / onLeaveStandby), and
-- the tail of Bookshelf:show() (so every reader-return,
-- toggle-on, and takeover flow gets defense for free). The walk is
-- a cheap no-op when nothing's on top, so the redundancy across
-- multiple trigger paths costs essentially nothing.
--
-- Complements the existing homescreen-overlay cleanup in
-- bookshelf_toggle (main.lua:466-479): that path walks the whole
-- stack and needs the name=="homescreen" filter to avoid closing FM
-- or bookshelf themselves. We walk only above bookshelf, so the
-- index filter already protects the widgets below.
function Bookshelf:_evictHomescreenOverlay()
    UIManager:nextTick(function()
        -- _isShowing() (bookshelf on the stack) is the decoupled "are we the
        -- live home?" test (issue #98) — it replaces the old
        -- start_with=="bookshelf" gate, so the eviction defends bookshelf
        -- whenever it is the home, regardless of the restart setting.
        if not self:_isShowing() then return end
        -- CRITICAL (issue #82): never touch the window stack while a
        -- book is open. _isShowing() is true even when bookshelf is
        -- backgrounded UNDER ReaderUI (it only checks stack presence,
        -- not topmost), and ReaderUI is itself covers_fullscreen and
        -- sits above bookshelf. _repaintAfterWake fires this on wake;
        -- without this guard the loop below closed the active reader,
        -- crashing KOReader on every wake-from-sleep while reading.
        -- Hot parking refinement: a PARKED reader sits BELOW the shelf, and
        -- the walk below only closes name=="homescreen" widgets ABOVE the
        -- shelf, so it cannot touch the reader - keep the eviction (#77
        -- SimpleUI defence) working while parked. The bail stays for an
        -- ACTIVE reader (on top of the shelf), the #82 hazard.
        local ok_rui, ReaderUI = pcall(require, "apps/reader/readerui")
        if ok_rui and ReaderUI and ReaderUI.instance
                and not require("lib/bookshelf_reader_park").isParked() then
            return
        end
        if not UIManager._window_stack then return end
        local bookshelf_idx
        for i, entry in ipairs(UIManager._window_stack) do
            if entry and entry.widget == _live_widget then
                bookshelf_idx = i
                break
            end
        end
        if not bookshelf_idx then return end
        for i = #UIManager._window_stack, bookshelf_idx + 1, -1 do
            local w = UIManager._window_stack[i]
                and UIManager._window_stack[i].widget
            -- Only close home-replacement widgets, identified by the
            -- conventional "homescreen" widget name. covers_fullscreen
            -- ALONE is too broad -- ReaderUI (name "ReaderUI") and the
            -- screensaver are also covers_fullscreen and can legitimately
            -- sit above bookshelf; closing them is exactly the #82 crash.
            -- The name filter is still generic: any home-replacement
            -- plugin that names its fullscreen widget "homescreen"
            -- (SimpleUI's does) is covered, without us having to know
            -- the plugin.
            if w and w.covers_fullscreen and w.name == "homescreen" then
                UIManager:close(w)
            end
        end
    end)
end

-- After wake, the BookshelfWidget (when it's the visible home) needs an
-- explicit setDirty — otherwise the screensaver image sits on the
-- framebuffer until something else triggers a paint. The user's
-- workaround was opening the FM menu (its close fires its own setDirty
-- which incidentally repaints us); now we do it ourselves. "full" forces
-- a panel-wide e-ink refresh which clears any ghost pixels — the right
-- hammer right after wake when the framebuffer state may be stale.
--
-- We also run _evictHomescreenOverlay because wake events trigger the
-- same plugin-refresh cascade as network events: a home-replacement
-- plugin may close and re-show its homescreen widget on top of
-- bookshelf as part of its onResume / onLeaveStandby handler, burying
-- us. The eviction logic is cheap when there's nothing on top
-- (single stack walk), so calling it here is essentially free
-- defence.
function Bookshelf:_repaintAfterWake()
    -- Stay completely inert while a gesture-unlock screensaver is still
    -- showing (Device.screen_saver_lock, set by ScreenSaverLockWidget
    -- when screensaver_delay == "gesture"). In that state KOReader is
    -- waiting for the user's "Exit sleep screen" gesture; bookshelf
    -- repainting over the lock's "waiting for gesture" prompt -- or its
    -- eviction walk touching the stack -- can leave the device stuck,
    -- unable to register the unlock gesture (issue #84, reproducible on
    -- Kindle Oasis with a corner-tap exit gesture + bookshelf as home).
    -- The lock's own onClose does a full panel refresh once the user
    -- finally unlocks, so bookshelf still gets repainted then.
    if require("device").screen_saver_lock then return end
    if self:_isShowing() then
        -- The sleep screen's close puts the shelf's own pixels back
        -- (lib/bookshelf_underlay): then the panel needs a full refresh, not
        -- the shelf a full repaint (~580 ms on a PW5).
        local Underlay = require("lib/bookshelf_underlay")
        if Underlay.covered() then
            -- Still up: its close does it.
        elseif os.time() - (Underlay._last_restore or 0) <= 2 then
            UIManager:setDirty(nil, "full")
        else
            UIManager:setDirty(_live_widget, "full")
        end
    end
    self:_evictHomescreenOverlay()
end

-- KOReader broadcasts BookMetadataChanged when a book's metadata is edited
-- (status / rating / tags / series / authors / cover / etc) from any entry
-- point: the long-press menu on a shelf cover, FileManager's book-info
-- screen, the History panel, the reader's book-info screen. Any of those
-- can shift a book's membership in a status- or filter-driven chip, or
-- reorder it within a sort that depends on the changed field.
--
-- Without this handler, bookshelf's per-chip result caches stay stale --
-- the user has to swipe-down or restart to see the change (issue #40).
-- The prop_updated arg is sometimes nil (broadcast-everything cases),
-- sometimes a single field name, and on some KOReader versions / async paths
-- a table of changed props; we treat every change as potentially
-- membership-affecting since chips can sort or filter on any field.
--
-- Coalescing: a single user action can fire BookMetadataChanged twice
-- (e.g. filemanagerbookinfo close_callback emits one event with the
-- specific prop_updated and a second with nil for the summary-folder
-- side-effect). Cache invalidation is cheap and runs every time; the
-- rebuild is deferred to nextTick and gated by a pending flag so we
-- repaint at most once per user action.
--
-- Hidden-bookshelf case: when bookshelf isn't visible (reader on top, or
-- editing from History over FileManager), invalidating the cache alone
-- isn't enough -- softRefresh's _needsReaderReturnShelfRefresh gate is
-- keyed on chip+sort and doesn't know about metadata edits, so a status
-- change that should re-shuffle membership would be skipped. The flag on
-- the widget forces softRefresh down the heavy path on next return.
function Bookshelf:onBookMetadataChanged(prop_updated)
    local Repo = require("lib/bookshelf_book_repository")
    -- Progress cache also stores summary.status -- drop the whole map.
    -- The event doesn't carry the filepath, so we can't be surgical.
    if Repo.invalidateProgressCache then
        Repo.invalidateProgressCache()
    end
    if Repo.invalidateBookCache then
        -- prop_updated is usually nil or a single field-name string, but some
        -- KOReader versions / async close paths (e.g. exiting a book via a
        -- gesture shortcut) pass a TABLE of changed props; only fold a string
        -- into the reason label, never concatenate a table (issue #164).
        local tag = (type(prop_updated) == "string") and (":" .. prop_updated) or ""
        Repo.invalidateBookCache("BookMetadataChanged" .. tag)
    end
    if not _live_widget then return end
    if self:_isShowing() then
        if self._metadata_rebuild_pending then return end
        self._metadata_rebuild_pending = true
        UIManager:nextTick(function()
            self._metadata_rebuild_pending = false
            if _live_widget and self:_isShowing() and _live_widget._rebuild then
                -- Shown but under another window (a book, a browser): no
                -- refresh through it (BookshelfWidget:_holdBackgroundUpdate).
                if _live_widget._holdBackgroundUpdate
                        and _live_widget:_holdBackgroundUpdate() then
                    return
                end
                _live_widget:_rebuild()
                UIManager:setDirty(_live_widget, "ui")
            end
        end)
    else
        _live_widget._metadata_dirty_force_full_refresh = true
    end
end

-- KOReader fires SetMixedSorting via the dispatcher (gesture / action)
-- path but NOT from the File Browser's Sort menu — that callback
-- writes G_reader_settings:collate_mixed directly and calls
-- FileChooser:refreshPath() without dispatching an Event. So this
-- hook only covers the dispatcher path; the menu path is caught by
-- BookshelfWidget:paintTo, which fires when the FM menu closes and
-- bookshelf returns to the top of the widget stack. Both paths end
-- up calling _rebuild, whose internal polling check is the single
-- source of truth for cache invalidation.
function Bookshelf:onSetMixedSorting(toggle)
    if _live_widget and self:_isShowing() and _live_widget._rebuild then
        _live_widget:_rebuild()
        UIManager:setDirty(_live_widget, "ui")
    end
end

-- When KOReader toggles color rendering at runtime, flush the bookshelf_color
-- hex cache so progress-bar colors pick up the new mode, then rebuild the
-- live widget if it is currently shown.
function Bookshelf:onColorRenderingUpdate()
    local ok, Color = pcall(require, "lib/bookshelf_color")
    if ok then Color.flushCache() end
    if _live_widget and _live_widget._rebuild then
        _live_widget:_rebuild()
        UIManager:setDirty(_live_widget, "ui")
    end
end

-- deletePluginSettings(): called by KOReader's plugin manager AFTER the
-- .koplugin directory has been removed, when the user opted in to "also
-- delete plugin settings". (Available in KOReader nightly via upstream
-- PR #15240, expected in the next stable release.) Anything outside the
-- install directory we need to clean up:
--   - our settings files in settings/bookshelf/ (the main settings file, the
--     micro-module data, Hardcover links and cache, page counts) and all of
--     cache/bookshelf/ (lib/bookshelf_paths), plus anything an older version
--     left in the flat layout. The reader's content folders stay.
--   - any legacy bookshelf_* keys in G_reader_settings that the migration
--     never moved (e.g. user deleted the plugin before ever opening it
--     post-upgrade)
function Bookshelf:deletePluginSettings()
    local Paths = require("lib/bookshelf_paths")
    -- Our settings and caches (lib/bookshelf_paths). The reader's content in
    -- settings/bookshelf/ (wallpapers, ornaments, quotes, micro-modules) is
    -- left, as before; so are other plugins' files (the Hardcover sync
    -- plugin's settings, which bookshelf only reads and adds to).
    local sdir = Paths.settingsDir()
    -- MangaDex's databases may be open in this session: closed first, and
    -- the store told to write nothing more (a job finishing later would
    -- otherwise make them again).
    pcall(function() require("lib/bookshelf_mangadex_db").closeAll() end)
    local mdx_store = package.loaded["lib/bookshelf_mangadex_store"]
    if mdx_store and mdx_store.detachStorage then pcall(mdx_store.detachStorage) end
    for _i, f in ipairs({ "settings.lua", "micromodule_data.lua", "hardcover_links.lua",
                          "book_facts.sqlite3", "hardcover.sqlite3",
                          -- MangaDex: the download index and sync queue, the
                          -- sign-in, and files test builds left. Its cache
                          -- database goes with the cache folder below.
                          -- mangadex.txt is the reader's own and stays.
                          "mangadex.sqlite3", "mangadex_downloads.lua", "mangadex_downloads.lua.migrated",
                          "mangadex_pending.lua", "mangadex_account.lua" }) do
        for _j, c in ipairs({ "", ".old", ".tmp", "-wal", "-shm", "-journal" }) do
            os.remove(sdir .. "/" .. f .. c)
        end
    end
    -- And the cache database by name, for where the folder cannot be purged.
    local mdx_cache = Paths.cacheDir() .. "/mangadex/mangadex_cache.sqlite3"
    for _j, c in ipairs({ "", "-wal", "-shm", "-journal" }) do os.remove(mdx_cache .. c) end
    local ok_ffi, ffiutil = pcall(require, "ffi/util")
    if ok_ffi and ffiutil and type(ffiutil.purgeDir) == "function" then
        pcall(ffiutil.purgeDir, Paths.cacheDir())
    end
    -- Anything an older bookshelf left in the flat layout.
    local DataStorage = require("datastorage")
    local settings_dir = DataStorage:getSettingsDir()
    for _i, f in ipairs({ "bookshelf.lua", "bookshelf_micromodules.lua", "bookshelf_hardcover_links.lua",
                          "bookshelf_opds.lua", "bookshelf_changelog.lua", "bookshelf_book_facts.sqlite3",
                          "bookshelf_hardcover.sqlite3", "bookshelf_opds.sqlite3", "bookshelf_hero_inflight" }) do
        for _j, c in ipairs({ "", ".old", "-wal", "-shm", "-journal" }) do
            os.remove(settings_dir .. "/" .. f .. c)
        end
    end
    if ok_ffi and ffiutil and type(ffiutil.purgeDir) == "function" then
        for _i, d in ipairs({ "bookshelf_covers", "bookshelf_cache", "bookshelf_hardcover" }) do
            pcall(ffiutil.purgeDir, settings_dir .. "/" .. d)
        end
    end
    -- Clear any legacy global keys that never migrated. The migration
    -- normally drains them on first plugin init, but a "install plugin,
    -- never open it, uninstall" sequence would leave them behind.
    local PREFIX = "bookshelf_"
    local known = {
        "active_chip", "active_page", "drill_path", "tabs",
        "chips_disabled", "font_scale", "chip_font_scale",
        "chip_flex_widths", "calibre_metadata", "latest_walk_depth",
        "show_close_msg", "show_series_num",
        "progress_fill", "progress_track", "bookmark_color",
        "badge_fg", "badge_bg",
        "folder_overlay_bg", "folder_overlay_fg",
        "progress_badge_enabled", "progress_bar_enabled",
        "progress_bookmark_enabled", "progress_enabled",
        "sort_all_mixed", "sort_all_reverse",
        "check_updates", "dev_branch", "last_install_source",
    }
    for _i, k in ipairs(known) do
        G_reader_settings:delSetting(PREFIX .. k)
    end
    for _i, chip in ipairs({ "all", "recent", "latest", "series", "authors",
                            "genres", "tags", "favorites" }) do
        G_reader_settings:delSetting(PREFIX .. "sort_" .. chip)
    end
end

return Bookshelf
