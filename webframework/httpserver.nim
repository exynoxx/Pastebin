import std/[net, os, strutils, tempfiles, uri, json, httpcore]
from std/strbasics import add
from std/posix import Timeval, Time, Suseconds, Socklen, setsockopt,
    SOL_SOCKET, SO_RCVTIMEO, SO_SNDTIMEO
import common/templates

type
    Request* = ref object
        httpMethod*: string
        path*: string
        rawQuery*: string
        headers*: HttpHeaders
        body*: string
        bodyFilePath*: string
        remoteAddress*: string
        socket: Socket
        responded: bool
        statusCode*: int

    RequestHandler* = proc(req: Request) {.nimcall, gcsafe.}

const
    RecvChunk = 64 * 1024
    SendChunk = 1 shl 20

var
    gHandler: RequestHandler
    gBodySpillThreshold: int
    gMaxBodyBytes: int64
    gRequestTimeoutMs: int

var
    gRecvBuf {.threadvar.}: string
    gSendBuf {.threadvar.}: string

func header*(req: Request, name: string): string =
    req.headers.getOrDefault(name)

proc bodyString*(req: Request): string =
    if req.bodyFilePath.len > 0: readFile(req.bodyFilePath) else: req.body

proc bodyLen*(req: Request): int64 =
    if req.bodyFilePath.len > 0: getFileSize(req.bodyFilePath) else: req.body.len.int64

proc bodyFile*(req: Request): string =
    if req.bodyFilePath.len == 0:
        let p = genTempPath("pb-body-", ".tmp")
        writeFile(p, req.body)
        req.bodyFilePath = p
        req.body = ""
    req.bodyFilePath

func queryParam*(req: Request, name: string): string =
    if req.rawQuery.len == 0: return ""
    for (k, v) in decodeQuery(req.rawQuery):
        if k == name:
            return v
    ""

proc sendAll(sock: Socket, buf: pointer, size: int) =
    ## The raw pointer `send` may short-write.
    var sent = 0
    while sent < size:
        let n = sock.send(cast[pointer](cast[uint](buf) + sent.uint), size - sent)
        if n <= 0: break
        sent += n

func buildHead(code: int, headers: seq[(string, string)]): string =
    result = "HTTP/1.1 " & $code.HttpCode & "\r\n"
    for (k, v) in headers:
        result.add k & ": " & v & "\r\n"
    result.add "Connection: close\r\n\r\n"

proc writeStatusAndHeaders(req: Request, code: int,
                           headers: seq[(string, string)]) =
    req.statusCode = code
    req.socket.send(buildHead(code, headers))

proc respond*(req: Request, statusCode: int, body: string,
              contentType = "application/json; charset=utf-8",
              extraHeaders: openArray[(string, string)] = []) =
    if req.responded: return
    req.responded = true
    req.statusCode = statusCode
    var hs: seq[(string, string)]
    hs.add ("Content-Type", contentType)
    hs.add ("Content-Length", $body.len)
    for h in extraHeaders: hs.add h
    swallowException:
        var msg = buildHead(statusCode, hs)
        msg.add body
        req.socket.send(msg)

