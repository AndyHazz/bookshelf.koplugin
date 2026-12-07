--[[
bookshelf_mangadex_jobs.lua -- MangaDex network work, off the UI loop.

Every request MangaDex needs is blocking, so each task runs in a forked child
(ffiutil.runInSubProcess) and the UI process only polls a pipe on a timer,
the way the OPDS cover pool does. The child writes progress lines while it
works and its result last; the parent reads whatever has arrived on each
tick, so a long download never holds the screen.

Lanes, each running one task at a time, so a long task in one never holds
up what the reader is waiting for in another:
  meta      lists, a title's chapters, sign-in, reader actions: wanted now
  bg        probes (is there anything to read; box-set spines): background
  covers    cover images (uploads.mangadex.org, not the API)
  download  chapter downloads
Every lane's requests to MangaDex come out of ONE budget, shared across the
child processes through a locked file (lib/bookshelf_mangadex_net pace()),
so running lanes side by side never adds up past MangaDex's limit.
A lane is a queue: a task with the key of one already queued or running is
not queued twice (its callbacks join the first one's).

Task: { key, kind, args, on_done = function(result, err, reply),
on_progress = function(fraction, text), prepare = function(args) }. `kind`
names a worker in lib/bookshelf_mangadex_work; the child runs
Work[kind](args, progress) and whatever it returns comes back as `result`
(plain data only). `reply.auth` carries tokens the child refreshed, success
or not; `reply.detail` the worker's third value, what more it had to say
about its error (a download's folder that could not be made, and why).
`prepare` runs just before the task starts (not when it is queued), for
what must be current then: the sign-in, a wait that depends on what ran
before it.

If a child dies without a result (a crash in LuaSocket's SSL on some builds),
the task is tried once more with curl as the transport, and curl is kept for
the rest of the session.
]]

local M = {}

M.POLL_S = 0.2
M.TIMEOUT_S = { meta = 120, bg = 300, covers = 300, download = 900 }
-- The file every child shares its request budget through
-- (lib/bookshelf_mangadex_net pace()); set by the source.
M.pace_file = nil

-- Tests set this: tasks run at once, in this process, no fork.
M._inline = false

local _lanes = {}
-- nil (LuaSocket) until a child has died and its retry by curl reached
-- MangaDex: then "curl". A curl that could not connect (a Kindle's own curl
-- cannot speak MangaDex's TLS) is not tried again this session.
local _transport = nil
local _curl_bad = false

local function lane(name)
    local l = _lanes[name]
    if not l then
        l = { name = name, queue = {}, running = nil }
        _lanes[name] = l
    end
    return l
end

local function logWarn(...)
    local ok, logger = pcall(require, "logger")
    if ok and logger then logger.warn("[bookshelf] mangadex:", ...) end
end
local function logDbg(...)
    local ok, logger = pcall(require, "logger")
    if ok and logger and logger.dbg then logger.dbg("[bookshelf] mangadex:", ...) end
end

-- ── Child side ────────────────────────────────────────────────────────────

-- runTask(task, write) -> runs the worker; `write` sends one line to the
-- parent. Shared by the fork and the inline (test) path.
local function runTask(kind, args, write, transport, pace_file)
    local Serial = require("lib/bookshelf_mangadex_serial")
    local Net = require("lib/bookshelf_mangadex_net")
    if transport then Net.transport = transport end
    Net.pace_file = pace_file
    local Work = require("lib/bookshelf_mangadex_work")
    local worker = Work[kind]
    local function progress(fraction, text)
        write("P\t" .. tostring(fraction or "") .. "\t"
              .. tostring(text or ""):gsub("[\t\n]", " ") .. "\n")
    end
    local ok, result, err, detail
    if type(worker) ~= "function" then
        ok, err = true, "no worker " .. tostring(kind)
    else
        ok, result, err, detail = pcall(worker, args or {}, progress)
    end
    if not ok then
        result, err, detail = nil, tostring(result), nil
    end
    write("R\t" .. Serial.encode({ result = result, err = err, detail = detail,
                                   auth = type(args) == "table" and args._auth_update or nil,
                                   -- What MangaDex refused, for the log (work.lua's note).
                                   diag = type(args) == "table" and args._diag or nil }) .. "\n")
end
M._runTask = runTask

-- ── Parent side ───────────────────────────────────────────────────────────

local function UIManager() return require("ui/uimanager") end

-- feed(job, chunk, fn) -- bytes off the pipe. Complete lines go to fn; a
-- partial line waits in job.parts. Only the new chunk is searched, and a
-- long line (a big result) is joined once, at its end, not re-copied with
-- every 64 KB that arrives.
local function feed(job, chunk, fn)
    local start = 1
    while true do
        local nl = chunk:find("\n", start, true)
        if not nl then break end
        job.parts[#job.parts + 1] = chunk:sub(start, nl - 1)
        local line = table.concat(job.parts)
        job.parts = {}
        fn(line)
        start = nl + 1
    end
    if start <= #chunk then job.parts[#job.parts + 1] = chunk:sub(start) end
end
M._feed = feed

local function handleLine(job, line)
    local tag, rest = line:match("^(%u)\t(.*)$")
    if tag == "P" then
        local fr, text = rest:match("^([^\t]*)\t(.*)$")
        for _i, t in ipairs(job.tasks) do
            if t.on_progress then pcall(t.on_progress, tonumber(fr), text) end
        end
    elseif tag == "R" then
        local Serial = require("lib/bookshelf_mangadex_serial")
        job.reply = Serial.decode(rest) or { err = "bad_reply" }
    end
end

local pump   -- forward

local function finish(l, job, reply)
    if job.finished then return end
    job.finished = true
    l.running = nil
    if not reply then reply = { err = "failed" } end
    if job.transport == "curl" and _transport ~= "curl" then
        if reply.err == "offline" or reply.err == "failed" then
            _curl_bad = true
            logWarn("curl could not reach MangaDex either; staying on LuaSocket")
        else
            _transport = "curl"
            logWarn("curl reached MangaDex; using it from now on")
        end
    end
    logDbg(l.name, job.kind, job.key, "done in", os.time() - (job.started or os.time()), "s, err:", tostring(reply.err))
    -- A signed-in call MangaDex refused: logged here, in the UI process, so
    -- it reaches crash.log whatever the child's output does (issue 642).
    if reply.diag then logWarn(job.kind, "refused:", tostring(reply.diag)) end
    for _i, t in ipairs(job.tasks) do
        if t.on_done then
            local ok, e = pcall(t.on_done, reply.result, reply.err, reply)
            if not ok then logWarn("on_done failed:", tostring(e)) end
        end
    end
    pump(l)
end

-- readAvailable(fd, n) -> up to n bytes the pipe already holds.
local function readAvailable(fd, n)
    local ffi = require("ffi")
    require("ffi/posix_h")
    local buf = ffi.new("char[?]", n)
    local got = tonumber(ffi.C.read(fd, buf, n))
    if not got or got <= 0 then return "" end
    return ffi.string(buf, got)
end

local function startFork(l, job)
    local ffiutil = require("ffi/util")
    local kind, args, transport, pace_file = job.kind, job.args, job.transport or _transport, M.pace_file
    -- No collectgarbage before the fork: a full collection of the shelf's
    -- heap is a visible freeze on a slow reader, once per task, and the
    -- child needs little memory of its own.
    local pid, fd = ffiutil.runInSubProcess(function(_pid, write_fd)
        local function write(s) ffiutil.writeToFD(write_fd, s) end
        runTask(kind, args, write, transport, pace_file)
        require("ffi").C.close(write_fd)
    end, true)
    if not pid then
        finish(l, job, { err = "fork failed" })
        return
    end
    job.pid, job.fd, job.parts, job.started = pid, fd, {}, job.started or os.time()
    local function onLine(line) handleLine(job, line) end
    local function tick()
        if l.running ~= job then return end
        -- Drain what the pipe holds now: a child with a big result blocks
        -- on a full pipe (64 KB) until it is read, so read until empty.
        for _i = 1, 64 do
            local size = ffiutil.getNonBlockingReadSize(fd) or 0
            if size <= 0 then break end
            feed(job, readAvailable(fd, size), onLine)
        end
        local done = ffiutil.isSubProcessDone(pid)
        if done then
            -- Whatever the child wrote after the last poll.
            local rest = ffiutil.readAllFromFD(fd)
            if rest and rest ~= "" then feed(job, rest, onLine) end
            if not job.reply and not job.cancelled and not job.retried
                and _transport ~= "curl" and not _curl_bad then
                -- Died without a word: the SSL crash. Once more, by curl;
                -- curl is kept only if it reaches MangaDex (finish).
                logWarn("child for", job.kind, "died; trying it by curl")
                job.transport = "curl"
                job.retried = true
                startFork(l, job)
                return
            end
            finish(l, job, job.reply or { err = job.cancelled and "cancelled" or "failed" })
            return
        end
        if os.time() - job.started > (M.TIMEOUT_S[l.name] or 300) then
            job.cancelled = true
            ffiutil.terminateSubProcess(pid)
        end
        UIManager():scheduleIn(M.POLL_S, tick)
    end
    UIManager():scheduleIn(M.POLL_S, tick)
end

pump = function(l)
    if l.running or #l.queue == 0 then return end
    local job = table.remove(l.queue, 1)
    l.running = job
    job.started = os.time()
    logDbg(l.name, "start", job.kind, job.key)
    for _i, t in ipairs(job.tasks) do
        if t.prepare then
            local ok, e = pcall(t.prepare, job.args)
            if not ok then logWarn("prepare failed:", tostring(e)) end
        end
    end
    if M._inline then
        job.parts = {}
        runTask(job.kind, job.args, function(s)
            feed(job, s, function(line) handleLine(job, line) end)
        end, _transport, M.pace_file)
        finish(l, job, job.reply)
        return
    end
    startFork(l, job)
end

-- enqueue(lane_name, task) -> true if queued, false if it joined one
-- already queued or running.
function M.enqueue(lane_name, task)
    local l = lane(lane_name)
    local function join(job)
        -- Never a task that was stopped and is still going away: it will
        -- only ever answer "cancelled".
        if job and task.key and job.key == task.key and not job.cancelled then
            job.tasks[#job.tasks + 1] = task
            return true
        end
    end
    if join(l.running) then return false end
    for _i, job in ipairs(l.queue) do
        if join(job) then return false end
    end
    local job = { key = task.key, kind = task.kind, args = task.args, tasks = { task } }
    if task.front then table.insert(l.queue, 1, job) else l.queue[#l.queue + 1] = job end
    pump(l)
    return true
end

-- promote(key) -- a queued task moves to the front of its lane (the
-- chapter the reader just tapped, waiting behind a batch).
function M.promote(key)
    for _n, l in pairs(_lanes) do
        for i, job in ipairs(l.queue) do
            if job.key == key then
                table.remove(l.queue, i)
                table.insert(l.queue, 1, job)
                return true
            end
        end
    end
    return false
end

-- busy(key) -> "running", "queued" or nil, across every lane.
function M.busy(key)
    for _n, l in pairs(_lanes) do
        -- A stopped task still going away is not busy: it will only answer
        -- "cancelled", so a new request must queue afresh.
        if l.running and l.running.key == key and not l.running.cancelled then return "running" end
        for _i, job in ipairs(l.queue) do
            if job.key == key then return "queued" end
        end
    end
    return nil
end

-- pending(lane_name) -> tasks waiting plus the one running.
function M.pending(lane_name)
    local l = _lanes[lane_name]
    if not l then return 0 end
    return #l.queue + (l.running and 1 or 0)
end

-- cancel(lane_name) -> drops the lane's queue and stops its running task.
-- Each dropped task hears on_done(nil, "cancelled").
function M.cancel(lane_name)
    local l = _lanes[lane_name]
    if not l then return end
    local queued = l.queue
    l.queue = {}
    for _i, job in ipairs(queued) do
        for _j, t in ipairs(job.tasks) do
            if t.on_done then pcall(t.on_done, nil, "cancelled") end
        end
    end
    local job = l.running
    if job and job.pid then
        job.cancelled = true
        pcall(function() require("ffi/util").terminateSubProcess(job.pid) end)
    end
end

-- cancelKey(key) -- stop one job, queued or running, and leave the rest of
-- its lane alone (a download the reader stopped from its progress bar).
-- Its tasks hear on_done(nil, "cancelled").
function M.cancelKey(key)
    for _n, l in pairs(_lanes) do
        for i, job in ipairs(l.queue) do
            if job.key == key then
                table.remove(l.queue, i)
                for _j, t in ipairs(job.tasks) do
                    if t.on_done then pcall(t.on_done, nil, "cancelled") end
                end
                return true
            end
        end
        local job = l.running
        if job and job.key == key and job.pid and not job.cancelled then
            job.cancelled = true
            pcall(function() require("ffi/util").terminateSubProcess(job.pid) end)
            return true
        end
    end
    return false
end

-- shutdown() -- KOReader is exiting: stop every child now. A child is in a
-- process group of its own and would otherwise carry on downloading into
-- the library after KOReader has gone. Its pages so far stay, for the next
-- try to pick up.
function M.shutdown()
    for name in pairs(_lanes) do M.cancel(name) end
end

-- Tests.
function M._reset()
    _lanes = {}
    _transport, _curl_bad = nil, false
end
function M._transport() return _transport end

return M
