-- tests/_helpers.lua
-- Shared helpers for Bookshelf's pure-Lua test suites (run by tests/run.sh
-- under a standalone `lua`, NOT KOReader). Not a test suite itself -- the
-- runner globs `_test_*.lua`, so this `_helpers.lua` name is skipped.
--
-- Usage:
--   local helpers = dofile("tests/_helpers.lua")
--   local hccache = helpers.install_hardcover_cache_fake()  -- BEFORE requiring
--                                                           -- lib/bookshelf_hardcover
--   hccache.seed("enrich", "123:456", { description = "..." })
--   local rows = hccache.kind("rating")   -- read back what the code stored
--   hccache.clear()                        -- between tests

local M = {}

-- Tiny test runner shared by newer suites, matching the run.sh contract
-- (prints "PASS n  FAIL n"; exits non-zero on any failure).
--   local t = require-or-dofile("tests/_helpers.lua").runner()
--   t.test("name", function() assert(...) end)
--   t.done()
function M.runner()
    local pass, fail, skip = 0, 0, 0
    local skipped = {}
    local t
    t = {
        test = function(name, fn)
            local ok, err = pcall(fn)
            if ok then
                pass = pass + 1
            elseif type(err) == "table" and err.__skip then
                pass = pass - 0        -- neither passed nor failed
                skip = skip + 1
                skipped[#skipped + 1] = name .. " (" .. tostring(err.why) .. ")"
            else
                fail = fail + 1
                io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n")
            end
        end,
        -- A test that cannot run HERE, for a stated reason -- typically that
        -- the KOReader tree it reads is not installed beside the checkout.
        --
        -- Twelve suites called this before it existed. It never bit on a dev
        -- machine, because the skip branch is the one NOT taken when KOReader
        -- is present; CI has no KOReader, took the branch, and died on
        -- "attempt to call a nil value (field 'skip')" -- reported as a
        -- failure, which is the opposite of what the caller meant.
        --
        -- Raises rather than returns: callers write `return t.skip(...)` from
        -- inside the test body, and a plain return could not tell the runner
        -- anything. The table marker keeps it clear of a real error(), which
        -- is always a string here.
        skip = function(why)
            error({ __skip = true, why = why or "not applicable here" }, 0)
        end,
        done = function()
            if skip > 0 then
                for _i = 1, #skipped do
                    io.stdout:write("SKIP  " .. skipped[_i] .. "\n")
                end
            end
            io.stdout:write(("PASS %d  FAIL %d%s\n"):format(
                pass, fail, skip > 0 and ("  SKIP " .. skip) or ""))
            if fail > 0 then os.exit(1) end
        end,
    }
    return t
end

-- Assert deep value/sequence equality (scalars + flat arrays); returns got so
-- it can be chained. Good enough for the small structures these suites check.
function M.eq(got, want, msg)
    local function same(a, b)
        if type(a) ~= type(b) then return false end
        if type(a) ~= "table" then return a == b end
        for k, v in pairs(a) do if not same(v, b[k]) then return false end end
        for k, v in pairs(b) do if not same(v, a[k]) then return false end end
        return true
    end
    if not same(got, want) then
        error((msg or "values differ") .. "\n  got:  " .. tostring(got)
            .. "\n  want: " .. tostring(want), 2)
    end
    return got
end

-- In-memory backend for the SQLite-backed Hardcover cache.
--
-- Since v2.4.2 the enrichment / ratings / reviews caches live in an SQLite
-- table  cache(kind, ckey, data)  (rapidjson blobs) opened via lua-ljsqlite3.
-- Neither library exists under a standalone interpreter, so without a fake the
-- cache disables itself and every read returns nil. This installs:
--   * a `rapidjson` stub whose encode/decode are identity (the fake DB stores
--     Lua values directly), and
--   * a `lua-ljsqlite3/init` stub implementing exactly the statements the
--     module issues, backed by a plain Lua table.
-- The module's real _cacheGet/_cachePut/_cacheReadKind/etc. then run unchanged,
-- so the tests exercise the live cache code paths.
--
-- Must be called BEFORE the first require/dofile of lib/bookshelf_hardcover
-- (require caches the module, and the stubs must be in package.loaded first).
-- Returns { seed(kind,ckey,value), kind(kind)->table, clear() }.
function M.install_hardcover_cache_fake()
    local store = {}   -- store[kind][ckey] = value

    -- _cacheDb() reads DataStorage:getSettingsDir() for the DB path (which the
    -- fake ignores). Provide a default only if the suite hasn't already stubbed
    -- datastorage -- some suites assert a specific settings path elsewhere.
    if not package.loaded["datastorage"] then
        package.loaded["datastorage"] = {
            getSettingsDir = function() return "/tmp/bookshelf-test" end,
        }
    end

    package.loaded["rapidjson"] = {
        encode = function(v) return v end,
        decode = function(s) return s end,
    }

    package.loaded["lua-ljsqlite3/init"] = {
        open = function(_path)
            local db = {}
            function db:exec() end          -- PRAGMA / CREATE TABLE: no-op
            function db:close() end
            function db:prepare(sql)
                local stmt = { sql = sql }
                function stmt:bind(...)
                    self.args = { ... }; self._rows = nil; self._i = 0; return self
                end
                function stmt:clearbind()
                    self.args = nil; self._rows = nil; self._i = 0; return self
                end
                function stmt:reset() self._rows = nil; self._i = 0; return self end
                function stmt:close() end
                function stmt:step()
                    local a = self.args or {}
                    local s = self.sql
                    if s:find("SELECT data FROM cache", 1, true) then
                        local v = store[a[1]] and store[a[1]][a[2]]
                        return v ~= nil and { v } or nil
                    elseif s:find("INSERT OR REPLACE INTO cache", 1, true) then
                        store[a[1]] = store[a[1]] or {}
                        store[a[1]][a[2]] = a[3]
                        return nil
                    elseif s:find("DELETE FROM cache", 1, true) then
                        store[a[1]] = nil
                        return nil
                    elseif s:find("SELECT COUNT(*) FROM cache", 1, true) then
                        local n = 0
                        if store[a[1]] then
                            for _ in pairs(store[a[1]]) do n = n + 1 end
                        end
                        return { n }
                    elseif s:find("SELECT ckey, data FROM cache", 1, true) then
                        if not self._rows then
                            self._rows = {}
                            for ckey, data in pairs(store[a[1]] or {}) do
                                self._rows[#self._rows + 1] = { ckey, data }
                            end
                            self._i = 0
                        end
                        self._i = self._i + 1
                        return self._rows[self._i]
                    end
                    return nil
                end
                return stmt
            end
            return db
        end,
    }

    return {
        seed  = function(kind, ckey, value)
            store[kind] = store[kind] or {}
            store[kind][ckey] = value
        end,
        kind  = function(kind) return store[kind] or {} end,
        clear = function() for k in pairs(store) do store[k] = nil end end,
    }
end

-- M.realSpineShelfFn(name) -> SpineShelf.<name> as written in
-- lib/bookshelf_spine_shelf.lua, cut out of the source and run alone. The
-- shelf module is too big to load in a pure-Lua suite, and a copy of a
-- setting's reader in a test checks the copy: this checks what the editor
-- writes against what the shelf reads. Only for a function that needs nothing
-- of the module but its own body (leanFor, twistFor); one that reaches for
-- another of the module's functions fails when called.
function M.realSpineShelfFn(name)
    local f = assert(io.open("lib/bookshelf_spine_shelf.lua"))
    local ss = f:read("*a")
    f:close()
    local body = assert(ss:match("\nfunction SpineShelf%." .. name .. "%b()\n.-\nend\n"),
        "SpineShelf." .. name .. " moved")
    return assert(load("local SpineShelf = {}\n" .. body .. "\nreturn SpineShelf." .. name))()
end

-- M.shelf_record(fp, extra) -- a record shaped like the ones the shelf
-- actually renders.
--
-- Every row the shelf draws is a Repo.buildBookMeta record: BookInfoManager
-- only, no DocSettings sidecar read (bookshelf_book_repository.lua:587-593),
-- because that read is the dominant per-rebuild cost on libraries over 100
-- books. On device that means these fields read nil on every book:
--
--   [diag] 'Salem's Lot | book_pct=nil percent_finished=nil _pct=nil
--          status=nil read_status=nil _status=nil rating=nil page_count=nil
--   [diag]     TRUTH  pct=0.0016 status=reading rating=nil pages=616
--
-- (offscreen at 1248x1648 over a real library, on the "all" chip, and the same
-- under a rating / page_count / percent_read sort). The list-column suite
-- passed anyway for five rounds, because every fixture in it carried fields
-- the shelf does not supply.
--
-- Deliberately minimal: filepath, filename, format and title are all
-- buildBookMeta reliably gives a row. ADDING A FIELD HERE TO MAKE A TEST PASS
-- IS HOW THE GAP OPENED IN THE FIRST PLACE.
--
--   * `filename` is the basename with the EXTENSION STRIPPED, because that is
--     what buildBookMeta stores (bookshelf_book_repository.lua:804,
--     `:gsub("%.[^.]+$", "")`). An earlier fixture kept the extension, which
--     is why a Format column that matched on `filename` looked fine in the
--     suite and rendered a dash on every row of the device.
--   * `format` is present for the same reason in reverse: buildBookMeta:823
--     always sets it, and the column was never reading it.
--   * NO `size`, `date_added` or `last_opened`: BIM stores no file size at
--     all, and the fetchers that stamp the other two do it on the LIGHT
--     candidate records they sort, which are discarded before the visible
--     slice is rebuilt.
--
-- Lives here rather than in one suite because two now need it -- the column
-- accessors and the token adapter -- and two copies of a fixture whose whole
-- job is "do not quietly gain a field" is exactly how it would gain one.
function M.shelf_record(fp, extra)
    local base = fp:match("([^/]+)$") or fp
    local b = {
        filepath = fp,
        filename = base:gsub("%.[^.]+$", ""),
        format   = (base:match("%.(%w+)$") or ""):upper(),
        title    = "T",
    }
    for k, v in pairs(extra or {}) do b[k] = v end
    return b
end

-- statCmd(what, quoted_path) -> a shell command printing one stat field, for the
-- suites that fake lfs over `sh`. GNU stat (Linux, CI) and BSD stat (macOS)
-- spell the same fields differently, so each command tries GNU first and falls
-- back to BSD; the caller's `2>/dev/null` swallows the loser's usage error.
--   "mtime"    seconds since the epoch
--   "size"     bytes
--   "mtime_ns" a string whose first ".<digits>" is the sub-second part
local STAT_FORMS = {
    mtime    = { gnu = "-c %Y",  bsd = "-f %m"  },
    size     = { gnu = "-c %s",  bsd = "-f %z"  },
    mtime_ns = { gnu = "-c %y",  bsd = "-f %Fm" },
}
function M.statCmd(what, quoted_path)
    local f = assert(STAT_FORMS[what], "unknown stat field: " .. tostring(what))
    return "(stat " .. f.gnu .. " " .. quoted_path
        .. " || stat " .. f.bsd .. " " .. quoted_path .. ")"
end

-- touchAtCmd(epoch_secs, quoted_path) -> a shell command setting a file's mtime.
-- GNU touch takes `-d @<epoch>`; BSD touch (macOS) has no @-form, so it falls
-- back to `-t` with the same instant rendered by BSD `date -r` (both read local
-- time, so they agree).
function M.touchAtCmd(epoch, quoted_path)
    epoch = math.floor(tonumber(epoch))
    return string.format(
        "(touch -d @%d %s || touch -t \"$(date -r %d +%%Y%%m%%d%%H%%M.%%S)\" %s)",
        epoch, quoted_path, epoch, quoted_path)
end

return M