func parseSingleRange(rangeHeader: string, size: int64):
        tuple[ok, satisfiable: bool, first, last: int64] =
    result = (false, false, 0'i64, 0'i64)
    const prefix = "bytes="
    if not rangeHeader.toLowerAscii().startsWith(prefix): return
    let spec = rangeHeader[prefix.len .. ^1].strip()
    if spec.len == 0 or ',' in spec: return   # multi-range unsupported
    let dash = spec.find('-')
    if dash < 0: return
    let startStr = spec[0 ..< dash].strip()
    let endStr = spec[dash + 1 .. ^1].strip()
    var first, last: int64
    try:
        if startStr.len == 0:
            if endStr.len == 0: return
            let suffix = parseBiggestInt(endStr).int64
            if suffix <= 0: return (true, false, 0'i64, 0'i64)
            first = max(0'i64, size - suffix)
            last = size - 1
        else:
            first = parseBiggestInt(startStr).int64
            last = if endStr.len > 0: parseBiggestInt(endStr).int64 else: size - 1
    except ValueError:
        return
    if first > last or first < 0: return
    if first >= size: return (true, false, 0'i64, 0'i64)
    if last >= size: last = size - 1
    result = (true, true, first, last)

proc streamFileRange(sock: Socket, f: File, first, count: int64) =
    f.setFilePos(first)
    var remaining = count
    if gSendBuf.len < SendChunk: gSendBuf.setLen(SendChunk)
    while remaining > 0:
        let want = int(min(remaining, SendChunk.int64))
        let n = f.readBuffer(addr gSendBuf[0], want)
        if n <= 0: break
        sock.sendAll(addr gSendBuf[0], n)
        remaining -= n

proc respondFile*(req: Request, path, contentType: string,
                  rangeHeader = "", contentDisposition = "", noSniff = false) =
    if req.responded: return
    req.responded = true

    var f: File
    if not open(f, path, fmRead):
        req.statusCode = 404
        let body = $(%*{"error": "Not found"})
        swallowException:
            var msg = buildHead(404,
                @[("Content-Type", "application/json; charset=utf-8"),
                    ("Content-Length", $body.len)])
            msg.add body
            req.socket.send(msg)
        return
    defer: f.close()

    let size = f.getFileSize()
    var hs: seq[(string, string)]
    hs.add ("Content-Type", contentType)
    hs.add ("Accept-Ranges", "bytes")
    if contentDisposition.len > 0: hs.add ("Content-Disposition", contentDisposition)
    if noSniff: hs.add ("X-Content-Type-Options", "nosniff")

    swallowException:
        let r = parseSingleRange(rangeHeader, size)
        if r.ok and not r.satisfiable:
            hs.add ("Content-Range", "bytes */" & $size)
            hs.add ("Content-Length", "0")
            writeStatusAndHeaders(req, 416, hs)
            return
        if r.ok and r.satisfiable:
            let count = r.last - r.first + 1
            hs.add ("Content-Range", "bytes " & $r.first & "-" & $r.last & "/" & $size)
            hs.add ("Content-Length", $count)
            writeStatusAndHeaders(req, 206, hs)
            streamFileRange(req.socket, f, r.first, count)
        else:
            hs.add ("Content-Length", $size)
            writeStatusAndHeaders(req, 200, hs)
            streamFileRange(req.socket, f, 0, size)

proc parseRequestLineAndHeaders(req: Request, headerText: string): bool =
    let lines = headerText.splitLines()
    let parts = lines[0].split(' ')
    if parts.len < 2 or parts[0].len == 0 or parts[1].len == 0: return false
    req.httpMethod = parts[0]
    let q = parts[1].find('?')
    if q >= 0:
        req.path = parts[1][0 ..< q].decodeUrl()
        req.rawQuery = parts[1][q + 1 .. ^1]
    else:
        req.path = parts[1].decodeUrl()

    for i in 1 ..< lines.len:
        if ':' notin lines[i]: continue
        let (key, values) = parseHeader(lines[i])
        # parseHeader splits a comma-separated value; rejoin so lookups see the raw header.
        if key.len > 0: req.headers.add(key, values.join(", ").strip())
    true

proc setSocketTimeouts(sock: Socket, timeoutMs: int) =
    ## The server's ONLY request timeout: without it a slowloris client pins one of the few
    ## worker threads forever.
    if timeoutMs <= 0: return
    var tv = Timeval(tv_sec: Time(timeoutMs div 1000),
                     tv_usec: Suseconds((timeoutMs mod 1000) * 1000))
    let fd = sock.getFd()
    discard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, addr tv, Socklen(sizeof(tv)))
    discard setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, addr tv, Socklen(sizeof(tv)))

