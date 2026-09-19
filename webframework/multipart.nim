import std/[os, strutils, strformat, tempfiles]
from std/strbasics import add
import common/templates

type
    MultipartEntry* = object
        name*: string
        filename*: string
        contentType*: string
        isFile*: bool
        value*: string
        dataFilePath*: string
        size*: int64

    MultipartError* = object of CatchableError

const
    ChunkSize = 1 shl 16
    MaxHeaderBytes = 64 * 1024
    MaxFieldValueBytes = 1'i64 shl 20
    MaxBoundaryLine = 4096
    MaxParts = 2048

type
    Scanner = ref object
        f: File
        buf: string
        pos: int
        eof: bool

proc fillChunk(s: Scanner) =
    if s.eof: return
    if s.pos > 0:
        s.buf = s.buf.substr(s.pos)
        s.pos = 0
    let start = s.buf.len
    s.buf.setLen(start + ChunkSize)
    let got = s.f.readBuffer(addr s.buf[start], ChunkSize)
    s.buf.setLen(start + got)
    if got == 0: s.eof = true

proc writeExact(f: File, d: openArray[char], lo, hi: int) =
    if f.writeBuffer(unsafeAddr d[lo], hi - lo + 1) != hi - lo + 1:
        raise newException(MultipartError, "failed writing multipart temp file")

proc copyUntilNeedle(s: Scanner, needle: string, sink: proc(d: openArray[char])): bool =
    while true:
        let idx = s.buf.find(needle, s.pos)
        if idx >= 0:
            if idx > s.pos: sink(s.buf.toOpenArray(s.pos, idx - 1))
            s.pos = idx + needle.len
            return true
        if s.eof:
            if s.buf.len > s.pos: sink(s.buf.toOpenArray(s.pos, s.buf.len - 1))
            s.pos = s.buf.len
            return false
        # Hold back the trailing needle.len-1 bytes: they may be the start of a needle that
        # continues into the next chunk.
        let avail = s.buf.len - s.pos
        let keep = min(needle.len - 1, avail)
        let emitEnd = s.buf.len - keep
        if emitEnd > s.pos:
            sink(s.buf.toOpenArray(s.pos, emitEnd - 1))
            s.pos = emitEnd
        fillChunk(s)

proc readLine2(s: Scanner, maxLen: int): tuple[line: string, atEof: bool] =
    var res = ""
    while true:
        let idx = s.buf.find('\n', s.pos)
        if idx >= 0:
            res.add s.buf[s.pos ..< idx]
            s.pos = idx + 1
            if res.len > 0 and res[^1] == '\r': res.setLen(res.len - 1)
            return (res, false)
        if s.buf.len > s.pos:
            res.add s.buf[s.pos ..< s.buf.len]
            s.pos = s.buf.len
        if res.len > maxLen:
            raise newException(MultipartError, "multipart line exceeds maximum length")
        if s.eof:
            return (res, true)
        fillChunk(s)

func extractBoundary(contentTypeHeader: string): string =
    let lower = contentTypeHeader.toLowerAscii()
    const key = "boundary="
    let i = lower.find(key)
    if i < 0: return ""
    var v = contentTypeHeader[(i + key.len) .. ^1].strip()
    if v.len > 0 and v[0] == '"':
        let endq = v.find('"', 1)
        v = if endq > 0: v[1 ..< endq] else: v[1 .. ^1]
    else:
        let semi = v.find(';')
        if semi >= 0: v = v[0 ..< semi]
        v = v.strip()
    v

func parseDisposition(paramsPart: string): tuple[name, filename: string, hasFilename: bool] =
    for rawSeg in paramsPart.split(';'):
        let seg = rawSeg.strip()
        let eq = seg.find('=')
        if eq < 0: continue
        let k = seg[0 ..< eq].strip().toLowerAscii()
        let v = seg[eq + 1 .. ^1].strip().strip(chars = {'"'})
        if k == "name":
            result.name = v
        elif k == "filename":
            result.filename = v
            result.hasFilename = true

