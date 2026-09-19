## Access log: one `access_log` row per request — `at ip verb path status duration_ms`.
##
## Registered as the OUTERMOST global middleware (before rate limiting — see endpoints/routes.nim),
## so it records EVERY access, including requests the rate limiter sheds (503) or that 404. The
## timestamp is captured on the way in (arrival time), but the entry is buffered on the way OUT — in a
## `finally` around `next()` — so it can carry the status the chain actually produced. Because it wraps
## `next()`, a downstream short-circuit, or a handler that throws, still leaves a record; when the chain
## unwinds without writing a status (unhandled error / no response) the server sends 500, so we log 500.
##
## Entries accumulate in an in-memory buffer and a background thread writes them to SQLite in one
## batched transaction every `flushMs` — NOT one INSERT per request, which is the whole point of the
## buffer: the log stays cheap under load and is still queryable within a few seconds. Trade-off
## (unchanged from the plaintext era): a hard crash loses the last sub-`flushMs` window of entries.
##
## Rows are kept forever — the old size-based file rotation and the external prune cron it needed
## are both gone (see db.insertAccessLog for the growth math). Empty `accessLogPath` => disabled.
##
## Legacy: the log used to be plaintext files under `accessLogPath`. Those are imported into SQLite
## once at startup and retired (`.imported`) — see importLegacyFiles. The path itself now only names
## that legacy file and doubles as the on/off switch.
##
## Under Nim's shared-heap ORC the buffer is reachable from all worker threads and the flusher
## thread, so a single process-wide lock guards it. SQLite writes happen OUTSIDE that lock (the
## buffer is swapped out first), so a request thread never waits on the database.

import std/[os, locks, strutils, times, monotimes, algorithm]
import config, types
import common/templates
referencing timeutil
referencing db
import webframework/[context, middleware]

var
    gLock: Lock
    gEnabled: bool
    gFlushMs: int
    gBuf: seq[AccessEntry]  ## unwritten entries
    gFlusher: Thread[void]

# Bodies live at the bottom so the public API reads first; Nim needs them declared before use.
proc flushBuffer()
proc importLegacyFiles(path: string)
proc parseLegacyLine(line: string): AccessEntry
proc flushLoop() {.thread.}

# ---- public API ------------------------------------------------------------

proc initAccessLog*(cfg: AppConfig) =
    ## Import any leftover plaintext log, then start the periodic flusher. No-op when disabled.
    ## Runs after db.initDb (see main.nim) — the table has to exist first.
    gEnabled = cfg.accessLogPath.len > 0
    returnif: not gEnabled
    gFlushMs = max(1, cfg.accessLogFlushMs)
    initLock(gLock)
    importLegacyFiles(cfg.accessLogPath)
    createThread(gFlusher, flushLoop)

func accessLog*(): Middleware[AppConfig] =
    ## Request middleware: run the chain, then buffer one entry. The background flusher batches it
    ## into SQLite (see flushLoop).
    result = proc(ctx: Ctx[AppConfig], next: Next) {.gcsafe.} =
        {.cast(gcsafe).}:
            if not gEnabled:
                next()
                return
            let at = timeutil.nowMillis()           # arrival time, before the chain runs
            let started = getMonoTime()             # monotonic: elapsed is immune to clock changes
            try:
                next()
            finally:
                # statusCode is 0 if the chain unwound without writing one (throw / no response);
                # the server responds 500 in that case, so log 500.
                let entry = AccessEntry(
                    at: at, ip: ctx.ip, verb: ctx.httpMethod, path: ctx.path,
                    status: if ctx.req.statusCode != 0: ctx.req.statusCode else: 500,
                    durationMs: (getMonoTime() - started).inMilliseconds.int)
                withLock gLock:
                    gBuf.add entry

proc recentEntries*(limit: int, beforeId = int64.high): seq[AccessEntry] =
    ## One newest-first page for the admin view, older than `beforeId` (see db.selectRecentAccessLog).
    ## Drains the buffer first so the last few seconds are included; a request logged between the
    ## drain and the read simply shows up on the next read.
    returnif: not gEnabled
    flushBuffer()
    db.selectRecentAccessLog(limit, beforeId)

# ---- private helpers -------------------------------------------------------

proc flushLoop() {.thread.} =
    ## Background thread: every gFlushMs, write the buffered entries. Runs for the life of the process.
    {.cast(gcsafe).}:
        while true:
            sleep(gFlushMs)
            flushBuffer()

proc flushBuffer() =
    ## Swap the buffer out under the lock, then write outside it — request threads only ever wait on
    ## the swap, never on SQLite. Losing the batch to a DB error is the same accepted loss as a crash
    ## inside the flush window, so it is swallowed rather than crashing the flusher thread.
    var batch: seq[AccessEntry]
    withLock gLock:
        if gBuf.len == 0: return
        batch = move(gBuf)
        gBuf = @[]
    swallowException: db.insertAccessLog(batch)

proc importLegacyFiles(path: string) =
    ## One-time migration: fold the plaintext log — and any `<path>.<n>` the old size-rotation left
    ## behind — into SQLite, oldest file first (rotated ones are older than the active file), then
    ## retire each as `<file>.imported` so a restart can't double-import. Nothing to import is the
    ## steady state.
    let dir = parentDir(path)
    var rotated: seq[(int, string)]
    if dir.len == 0 or dirExists(dir):
        let prefix = extractFilename(path) & "."
        for _, entry in walkDir(if dir.len > 0: dir else: "."):
            let name = extractFilename(entry)
            if not name.startsWith(prefix): continue
            try: rotated.add (parseInt(name[prefix.len .. ^1]), entry)
            except ValueError: discard      # not a rotation number (e.g. `.imported`) — leave it
    rotated.sort()

    var files: seq[string]
    for (_, f) in rotated: files.add f
    if fileExists(path): files.add path      # the active file is the newest
    for f in files:
        var batch: seq[AccessEntry]
        for line in lines(f):
            let e = parseLegacyLine(line)
            if e.at != 0: batch.add e        # at == 0 => unparseable, drop it
        db.insertAccessLog(batch)
        moveFile(f, f & ".imported")

proc parseLegacyLine(line: string): AccessEntry =
    ## Decode one plaintext line, `timestamp ip method path status durationms`. The timestamp holds a
    ## space (`date time`) and paths are URL-encoded (never contain one), so a plain split gives
    ## exactly 7 tokens — except for the earliest lines, written before the status/duration fields
    ## existed, which have 5 and import with both set to 0. Returns `at == 0` for a line we can't read.
    let p = line.split(' ')
    returnif: p.len < 5
    try:
        result.at = timeutil.parseMillisUtc(p[0] & " " & p[1])
        result.ip = p[2]
        result.verb = p[3]
        result.path = p[4]
        if p.len >= 7:
            result.status = parseInt(p[5])
            result.durationMs = parseInt(p[6].strip(leading = false, chars = {'m', 's'}))
    except CatchableError:
        result.at = 0
