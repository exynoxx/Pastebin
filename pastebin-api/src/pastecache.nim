import std/[locks, tables, options]
import types
import common/templates

type
  CacheEntry = ref object
    paste: Paste
    bytes: int64
    prev, next: CacheEntry

  Lru = object
    table: Table[string, CacheEntry]
    head, tail: CacheEntry
    bytes, maxBytes: int64

proc unlink(lru: var Lru, e: CacheEntry) =
  if e.prev != nil: e.prev.next = e.next else: lru.head = e.next
  if e.next != nil: e.next.prev = e.prev else: lru.tail = e.prev
  e.prev = nil
  e.next = nil

proc pushFront(lru: var Lru, e: CacheEntry) =
  e.prev = nil
  e.next = lru.head
  if lru.head != nil: lru.head.prev = e
  lru.head = e
  if lru.tail == nil: lru.tail = e

proc remove(lru: var Lru, e: CacheEntry) =
  lru.unlink(e)
  lru.table.del(e.paste.id)
  lru.bytes -= e.bytes

proc reset(lru: var Lru, maxBytes: int64) =

  var e = lru.head
  while e != nil:
    let nxt = e.next
    e.prev = nil
    e.next = nil
    e = nxt
  lru.head = nil
  lru.tail = nil
  lru.table = initTable[string, CacheEntry]()
  lru.bytes = 0
  lru.maxBytes = maxBytes

var
  gLock: Lock
  gLru: Lru

initLock(gLock)

proc initPasteCache*(maxBytes: int64) =
  withLock gLock:
    gLru.reset(maxBytes)

proc put*(p: Paste) =

  let cost = p.content.len.int64
  withLock gLock:
    returnif: cost > gLru.maxBytes
    if gLru.table.hasKey(p.id): gLru.remove(gLru.table[p.id])
    while gLru.bytes + cost > gLru.maxBytes and gLru.tail != nil:
      gLru.remove(gLru.tail)
    let e = CacheEntry(paste: p, bytes: cost)
    gLru.table[p.id] = e
    gLru.pushFront(e)
    gLru.bytes += cost

proc get*(id: string): Option[Paste] =

  withLock gLock:
    if not gLru.table.hasKey(id): return none(Paste)
    let e = gLru.table[id]
    if gLru.head != e:
      gLru.unlink(e)
      gLru.pushFront(e)
    result = some(e.paste)

proc remove*(id: string) =
  withLock gLock:
    if gLru.table.hasKey(id): gLru.remove(gLru.table[id])
