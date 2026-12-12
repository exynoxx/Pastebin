import std/[options, strutils]
import ../routes
import ../../types
import downloadFile

# The stored Content-Type is whatever the uploader claimed, and /raw shares the SPA's origin:
# rendering text/html or SVG inline would be stored XSS. Only types a browser can't script are
# served inline; other text shows as plain text, anything else is forced to download.
const inlineSafe = ["image/png", "image/jpeg", "image/gif", "image/webp", "image/avif",
                    "application/pdf", "text/plain", "audio/mpeg", "audio/ogg", "video/mp4", "video/webm"]

proc handleViewFile*(ctx: Ctx, id: string) =
    let dd = resolveDownload(id).getOr404(ctx, "File not found")
    let mime = dd.contentType.split(';')[0].strip.toLowerAscii
    if mime in inlineSafe:
        ctx.req.respondFile(dd.blobPath, mime,
            rangeHeader = ctx.req.header("Range"), noSniff = true)
    elif mime.startsWith("text/"):
        ctx.req.respondFile(dd.blobPath, "text/plain; charset=utf-8",
            rangeHeader = ctx.req.header("Range"), noSniff = true)
    else:
        ctx.req.respondFile(dd.blobPath, "application/octet-stream",
            rangeHeader = ctx.req.header("Range"), noSniff = true,
            contentDisposition = contentDispositionAttachment(dd.fileName))
