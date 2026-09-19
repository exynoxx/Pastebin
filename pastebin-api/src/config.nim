import std/[os, strutils]

type
    AppConfig* = object

        maxRequestBytes*: int64
        inlinePasteMaxBytes*: int
        maxStorageBytesPerIp*: int64
        maxFileUploadBytes*: int64

        cacheMaxBytes*: int64

        ntfyServerUrl*: string
        ntfyTopic*: string
        publicBaseUrl*: string

        adminToken*: string

        sqlitePath*: string
        blobStoragePath*: string
        port*: int
        workerThreads*: int
        requestTimeoutMs*: int
        accessLogPath*: string
        accessLogFlushMs*: int

proc getLong(key: string, fallback: int64): int64 =

    let v = getEnv(key)
    if v.len == 0: return fallback
    try: parseBiggestInt(v.strip())
    except ValueError: fallback

proc loadConfig*(): AppConfig =

    result.maxRequestBytes         = getLong("MAX_REQUEST_BYTES", 53_477_376)
    result.inlinePasteMaxBytes     = getLong("INLINE_PASTE_MAX_BYTES", 262_144).int
    result.maxStorageBytesPerIp    = getLong("MAX_STORAGE_BYTES_PER_IP", 104_857_600)
    result.maxFileUploadBytes      = getLong("MAX_FILE_UPLOAD_BYTES", 52_428_800)
    result.ntfyServerUrl           = getEnv("NTFY_SERVER_URL", "https://ntfy.sh")
    result.ntfyTopic               = getEnv("NTFY_TOPIC", "")
    result.publicBaseUrl           = getEnv("PUBLIC_BASE_URL", "https://rpi.deer-hue.ts.net")
    result.adminToken              = getEnv("ADMIN_TOKEN", "")
    result.sqlitePath              = getEnv("SQLITE_PATH", "/data/db/pastebin.db")
    result.blobStoragePath         = getEnv("BLOB_STORAGE_PATH", "/data/blobs")
    result.port                    = getLong("PORT", 8080).int
    result.workerThreads           = getLong("WORKER_THREADS", 8).int
    result.requestTimeoutMs        = getLong("REQUEST_TIMEOUT_MS", 30_000).int
    result.accessLogPath           = getEnv("ACCESS_LOG_PATH", "")
    result.accessLogFlushMs        = getLong("ACCESS_LOG_FLUSH_MS", 30_000).int
    result.cacheMaxBytes           = getLong("CACHE_MAX_BYTES", 134_217_728)
