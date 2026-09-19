import std/[unittest, os]
import ../src/[config, types, db, accesslog, timeutil]

let tmp = getTempDir() / "pastebin-accesslog-test"
removeDir(tmp)
createDir(tmp)

# A legacy plaintext log: an early line from before status/duration existed, a current one, and junk.
writeFile(tmp / "access.log", """2026-07-07 12:12:18Z 1.2.3.4 GET /api/pastes
2026-07-07 12:12:19Z 5.6.7.8 POST /api/pastes 201 12ms
not an access log line
""")

var cfg: AppConfig
cfg.sqlitePath = tmp / "db.sqlite"
cfg.accessLogPath = tmp / "access.log"
cfg.accessLogFlushMs = 50

db.initDb(cfg.sqlitePath)
initAccessLog(cfg)

suite "accesslog (sqlite)":
  test "imports the legacy plaintext log, newest first":
    let e = recentEntries(10)
    check e.len == 2                                   # the junk line is dropped
    check e[0].ip == "5.6.7.8"
    check e[0].verb == "POST"
    check e[0].status == 201
    check e[0].durationMs == 12
    check e[1].status == 0                             # pre-status line imports with 0
    check timeutil.formatMillisUtc(e[1].at) == "2026-07-07 12:12:18Z"

  test "the legacy file is retired so a restart can't double-import":
    check not fileExists(cfg.accessLogPath)
    check fileExists(cfg.accessLogPath & ".imported")

  test "a batch lands in one transaction, newest first":
    var batch: seq[AccessEntry]
    for i in 1 .. 50:
      batch.add AccessEntry(at: i.int64, ip: "9.9.9.9", verb: "GET", path: "/" & $i,
                            status: 200, durationMs: 1)
    db.insertAccessLog(batch)
    let e = db.selectRecentAccessLog(100)
    check e.len == 52                      # 50 + the 2 imported legacy lines
    check e[0].path == "/50"

  test "paging walks back through every row without gaps or repeats":
    var seen: seq[string]
    var before = int64.high
    while true:
      let page = recentEntries(10, before)
      if page.len == 0: break
      for e in page: seen.add e.path
      before = page[^1].id                 # next page starts below the last row shown
    check seen.len == 52                   # every row, each exactly once
    check seen[0] == "/50"
    check seen[49] == "/1"
