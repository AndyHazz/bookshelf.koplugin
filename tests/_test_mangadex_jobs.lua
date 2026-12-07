-- Headless tests for lib/bookshelf_mangadex_jobs.lua: lanes, joining a task
-- already queued, results and errors crossing back. Inline mode (no fork):
-- the same runTask the child runs, writing to a buffer instead of a pipe.
package.path = "./?.lua;./?/init.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, dbg = function() end }
local helpers = dofile("tests/_helpers.lua")
local t = helpers.runner()
local eq = helpers.eq

local Work = require("lib/bookshelf_mangadex_work")
local Jobs = require("lib/bookshelf_mangadex_jobs")

Work.echo = function(args, progress)
    progress(0.5, "half\tway\nthere")
    return { got = args.v, text = "line one\nline two" }
end
Work.boom = function() error("kaboom") end
Work.refuse = function() return nil, "ratelimited" end

t.test("a result comes back whole, progress on the way", function()
    Jobs._reset(); Jobs._inline = true
    local res, err, prog
    Jobs.enqueue("meta", { key = "a", kind = "echo", args = { v = 7 },
        on_progress = function(f, text) prog = { f, text } end,
        on_done = function(r, e) res, err = r, e end })
    assert(res and res.got == 7 and res.text == "line one\nline two", "result")
    assert(err == nil)
    assert(prog and prog[1] == 0.5 and prog[2] == "half way there", "progress, flattened to one line")
end)

t.test("a worker that throws or refuses reports an error, not a crash", function()
    Jobs._reset(); Jobs._inline = true
    local e1, e2, e3
    Jobs.enqueue("meta", { kind = "boom", on_done = function(_r, e) e1 = e end })
    Jobs.enqueue("meta", { kind = "refuse", on_done = function(_r, e) e2 = e end })
    Jobs.enqueue("meta", { kind = "nope", on_done = function(_r, e) e3 = e end })
    assert(e1 and e1:find("kaboom"), tostring(e1))
    assert(e2 == "ratelimited")
    assert(e3 and e3:find("no worker"), tostring(e3))
end)

t.test("the same key joins the task already running or queued", function()
    Jobs._reset(); Jobs._inline = false
    local started = 0
    package.loaded["ffi/util"] = { runInSubProcess = function() started = started + 1 return 42, 3 end,
                                   terminateSubProcess = function() end }
    package.loaded["ui/uimanager"] = { scheduleIn = function() end }
    assert(Jobs.enqueue("bg", { key = "k", kind = "echo" }) == true, "queued")
    assert(Jobs.enqueue("bg", { key = "k", kind = "echo" }) == false, "joined the running one")
    assert(Jobs.enqueue("bg", { key = "j", kind = "echo" }) == true, "another key queues")
    assert(Jobs.enqueue("bg", { key = "j", kind = "echo" }) == false, "joined the queued one")
    assert(started == 1, "one fork so far")
    assert(Jobs.pending("bg") == 2)
    Jobs.cancel("bg")
    package.loaded["ffi/util"], package.loaded["ui/uimanager"] = nil, nil
end)