proc parseMultipartImpl(result: var seq[MultipartEntry], bodyPath, contentTypeHeader: string) =
    let boundary = extractBoundary(contentTypeHeader)
    if boundary.len == 0:
        raise newException(MultipartError, "no multipart boundary in Content-Type header")

    # A single leading "\n" matches both the spec CRLF delimiter "\r\n--<boundary>" and a
    # tolerated LF-only one. The stray "\r" a CRLF body leaves is trimmed off the part below.
    let needle = "\n--" & boundary

    let f = open(bodyPath, fmRead)
    defer: f.close()

    # Seed with "\n" so the very first delimiter, which has no preceding line break, matches
    # the same needle as every later one.
    let s = Scanner(f: f, buf: "\n", pos: 0, eof: false)

    if not copyUntilNeedle(s, needle, proc(d: openArray[char]) = discard):
        raise newException(MultipartError, "multipart boundary not found in body")

    while true:
        # Per-part caps bound each part's size; without this the part COUNT is unbounded and a
        # 51 MB body of ~6-byte parts allocates ~1 GB of entries.
        if result.len >= MaxParts:
            raise newException(MultipartError, "too many multipart parts")
        let (marker, atEof) = readLine2(s, MaxBoundaryLine)
        let mt = marker.strip()
        if mt.startsWith("--"):
            break
        if atEof:
            break
        var entry = MultipartEntry()
        var pHasFilename = false
        var headerBytes = 0
        while true:
            let (hline, hEof) = readLine2(s, MaxHeaderBytes)
            headerBytes += hline.len + 2
            if headerBytes > MaxHeaderBytes:
                raise newException(MultipartError, "multipart part headers too large")
            if hline.strip().len == 0:
                break
            let colon = hline.find(':')
            if colon >= 0:
                let hname = hline[0 ..< colon].strip().toLowerAscii()
                if hname == "content-disposition":
                    let d = parseDisposition(hline[colon + 1 .. ^1])
                    entry.name = d.name
                    entry.filename = d.filename
                    pHasFilename = d.hasFilename
                elif hname == "content-type":
                    entry.contentType = hline[colon + 1 .. ^1].strip()
            if hEof:
                break
        if pHasFilename:
            entry.isFile = true
            entry.dataFilePath = genTempPath("pastebin-mp-", ".tmp")
            # Register BEFORE streaming so a raise mid-part still exposes this temp file to the
            # caller's cleanup; the size is patched in below.
            result.add entry
            let outF = open(entry.dataFilePath, fmWrite)
            var sz: int64 = 0
            # Hold back one byte: the final byte is the CRLF's stray "\r" for a spec body and
            # must be trimmed, but is genuine content for an LF-only body.
            var heldByte: char
            var hasHeld = false
            block:
                defer: outF.close()
                let sink = proc(d: openArray[char]) =
                    if d.len == 0: return
                    if hasHeld:
                        var one: array[1, char]
                        one[0] = heldByte
                        writeExact(outF, one, 0, 0)
                        sz += 1
                        hasHeld = false
                    if d.len >= 2:
                        writeExact(outF, d, 0, d.len - 2)
                        sz += (d.len - 1)
                    heldByte = d[d.len - 1]
                    hasHeld = true
                discard copyUntilNeedle(s, needle, sink)
                if hasHeld and heldByte != '\r':
                    var one: array[1, char]
                    one[0] = heldByte
                    writeExact(outF, one, 0, 0)
                    sz += 1
            result[^1].size = sz
        else:
            entry.isFile = false
            var val = ""
            let name = entry.name
            let sink = proc(d: openArray[char]) =
                if val.len.int64 + d.len.int64 > MaxFieldValueBytes:
                    raise newException(MultipartError, &"form field '{name}' exceeds maximum size")
                val.add d
            discard copyUntilNeedle(s, needle, sink)
            if val.len > 0 and val[^1] == '\r':
                val.setLen(val.len - 1)
            entry.value = val
            result.add entry

proc cleanupEntries*(entries: seq[MultipartEntry]) =
    for e in entries:
        if e.dataFilePath.len > 0:
            swallowException: removeFile(e.dataFilePath)

proc parseMultipart*(bodyPath: string, contentTypeHeader: string): seq[MultipartEntry] =
    try:
        parseMultipartImpl(result, bodyPath, contentTypeHeader)
    except CatchableError:
        cleanupEntries(result)
        raise
