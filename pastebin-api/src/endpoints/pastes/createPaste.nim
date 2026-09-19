import std/[json, strutils, unicode]
import ../routes
import ../../types, ../../apperrors
referencing quota
referencing ntfy
referencing timeutil
referencing ids
referencing pastecache
referencing writequeue

const
    PastePreviewChars = 8_192
    TitleMaxChars = 100

func capTitle(s: string): string
func deriveTitle(content: string): string
func buildPreview(content: string, previewChars: int): string

proc createPasteRecord*(cfg: AppConfig, title, content, visibilityIn, ownerIp: string): Paste =

    let id = ids.newId()
    let ttl = if title.strip().len == 0: deriveTitle(content)
              else: capTitle(title.strip())
    let byteCount = content.len.int64
    let visibility = types.normalizeVisibility(visibilityIn)

    quota.ensureWithinQuota(ownerIp, byteCount, cfg.maxStorageBytesPerIp)

    var p = Paste(id: id, title: ttl, size: byteCount, visibility: visibility, createdAt: timeutil.nowMillis())
    if byteCount <= config.InlinePasteMaxBytes:
        p.content = content
        p.isTruncated = false
        p.blobId = BlobId("")
    else:
        p.content = buildPreview(content, PastePreviewChars)
        p.isTruncated = true
        p.blobId = BlobId("")

    if not writequeue.enqueue(p, content, ownerIp):
        raise newException(CacheFullError, "Server is at capacity. Please retry shortly.")
    pastecache.put(p)
    ntfy.notifyPasteCreated(p)
    p

proc handleCreatePaste*(ctx: Ctx) =

    let root = parseJsonBodyOr400(ctx)
    let content = root{"content"}.getStr("")
    if content.strip().len == 0:
        ctx.respondError(400, "Content cannot be empty")
        return
    let title = root{"title"}.getStr("")
    let visibility = root{"visibility"}.getStr("public")
    try:
        let p = createPasteRecord(ctx.cfg, title, content, visibility, ctx.ip)
        ctx.req.respond(200, $(%*{"id": p.id}))
    except PayloadTooLargeError as e:
        ctx.respondError(413, e.msg)
    except CacheFullError as e:
        ctx.req.respond(429, errorJson(e.msg), extraHeaders = [("Retry-After", "5")])

func capTitle(s: string): string =

    if s.runeLen <= TitleMaxChars: s
    else: s.runeSubStr(0, TitleMaxChars).strip(leading = false, trailing = true) & "…"

func deriveTitle(content: string): string =

    var firstLine = ""
    for rawLine in content.split('\n'):
        let line = rawLine.strip()
        if line.len > 0:
            firstLine = line
            break
    if firstLine.len == 0:
        return "Untitled"
    capTitle(firstLine)

func buildPreview(content: string, previewChars: int): string =
    if content.runeLen <= previewChars:
        return content
    content.runeSubStr(0, previewChars) &
        "\n\n… (truncated — open the raw view for the full content)"
