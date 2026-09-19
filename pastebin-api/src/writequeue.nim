import std/[locks, tables]
import types
import common/templates
referencing blobstore
referencing db

type
  Pending* = ref object

    paste: Paste
    content*: string
    ownerIp: string

var
  gLock: Lock
  gPending: Table[string, Pending]
  gBytes, gMaxBytes: int64
  gQueue: Channel[string]
  gPersister: Thread[void]

initLock(gLock)
gQueue.open()

proc finish(id: string): bool
proc persistLoop() {.thread.}

proc initWriteQueue*(maxBytes: int64) =
  withLock gLock:
    gMaxBytes = maxBytes
  createThread(gPersister, persistLoop)

proc resetForTest*(maxBytes: int64) =

  withLock gLock:
    gPending = initTable[string, Pending]()
    gBytes = 0
    gMaxBytes = maxBytes

proc enqueue*(p: Paste, fullContent, ownerIp: string): bool =

  let cost = fullContent.len.int64
  withLock gLock:
    if gBytes + cost > gMaxBytes: return false
    gPending[p.id] = Pending(paste: p, content: fullContent, ownerIp: ownerIp)
    gBytes += cost
  gQueue.send(p.id)
  true

proc pending*(id: string): Pending =

  withLock gLock:
    result = gPending.getOrDefault(id)

proc cancel*(id: string): bool =

  finish(id)

proc finish(id: string): bool =

  var e: Pending
  withLock gLock:
    if not gPending.pop(id, e): return false
    gBytes -= e.content.len.int64
    return true

proc persistLoop() {.thread.} =

  {.cast(gcsafe).}:
    while true:
      let id = gQueue.recv()
      let e = pending(id)
      if e == nil: continue
      var stored = e.paste
      try:
        if stored.isTruncated:
          let (bid, _) = blobstore.saveFromString(e.content)
          stored.blobId = bid
        db.insertPaste(stored, e.ownerIp)
      except CatchableError:

        if stored.blobId.len > 0: discard blobstore.deleteBlob(stored.blobId)
        discard finish(id)
        continue
      if not finish(id):

        discard db.deletePasteRow(id)
        if stored.blobId.len > 0: discard blobstore.deleteBlob(stored.blobId)
