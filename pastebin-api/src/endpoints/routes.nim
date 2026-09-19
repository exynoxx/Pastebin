import std/strutils
import webframework/server
import webframework/context as fctx
import common/templates
import ../config
referencing accesslog

export httpserver, config
export fctx.errorJson, fctx.respondError, fctx.parseJsonBodyOr400
export templates

type
    Ctx* = fctx.Ctx[AppConfig]

func clampedQueryInt*(ctx: Ctx, name: string, default, lo, hi: int): int =
    result = default
    let raw = ctx.req.queryParam(name)
    if raw.len > 0:
        try: result = parseInt(raw)
        except ValueError: result = default
    result = max(lo, min(result, hi))

import
    pastes/recentPastes, pastes/createPaste, pastes/getPaste, pastes/rawPaste,
    files/uploadFile, files/uploadFolder, files/createPasteFromFile,
    files/getFile, files/deleteFile, files/downloadFile, files/viewFile,
    admin/listPastes, admin/deletePaste, admin/listAccessLog, admin/bans

func registerRoutes*(): RouteTable[AppConfig] =
    result.use(accesslog.accessLog())
    result.use(banGate())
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

    result.get(   "/api/admin/pastes",                 handleAdminListPastes)
    result.delete("/api/admin/pastes/{id}",            handleAdminDeletePaste)
    result.get(   "/api/admin/access-log",             handleAdminAccessLog)
    result.get(   "/api/admin/bans",                   handleAdminListBans)
    result.post(  "/api/admin/bans",                   handleAdminBanIp)
    result.delete("/api/admin/bans/{ip}",              handleAdminUnbanIp)
