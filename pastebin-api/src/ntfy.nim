import std/[httpclient, json, strutils, strformat]
import config, types
import common/templates

type NtfyMsg = object
    title, message, click: string

var
    gChan: Channel[NtfyMsg]
    gThread: Thread[void]
    gServer, gTopic, gPublicBase: string
    gEnabled: bool

proc worker() {.thread.} =

    {.cast(gcsafe).}:

        let client = newHttpClient(timeout = 5000)
        client.headers = newHttpHeaders({"Content-Type": "application/json"})
        defer: client.close()
        while true:
            let msg = gChan.recv()
            swallowException:
                let payload = %*{
                    "topic": gTopic,
                    "title": msg.title,
                    "message": msg.message,
                    "click": msg.click,
                    "tags": ["memo"],
                    "priority": 3,
                }
                discard client.request(gServer, HttpPost, body = $payload)

proc initNtfy*(cfg: AppConfig) =
    gServer = cfg.ntfyServerUrl.strip(leading = false, trailing = true, {'/'})
    gTopic = cfg.ntfyTopic
    gPublicBase = cfg.publicBaseUrl.strip(leading = false, trailing = true, {'/'})
    gEnabled = gTopic.len > 0
    if gEnabled:
        gChan.open()
        createThread(gThread, worker)

proc notifyPasteCreated*(p: Paste) =
    returnif: not gEnabled
    gChan.send(NtfyMsg(
        title: &"New paste: {p.title}",
        message: &"{p.size.formatSize(prefix = bpColloquial)} · {p.id}",
        click: &"{gPublicBase}/paste/{p.id}"))

proc notifyFileUploaded*(f: StoredFile) =
    returnif: not gEnabled
    gChan.send(NtfyMsg(
        title: &"New upload: {f.originalName}",
        message: &"{f.size.formatSize(prefix = bpColloquial)} · {f.id}",
        click: &"{gPublicBase}/files/{f.id}"))
