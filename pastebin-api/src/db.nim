import std/[locks, os, strutils, options]
import db_connector/db_sqlite
import types
import common/templates

var
    gDbPath: string
    gWriteLock: Lock

var
    tlConn {.threadvar.}: DbConn
    tlOpen {.threadvar.}: bool

func int64OrZero(cell: string): int64 =

    if cell.len == 0: 0'i64 else: parseBiggestInt(cell).int64

proc openConn(path: string): DbConn =
    result = open(path, "", "", "")

    result.exec(sql"PRAGMA busy_timeout = 5000;")

proc columnExists(db: DbConn, table, column: string): bool =

    for row in db.fastRows(sql("PRAGMA table_info(" & table & ");")):
        if cmpIgnoreCase(row[1], column) == 0:
            return true
    false

proc addColumnIfMissing(db: DbConn, table, column, typ: string) =

    returnif: db.columnExists(table, column)
    db.exec(sql("ALTER TABLE " & table & " ADD COLUMN " & column & " " & typ & ";"))

proc initDb*(sqlitePath: string) =

    gDbPath = sqlitePath
    let dir = parentDir(sqlitePath)
    if dir.len > 0: createDir(dir)
    initLock(gWriteLock)

    let db = openConn(sqlitePath)
    defer: db.close()

    db.exec(sql"PRAGMA journal_mode = WAL;")
    db.exec(sql"PRAGMA synchronous = NORMAL;")

    db.exec(sql"""
        CREATE TABLE IF NOT EXISTS pastes (
                id           TEXT PRIMARY KEY,
                title        TEXT NOT NULL,
                content      TEXT NOT NULL,
                size         INTEGER NOT NULL,
                is_truncated INTEGER NOT NULL,
                created_at   INTEGER NOT NULL,
                blob_id      TEXT NULL,
                visibility   TEXT NOT NULL DEFAULT 'public'
        );
    """)
    db.exec(sql"CREATE INDEX IF NOT EXISTS ix_pastes_created_at ON pastes (created_at DESC);")
    db.exec(sql"""
        CREATE TABLE IF NOT EXISTS files (
                id            TEXT PRIMARY KEY,
                original_name TEXT NOT NULL,
                content_type  TEXT NOT NULL,
                size          INTEGER NOT NULL,
                uploaded_at   INTEGER NOT NULL,
                blob_id       TEXT NOT NULL,
                visibility    TEXT NOT NULL DEFAULT 'public'
        );
    """)

    db.exec(sql"""
        CREATE TABLE IF NOT EXISTS banned_ips (
                ip        TEXT PRIMARY KEY,
                reason    TEXT NOT NULL,
                banned_at INTEGER NOT NULL
        );
    """)

    db.exec(sql"""
        CREATE TABLE IF NOT EXISTS access_log (
                id          INTEGER PRIMARY KEY,   -- rowid: monotonic, and the retention cursor
                at          INTEGER NOT NULL,      -- request arrival, epoch millis UTC
                ip          TEXT NOT NULL,
                verb        TEXT NOT NULL,
                path        TEXT NOT NULL,
                status      INTEGER NOT NULL,
                duration_ms INTEGER NOT NULL
        );
    """)

    db.addColumnIfMissing("pastes", "owner_ip", "TEXT")
    db.addColumnIfMissing("files", "owner_ip", "TEXT")
    db.addColumnIfMissing("pastes", "visibility", "TEXT NOT NULL DEFAULT 'public'")
    db.addColumnIfMissing("files", "visibility", "TEXT NOT NULL DEFAULT 'public'")

    db.exec(sql"CREATE INDEX IF NOT EXISTS ix_pastes_owner_ip ON pastes (owner_ip);")
    db.exec(sql"CREATE INDEX IF NOT EXISTS ix_files_owner_ip ON files (owner_ip);")

proc conn(): DbConn =

    if not tlOpen:
        tlConn = openConn(gDbPath)
        tlOpen = true
    tlConn

proc insertPaste*(p: Paste, ownerIp: string) =

    withLock gWriteLock:
        if p.blobId.len == 0:
            conn().exec(sql"""
                INSERT INTO pastes (id, title, content, size, is_truncated, created_at, blob_id, owner_ip, visibility)
                VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?);
            """, p.id, p.title, p.content, $p.size, $ord(p.isTruncated),
                $p.createdAt, ownerIp, $p.visibility)
        else:
            conn().exec(sql"""
                INSERT INTO pastes (id, title, content, size, is_truncated, created_at, blob_id, owner_ip, visibility)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """, p.id, p.title, p.content, $p.size, $ord(p.isTruncated),
                $p.createdAt, p.blobId.string, ownerIp, $p.visibility)

proc selectPaste*(id: string): Option[Paste] =
    let rows = conn().getAllRows(sql"""
        SELECT id, title, content, size, is_truncated, created_at, blob_id, visibility
        FROM pastes WHERE id = ? LIMIT 1;
    """, id)
    if rows.len == 0: return none(Paste)
    let r = rows[0]
    let paste = Paste(
        id: r[0], title: r[1], content: r[2],
        size: int64OrZero(r[3]),
        isTruncated: int64OrZero(r[4]) != 0,
        createdAt: int64OrZero(r[5]),
        blobId: BlobId(r[6]),
        visibility: types.normalizeVisibility(r[7]))
    some(paste)

