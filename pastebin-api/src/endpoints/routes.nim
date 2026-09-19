## The app's HTTP composition root: the app's `Ctx` alias, the shared handler imports, and the route
## table `main` hands to the framework's `run`. The generic per-request flow (match → build context →
## middleware chain → handler/404) lives in the framework (webframework); here we only supply the
## app-specific pieces: the `Ctx[AppConfig]` binding, the route map, and the cross-cutting policy
## chain (the access log). Overload protection is nginx's job, not the app's — see the note in
## nginx.conf. (Admin auth isn't composed here — admin handlers call requireAdmin upfront; see
## endpoints/admin/guard.)

import std/strutils
import webframework/server
import webframework/context as fctx
import common/templates
import ../config
referencing accesslog

# Re-export what handlers reach for through this module — httpserver (Request + response helpers),
# config (AppConfig), the framework's Ctx-level helpers, and the shared control-flow templates
# (getOr404/returnif/swallowException). NOT the framework's generic `Ctx`: the app-bound alias below
# owns that name, and re-exporting the generic one would make it ambiguous.
export httpserver, config
export fctx.errorJson, fctx.respondError, fctx.parseJsonBodyOr400
export templates

type
    Ctx* = fctx.Ctx[AppConfig]
        ## The framework's generic context bound to this app's config. Handlers name it as `Ctx`.

func clampedQueryInt*(ctx: Ctx, name: string, default, lo, hi: int): int =
    result = default
    let raw = ctx.req.queryParam(name)
    if raw.len > 0:
        try: result = parseInt(raw)
        except ValueError: result = default
    result = max(lo, min(result, hi))

# Handlers are imported AFTER `Ctx` is declared: each handler imports this module for `Ctx`, and this
# module imports them to register them. That mutual dependency only resolves because `Ctx` is already
# in scope by the time these imports pull the handlers in — do not move this above the alias.
import
    pastes/recentPastes, pastes/createPaste, pastes/getPaste, pastes/rawPaste,
    files/uploadFile, files/uploadFolder, files/createPasteFromFile,
    files/getFile, files/deleteFile, files/downloadFile, files/viewFile,
    admin/listPastes, admin/deletePaste, admin/listAccessLog, admin/bans

func registerRoutes*(): RouteTable[AppConfig] =
    result.use(accesslog.accessLog())   # outermost: records every access, including 404s and nginx-shed retries
    result.use(banGate())               # inside the log, so banned attempts are still recorded
    result.get(   "/api/pastes",                       handleRecentPastes)
    result.post(  "/api/pastes",                       handleCreatePaste)
    result.get(   "/api/pastes/{id}",                  handleGetPaste)
    result.get(   "/api/pastes/{id}/raw",              handleRawPaste)
    result.post(  "/api/files/upload",                 handleUploadFile)
    result.post(  "/api/files/upload-folder",          handleUploadFolder)
    result.post(  "/api/files/create-paste-from-file", handleCreatePasteFromFile)
    result.get(   "/api/files/{id}",                   handleGetFile)
    result.delete("/api/files/{id}",                   handleDeleteFile)
    result.get(   "/api/files/{id}/download",          handleDownloadFile)
    result.get(   "/api/files/{id}/raw",               handleViewFile)

    # Admin (X-Admin-Token — each handler calls requireAdmin upfront)
    result.get(   "/api/admin/pastes",                 handleAdminListPastes)
    result.delete("/api/admin/pastes/{id}",            handleAdminDeletePaste)
    result.get(   "/api/admin/access-log",             handleAdminAccessLog)
    result.get(   "/api/admin/bans",                   handleAdminListBans)
    result.post(  "/api/admin/bans",                   handleAdminBanIp)
    result.delete("/api/admin/bans/{ip}",              handleAdminUnbanIp)
