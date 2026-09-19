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
    gBuf: seq[AccessEntry]
    gFlusher: Thread[void]

proc flushBuffer()
proc importLegacyFiles(path: string)
proc parseLegacyLine(line: string): AccessEntry
proc flushLoop() {.thread.}

proc initAccessLog*(cfg: AppConfig) =

    gEnabled = cfg.accessLogPath.len > 0
    returnif: not gEnabled
    gFlushMs = max(1, cfg.accessLogFlushMs)
    initLock(gLock)
    importLegacyFiles(cfg.accessLogPath)
    createThread(gFlusher, flushLoop)

func accessLog*(): Middleware[AppConfig] =

    result = proc(ctx: Ctx[AppConfig], next: Next) {.gcsafe.} =
        {.cast(gcsafe).}:
            if not gEnabled:
                next()
                return
            let at = timeutil.nowMillis()
            let started = getMonoTime()
            try:
                next()
            finally:

                let entry = AccessEntry(
                    at: at, ip: ctx.ip, verb: ctx.httpMethod, path: ctx.path,
                    status: if ctx.req.statusCode != 0: ctx.req.statusCode else: 500,
                    durationMs: (getMonoTime() - started).inMilliseconds.int)
                withLock gLock:
                    gBuf.add entry

proc recentEntries*(limit: int, beforeId = int64.high): seq[AccessEntry] =

    returnif: not gEnabled
    flushBuffer()
    db.selectRecentAccessLog(limit, beforeId)

proc flushLoop() {.thread.} =

    {.cast(gcsafe).}:
        while true:
            sleep(gFlushMs)
            flushBuffer()

proc flushBuffer() =

    var batch: seq[AccessEntry]
    withLock gLock:
        if gBuf.len == 0: return
        batch = move(gBuf)
        gBuf = @[]
    swallowException: db.insertAccessLog(batch)

proc importLegacyFiles(path: string) =

    let dir = parentDir(path)
    var rotated: seq[(int, string)]
    if dir.len == 0 or dirExists(dir):
        let prefix = extractFilename(path) & "."
        for _, entry in walkDir(if dir.len > 0: dir else: "."):
            let name = extractFilename(entry)
            if not name.startsWith(prefix): continue
            try: rotated.add (parseInt(name[prefix.len .. ^1]), entry)
            except ValueError: discard
    rotated.sort()

    var files: seq[string]
    for (_, f) in rotated: files.add f
    if fileExists(path): files.add path
    for f in files:
        var batch: seq[AccessEntry]
        for line in lines(f):
            let e = parseLegacyLine(line)
            if e.at != 0: batch.add e
        db.insertAccessLog(batch)
        moveFile(f, f & ".imported")

proc parseLegacyLine(line: string): AccessEntry =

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