proc selectRecentSummaries*(limit: int): seq[PasteSummary] =

    let rows = conn().getAllRows(sql"""
        SELECT id, title, size, created_at, 'paste' AS kind, NULL AS content_type
        FROM pastes WHERE visibility = 'public'
        UNION ALL
        SELECT id, original_name AS title, size, uploaded_at AS created_at, 'file' AS kind, content_type
        FROM files WHERE visibility = 'public'
        ORDER BY created_at DESC LIMIT ?;
    """, $limit)
    for r in rows:
        result.add PasteSummary(
            id: r[0], title: r[1],
            size: int64OrZero(r[2]),
            createdAt: int64OrZero(r[3]), kind: r[4],
            contentType: r[5])

proc selectAllContent*(): seq[AdminContentRow] =

    let rows = conn().getAllRows(sql"""
        SELECT id, 'paste' AS kind, title AS name, '' AS content_type, size, is_truncated,
               blob_id, created_at, visibility, owner_ip
        FROM pastes
        UNION ALL
        SELECT id, 'file' AS kind, original_name AS name, content_type, size, 0 AS is_truncated,
               blob_id, uploaded_at AS created_at, visibility, owner_ip
        FROM files
        ORDER BY created_at DESC;
    """)
    for r in rows:
        result.add AdminContentRow(
            id: r[0], kind: r[1], title: r[2], contentType: r[3],
            size: int64OrZero(r[4]),
            isTruncated: int64OrZero(r[5]) != 0,
            hasBlob: r[6].len > 0,
            createdAt: int64OrZero(r[7]),
            visibility: types.normalizeVisibility(r[8]),
            ownerIp: r[9])

proc deletePasteRow*(id: string): bool =

    var affected: int64 = 0
    withLock gWriteLock:
        affected = conn().execAffectedRows(sql"DELETE FROM pastes WHERE id = ?;", id)
    affected > 0

proc insertFile*(f: StoredFile, ownerIp: string) =

    withLock gWriteLock:
        conn().exec(sql"""
            INSERT INTO files (id, original_name, content_type, size, uploaded_at, blob_id, owner_ip, visibility)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """, f.id, f.originalName, f.contentType, $f.size, $f.uploadedAt, f.blobId.string, ownerIp, $f.visibility)

proc selectFile*(id: string): Option[StoredFile] =
    let rows = conn().getAllRows(sql"""
        SELECT id, original_name, content_type, size, uploaded_at, blob_id, visibility
        FROM files WHERE id = ? LIMIT 1;
    """, id)
    if rows.len == 0: return none(StoredFile)
    let r = rows[0]
    let stored = StoredFile(
        id: r[0], originalName: r[1], contentType: r[2],
        size: int64OrZero(r[3]),
        uploadedAt: int64OrZero(r[4]), blobId: BlobId(r[5]), visibility: types.normalizeVisibility(r[6]))
    some(stored)

proc deleteFileRow*(id: string): bool =

    var affected: int64 = 0
    withLock gWriteLock:
        affected = conn().execAffectedRows(sql"DELETE FROM files WHERE id = ?;", id)
    affected > 0

proc sumUsageForOwner*(ownerIp: string): int64 =

    let v = conn().getValue(sql"""
        SELECT
                (SELECT COALESCE(SUM(size), 0) FROM pastes WHERE owner_ip = ?)
            + (SELECT COALESCE(SUM(size), 0) FROM files  WHERE owner_ip = ?);
    """, ownerIp, ownerIp)
    int64OrZero(v)

proc isIpBanned*(ip: string): bool =

    conn().getValue(sql"SELECT 1 FROM banned_ips WHERE ip = ? LIMIT 1;", ip).len > 0

proc selectBans*(): seq[BannedIp] =

    for r in conn().getAllRows(sql"SELECT ip, reason, banned_at FROM banned_ips ORDER BY banned_at DESC;"):
        result.add BannedIp(ip: r[0], reason: r[1], bannedAt: int64OrZero(r[2]))

proc upsertBan*(ip, reason: string, bannedAt: int64) =

    withLock gWriteLock:
        conn().exec(sql"""
            INSERT INTO banned_ips (ip, reason, banned_at) VALUES (?, ?, ?)
            ON CONFLICT(ip) DO UPDATE SET reason = excluded.reason, banned_at = excluded.banned_at;
        """, ip, reason, $bannedAt)

proc deleteBan*(ip: string): bool =

    var affected: int64 = 0
    withLock gWriteLock:
        affected = conn().execAffectedRows(sql"DELETE FROM banned_ips WHERE ip = ?;", ip)
    affected > 0

proc insertAccessLog*(entries: seq[AccessEntry]) =

    returnif: entries.len == 0
    withLock gWriteLock:
        let db = conn()
        db.exec(sql"BEGIN;")
        try:
            for e in entries:
                db.exec(sql"""
                    INSERT INTO access_log (at, ip, verb, path, status, duration_ms)
                    VALUES (?, ?, ?, ?, ?, ?);
                """, $e.at, e.ip, e.verb, e.path, $e.status, $e.durationMs)
            db.exec(sql"COMMIT;")
        except CatchableError:
            db.exec(sql"ROLLBACK;")
            raise

proc selectRecentAccessLog*(limit: int, beforeId = int64.high): seq[AccessEntry] =

    for r in conn().getAllRows(sql"""
        SELECT id, at, ip, verb, path, status, duration_ms FROM access_log
        WHERE id < ? ORDER BY id DESC LIMIT ?;
    """, $beforeId, $limit):
        result.add AccessEntry(
            id: int64OrZero(r[0]), at: int64OrZero(r[1]), ip: r[2], verb: r[3], path: r[4],
            status: int64OrZero(r[5]).int, durationMs: int64OrZero(r[6]).int)
