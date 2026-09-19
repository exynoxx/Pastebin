import std/[options, strutils]
import ../routes
import ../../types
referencing db
referencing blobstore

func contentDispositionAttachment*(name: string): string =

    const attrChars = {'A'..'Z', 'a'..'z', '0'..'9',
                       '!', '#', '$', '&', '+', '-', '.', '^', '_', '`', '|', '~'}
    var ascii = ""
    var encoded = ""
    for ch in name:
        let b = ord(ch)
        if ch in attrChars:
            encoded.add ch
        else:
            encoded.add '%'
            encoded.add toHex(b, 2)
        if b >= 0x20 and b < 0x7f and ch notin {'"', '\\'}:
            ascii.add ch
    if ascii.len == 0: ascii = "download"
    "attachment; filename=\"" & ascii & "\"; filename*=UTF-8''" & encoded

proc resolveDownload*(fileId: string): Option[DownloadData] =

    let fo = db.selectFile(fileId)
    if fo.isNone: return none(DownloadData)
    let f = fo.get
    if f.blobId.len == 0 or not blobstore.blobExists(f.blobId): return none(DownloadData)
    some(DownloadData(blobPath: blobstore.blobPath(f.blobId),
        contentType: f.contentType, fileName: f.originalName))

proc handleDownloadFile*(ctx: Ctx, id: string) =
    let dd = resolveDownload(id).getOr404(ctx, "File not found")
    let disposition = contentDispositionAttachment(dd.fileName)
    ctx.req.respondFile(dd.blobPath, dd.contentType,
        rangeHeader = ctx.req.header("Range"), contentDisposition = disposition)