proc handleConnection(sock: Socket, remote: string) =
    var req = Request(socket: sock, remoteAddress: remote, headers: newHttpHeaders())
    var bodyTemp = ""
    setSocketTimeouts(sock, gRequestTimeoutMs)
    try:
        if gRecvBuf.len < RecvChunk: gRecvBuf.setLen(RecvChunk)
        var pending = ""
        var headerEnd = -1
        var readTimedOut = false
        while headerEnd < 0:
            let n = sock.recv(addr gRecvBuf[0], RecvChunk)
            if n <= 0:
                readTimedOut = n < 0
                break
            pending.add gRecvBuf.toOpenArray(0, n - 1)
            headerEnd = pending.find("\r\n\r\n")
            if pending.len > 64 * 1024 and headerEnd < 0:
                req.respond(400, $(%*{"error": "Header too large"}))
                return
        if headerEnd < 0:
            if readTimedOut: req.respond(408, $(%*{"error": "Request timeout"}))
            return
        let headerText = pending[0 ..< headerEnd]
        var leftover = pending[headerEnd + 4 .. ^1]
        if not parseRequestLineAndHeaders(req, headerText):
            req.respond(400, $(%*{"error": "Bad request"}))
            return
        var contentLength: int64 = 0
        let clStr = req.header("Content-Length")
        if clStr.len > 0:
            try: contentLength = parseBiggestInt(clStr).int64
            except ValueError: contentLength = 0
        if contentLength > gMaxBodyBytes:
            req.respond(413, $(%*{"error": "Payload too large"}))
            return
        if contentLength > 0:
            if contentLength > gBodySpillThreshold.int64:
                bodyTemp = genTempPath("pb-body-", ".tmp")
                req.bodyFilePath = bodyTemp
                let outF = open(bodyTemp, fmWrite)
                var received: int64 = 0
                if leftover.len > 0:
                    discard outF.writeBuffer(addr leftover[0], leftover.len)
                    received = leftover.len.int64
                while received < contentLength:
                    let want = int(min((contentLength - received), RecvChunk.int64))
                    let n = sock.recv(addr gRecvBuf[0], want)
                    if n <= 0: break
                    discard outF.writeBuffer(addr gRecvBuf[0], n)
                    received += n
                outF.close()
                if received < contentLength:
                    # Never dispatch a truncated request.
                    req.respond(408, $(%*{"error": "Request timeout"}))
                    return
            else:
                req.body = leftover
                while req.body.len.int64 < contentLength:
                    let want = int(min((contentLength - req.body.len.int64), RecvChunk.int64))
                    let n = sock.recv(addr gRecvBuf[0], want)
                    if n <= 0: break
                    req.body.add gRecvBuf.toOpenArray(0, n - 1)
                if req.body.len.int64 < contentLength:
                    req.respond(408, $(%*{"error": "Request timeout"}))
                    return
        gHandler(req)
        if not req.responded:
            req.respond(500, $(%*{"error": "No response"}))
    except CatchableError:
        swallowException:
            if not req.responded: req.respond(500, $(%*{"error": "Internal server error"}))
    finally:
        if req.bodyFilePath.len > 0:
            swallowException: removeFile(req.bodyFilePath)
        swallowException: sock.close()

var gListener: Socket

proc workerLoop() {.thread.} =
    # The globals are set once in listenAndServe() before any worker starts and only read here;
    # accept() is thread-safe on Linux.
    {.cast(gcsafe).}:
        while true:
            var client: Socket
            var address = ""
            try:
                gListener.acceptAddr(client, address)
            except CatchableError:
                continue
            handleConnection(client, address)

proc listenAndServe*(port: int, numThreads: int, bodySpillThreshold: int,
                     maxBodyBytes: int64, requestTimeoutMs: int, handler: RequestHandler) =
    gHandler = handler
    gBodySpillThreshold = bodySpillThreshold
    gMaxBodyBytes = maxBodyBytes
    gRequestTimeoutMs = requestTimeoutMs

    # buffered = false is REQUIRED: on a buffered socket this server's raw recv + manual send
    # + immediate close discards the response (client sees a reset). acceptAddr inherits it.
    gListener = newSocket(buffered = false)
    gListener.setSockOpt(OptReuseAddr, true)
    gListener.bindAddr(Port(port), "0.0.0.0")
    gListener.listen()

    let n = max(1, numThreads)
    var threads = newSeq[Thread[void]](n)
    for i in 0 ..< n:
        createThread(threads[i], workerLoop)
    joinThreads(threads)
