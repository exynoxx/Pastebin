import std/strformat
import config
import common/templates
referencing blobstore
referencing ntfy
referencing clientip
referencing accesslog
referencing pastecache
referencing writequeue
referencing db
import webframework/server
import endpoints/routes, endpoints/admin/guard

const CacheMaxBytes = 134_217_728   ## 128 MB ceiling on unwritten paste content held in RAM

proc main() =
    let cfg = config.loadConfig()

    db.initDb(cfg.sqlitePath)
    blobstore.initBlobStore(cfg.blobStoragePath)
    writequeue.initWriteQueue(CacheMaxBytes)
    # The read cache holds display shapes only, so a quarter of the write budget is plenty.
    pastecache.initPasteCache(CacheMaxBytes div 4)
    guard.initAdminGuard()
    accesslog.initAccessLog(cfg)
    ntfy.initNtfy(cfg)

    stdout.writeLine(&"pastebin-api (nim) listening on 0.0.0.0:{cfg.port}" &
        &"  db={cfg.sqlitePath}  blobs={cfg.blobStoragePath}" &
        &"  workers={cfg.workerThreads}")
    stdout.flushFile()

    let serverCfg = ServerConfig(
        port: cfg.port,
        numThreads: cfg.workerThreads,
        bodySpillThreshold: InlinePasteMaxBytes,
        maxBodyBytes: cfg.maxRequestBytes,
        requestTimeoutMs: cfg.requestTimeoutMs)
    serve(registerRoutes(), cfg, serverCfg, resolveIp = clientip.resolveClientIp)

when isMainModule:
    main()