t.test("cancel tells every queued task", function()
    Jobs._reset(); Jobs._inline = false
    package.loaded["ffi/util"] = { runInSubProcess = function() return 42, 3 end, terminateSubProcess = function() end }
    package.loaded["ui/uimanager"] = { scheduleIn = function() end }
    local heard = {}
    Jobs.enqueue("download", { key = "1", kind = "echo" })            -- running
    Jobs.enqueue("download", { key = "2", kind = "echo", on_done = function(_r, e) heard[#heard + 1] = e end })
    Jobs.enqueue("download", { key = "3", kind = "echo", on_done = function(_r, e) heard[#heard + 1] = e end })
    assert(Jobs.pending("download") == 3)
    assert(Jobs.busy("1") == "running" and Jobs.busy("3") == "queued")
    Jobs.cancel("download")
    assert(#heard == 2 and heard[1] == "cancelled", "queued ones told")
    package.loaded["ffi/util"], package.loaded["ui/uimanager"] = nil, nil
end)

t.test("feed: lines split across chunks come out whole, once", function()
    local job, got = { parts = {} }, {}
    local function on(l) got[#got + 1] = l end
    Jobs._feed(job, "P\t0.1\tab", on)
    Jobs._feed(job, "c\nR\t{1,", on)
    Jobs._feed(job, "2}\n", on)
    assert(#got == 2 and got[1] == "P\t0.1\tabc" and got[2] == "R\t{1,2}", table.concat(got, "|"))
    assert(#job.parts == 0, "nothing left over")
end)

t.test("prepare runs when the task starts, and refreshed tokens come back on failure", function()
    Jobs._reset(); Jobs._inline = true
    Work.refresh_then_fail = function(args)
        args._auth_update = { refresh = "new" }
        return nil, "offline"
    end
    local seen, reply_auth
    Jobs.enqueue("meta", { kind = "refresh_then_fail", args = {},
        prepare = function(args) args.prepared = true; seen = true end,
        on_done = function(_r, err, reply) reply_auth = reply and reply.auth; assert(err == "offline") end })
    assert(seen, "prepared")
    assert(reply_auth and reply_auth.refresh == "new", "tokens kept")
end)

-- A child that dies without a word is tried again by curl. Only a curl that
-- reached MangaDex makes curl the transport: a Kindle's own curl cannot speak
-- MangaDex's TLS, and switching to it took the whole source offline.
local function forkStub(replies)
    local Serial = require("lib/bookshelf_mangadex_serial")
    local ticks, forks = {}, {}
    package.loaded["ui/uimanager"] = { scheduleIn = function(_s, _t, f) ticks[#ticks + 1] = f end }
    package.loaded["ffi/util"] = {
        runInSubProcess = function(fn)
            forks[#forks + 1] = true
            return 40 + #forks, 3
        end,
        getNonBlockingReadSize = function() return 0 end,
        isSubProcessDone = function() return true end,
        readAllFromFD = function()
            local r = replies[#forks]
            return r and ("R\t" .. Serial.encode(r) .. "\n") or ""
        end,
        terminateSubProcess = function() end,
    }
    local function run() while #ticks > 0 do table.remove(ticks, 1)() end end
    return run, forks
end

t.test("a dead child is retried by curl; a curl that cannot connect is not kept", function()
    Jobs._reset(); Jobs._inline = false
    local run, forks = forkStub({ nil, { err = "offline" } })
    local err
    Jobs.enqueue("meta", { key = "a", kind = "echo", on_done = function(_r, e) err = e end })
    run()
    eq(#forks, 2)
    eq(err, "offline")
    eq(Jobs._transport(), nil)
    -- The next child that dies is not sent to curl again.
    run, forks = forkStub({ nil })
    Jobs.enqueue("meta", { key = "b", kind = "echo", on_done = function(_r, e) err = e end })
    run()
    eq(#forks, 1)
    eq(err, "failed")
    package.loaded["ffi/util"], package.loaded["ui/uimanager"] = nil, nil
end)

t.test("a dead child whose curl retry reached MangaDex makes curl the transport", function()
    Jobs._reset(); Jobs._inline = false
    local run = forkStub({ nil, { result = { ok = 1 } } })
    local got
    Jobs.enqueue("meta", { key = "a", kind = "echo", on_done = function(r) got = r end })
    run()
    eq(got and got.ok, 1)
    eq(Jobs._transport(), "curl")
    package.loaded["ffi/util"], package.loaded["ui/uimanager"] = nil, nil
end)

-- An error's detail (a worker's third value: the folder a download could
-- not make, and why) crosses back with it, through the serializer, from
-- the forked child as well as inline.
Work.nodir = function()
    return nil, "no_dir", { dir = "/mnt/ext2", reason = "Read-only file system" }
end

t.test("an error's detail comes back with it", function()
    Jobs._reset(); Jobs._inline = true
    local err, detail
    Jobs.enqueue("download", { key = "d", kind = "nodir",
        on_done = function(_r, e, reply) err, detail = e, reply and reply.detail end })
    eq(err, "no_dir")
    eq(detail, { dir = "/mnt/ext2", reason = "Read-only file system" })
end)

t.test("an error's detail comes back from a forked child", function()
    Jobs._reset(); Jobs._inline = false
    local ticks, out = {}, {}
    local real_ffi = package.loaded["ffi"]
    -- The child closes its end of the pipe when it is done.
    package.loaded["ffi"] = { C = { close = function() end } }
    package.loaded["ui/uimanager"] = { scheduleIn = function(_s, _t, f) ticks[#ticks + 1] = f end }
    package.loaded["ffi/util"] = {
        -- The child runs here and now; what it writes waits on the "pipe".
        runInSubProcess = function(fn) fn(41, 7) return 41, 7 end,
        writeToFD = function(_fd, s) out[#out + 1] = s end,
        getNonBlockingReadSize = function() return 0 end,
        isSubProcessDone = function() return true end,
        readAllFromFD = function() local s = table.concat(out); out = {}; return s end,
        terminateSubProcess = function() end,
    }
    local err, detail
    Jobs.enqueue("download", { key = "d", kind = "nodir",
        on_done = function(_r, e, reply) err, detail = e, reply and reply.detail end })
    while #ticks > 0 do table.remove(ticks, 1)() end
    package.loaded["ffi"] = real_ffi
    package.loaded["ffi/util"], package.loaded["ui/uimanager"] = nil, nil
    eq(err, "no_dir")
    eq(detail, { dir = "/mnt/ext2", reason = "Read-only file system" })
end)

t.done()
