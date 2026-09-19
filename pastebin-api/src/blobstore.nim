import std/[os, strutils, sysrand]
import types

var gRoot: string

proc initBlobStore*(root: string) =
    gRoot = root
    createDir(root)

proc newBlobId*(): BlobId =

    var buf = newString(16)
    doAssert urandom(buf.toOpenArrayByte(0, buf.high)), "CSPRNG unavailable"
    BlobId(buf.toHex.toLowerAscii)

proc pathFor(blobId: BlobId, ensureDir = false): string =
    let s = blobId.string
    let shard = if s.len >= 2: s[0 .. 1] else: "00"
    let dir = gRoot / shard
    if ensureDir: createDir(dir)
    dir / s

proc blobPath*(blobId: BlobId): string = pathFor(blobId)
proc blobExists*(blobId: BlobId): bool = fileExists(pathFor(blobId))

proc deleteBlob*(blobId: BlobId): bool =
    let p = pathFor(blobId)
    if not fileExists(p): return false
    removeFile(p)
    true

proc saveFromString*(data: string): tuple[blobId: BlobId, size: int64] =

    let blobId = newBlobId()
    let finalPath = pathFor(blobId, ensureDir = true)
    let tmpPath = finalPath & ".tmp"
    writeFile(tmpPath, data)
    moveFile(tmpPath, finalPath)
    (blobId, data.len.int64)

proc saveFromFile*(srcPath: string): tuple[blobId: BlobId, size: int64] =

    let blobId = newBlobId()
    let finalPath = pathFor(blobId, ensureDir = true)
    let tmpPath = finalPath & ".tmp"
    copyFile(srcPath, tmpPath)
    let total = getFileSize(tmpPath)
    moveFile(tmpPath, finalPath)
    (blobId, total)
