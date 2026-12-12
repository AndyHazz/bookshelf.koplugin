-- tests/_test_file_poll.lua
-- Decision logic for BookshelfWidget's file poll when the shelf is NOT the
-- topmost visible widget, plus resolution of the stock effective download dir.
package.path = "./?.lua;./?/init.lua;" .. package.path

local FilePoll = dofile("lib/bookshelf_file_poll.lua")

local pass, fail = 0, 0
local function eq(got, want, label)
    if got == want then pass = pass + 1
    else fail = fail + 1; print("FAIL " .. label .. ": got " .. tostring(got) .. " want " .. tostring(want)) end
end

-- covered by a transient UI (OPDS browser, terminal): keep ticking, no I/O
eq(FilePoll.coveredDecision{ shelf_on_stack = true, reader_active = false, reader_parked = false },
   "idle", "transient cover idles")
-- active reading session on top: stop entirely (the #304 battery case)
eq(FilePoll.coveredDecision{ shelf_on_stack = true, reader_active = true, reader_parked = false },
   "cancel", "active reader cancels")
-- reader exists but is hot-parked BELOW the shelf; something else covers us: idle
eq(FilePoll.coveredDecision{ shelf_on_stack = true, reader_active = true, reader_parked = true },
   "idle", "parked reader idles")
-- shelf torn off the stack: nothing to refresh, stop
eq(FilePoll.coveredDecision{ shelf_on_stack = false, reader_active = false, reader_parked = false },
   "cancel", "off-stack cancels")

-- effectiveDownloadDir mirrors opdsbrowser.lua:1204: download_dir || lastdir
local function rs(t) return function(k) return t[k] end end
eq(FilePoll.effectiveDownloadDir(rs{ download_dir = "/mnt/us/dl" }), "/mnt/us/dl", "download_dir wins")
eq(FilePoll.effectiveDownloadDir(rs{ lastdir = "/mnt/us/books" }), "/mnt/us/books", "lastdir fallback")
eq(FilePoll.effectiveDownloadDir(rs{ download_dir = "/mnt/us/dl/", lastdir = "/x" }), "/mnt/us/dl", "trailing slash stripped")
eq(FilePoll.effectiveDownloadDir(rs{ download_dir = "/" }), "/", "root stays root")
eq(FilePoll.effectiveDownloadDir(rs{}), nil, "nothing set -> nil")
eq(FilePoll.effectiveDownloadDir(rs{ download_dir = 42 }), nil, "non-string -> nil")

-- nextInterval: how often the new-file poll re-arms itself
eq(FilePoll.nextInterval{ wifi_on = false, idle_s = 1000 }, nil, "wifi off returns nil even when idle")
eq(FilePoll.nextInterval{ wifi_on = nil, idle_s = 0 }, 5, "unknown wifi (nil) polls")
eq(FilePoll.nextInterval{ wifi_on = true, covered = true, idle_s = 1000 }, 30, "covered beats idle")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = 60 }, 60, "idle at exactly IDLE_AFTER_S returns the idle interval")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = 59 }, 5, "idle just under IDLE_AFTER_S returns the active interval")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = math.huge }, 60, "math.huge idle returns the idle interval")
eq(FilePoll.nextInterval{ wifi_on = true }, 5, "nil idle_s returns active")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = -5 }, 5, "negative idle_s behaves as 0 (active)")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = 0 / 0 }, 5, "NaN idle_s behaves as 0 (active)")
eq(FilePoll.ACTIVE_INTERVAL_S, 5, "ACTIVE_INTERVAL_S constant")
-- the idle tick lands on the minute, where the status clock already wakes
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = 600, second = 20 }, 40, "idle: to the next minute")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = 600, second = 0 }, 60, "on the minute: the next one")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = 600, second = 59 }, 61, "a second short: not a tick one second away")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = 600, second = 58 }, 2, "two seconds short still lands on this one")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = 10, second = 20 }, 5, "active: the clock's seconds change nothing")
eq(FilePoll.nextInterval{ wifi_on = true, covered = true, idle_s = 600, second = 20 }, 30, "covered: nothing either")
eq(FilePoll.nextInterval{ wifi_on = false, idle_s = 600, second = 20 }, nil, "wifi off: still no tick")
eq(FilePoll.nextInterval{ wifi_on = true, idle_s = 600, second = "x" }, 60, "a bad second falls back to the plain interval")
eq(FilePoll.IDLE_INTERVAL_S, 60, "IDLE_INTERVAL_S constant")
eq(FilePoll.IDLE_AFTER_S, 60, "IDLE_AFTER_S constant")
eq(FilePoll.COVERED_INTERVAL_S, 30, "COVERED_INTERVAL_S constant")

-- Which of the home folder's entries the poll watches
eq(FilePoll.watchesName("Novels"), true, "a folder is watched")
eq(FilePoll.watchesName("Dune.sdr"), false, "a sidecar folder is not watched")
eq(FilePoll.watchesName("Dune.SDR"), false, "nor in capitals")
eq(FilePoll.watchesName(".hidden"), false, "a hidden folder is not watched")
eq(FilePoll.watchesName("."), false, "dot")
eq(FilePoll.watchesName(".."), false, "dotdot")

-- The cap counts watched folders, not entries: 300 loose books and their
-- sidecars ahead of the folders used to leave every folder unwatched.
do
    local names = {}
    for i = 1, 300 do
        names[#names + 1] = "book" .. i .. ".epub"
        names[#names + 1] = "book" .. i .. ".sdr"
    end
    names[#names + 1] = "LocalSend"
    names[#names + 1] = "Novels"
    local dirs = { ["/h/LocalSend"] = 7, ["/h/Novels"] = 8 }
    for i = 1, 300 do dirs["/h/book" .. i .. ".sdr"] = 1 end
    local i = 0
    local got = FilePoll.topDirs("/h", function() i = i + 1; return names[i] end,
        function(path) return dirs[path] end)
    local n = 0
    for _ in pairs(got) do n = n + 1 end
    eq(got["/h/LocalSend"], 7, "a folder after 600 loose entries is watched")
    eq(got["/h/Novels"], 8, "and the next")
    eq(n, 2, "sidecars and books are not")
end
do
    local i, n = 0, 0
    local got = FilePoll.topDirs("/h", function()
        i = i + 1
        if i <= 250 then return "d" .. i end
    end, function() return 1 end)
    for _ in pairs(got) do n = n + 1 end
    eq(n, FilePoll.MAX_WATCHED_DIRS, "still capped, in folders")
end

print(string.format("%d pass, %d fail", pass, fail))
if fail > 0 then os.exit(1) end
