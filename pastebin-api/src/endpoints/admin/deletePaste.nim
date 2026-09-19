import std/[json, options]
import ../routes, guard
import ../../types
referencing db
referencing blobstore
referencing pastecache
referencing writequeue

proc handleAdminDeletePaste*(ctx: Ctx, id: string) =
    returnif: not ctx.requireAdmin()
    let wasQueued = writequeue.cancel(id)
    pastecache.remove(id)
    let p = db.selectPaste(id)
    if p.isSome and p.get.blobId.len > 0:
        discard blobstore.deleteBlob(p.get.blobId)
    if db.deletePasteRow(id) or wasQueued:
        ctx.req.respond(200, $(%*{"message": "Paste deleted successfully"}))
    else:
        ctx.respondError(404, "Paste not found")
