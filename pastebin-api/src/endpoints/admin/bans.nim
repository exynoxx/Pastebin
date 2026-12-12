import std/[strutils, json]
import ../routes, guard
import ../../json
import ../../types
import webframework/middleware
referencing db
referencing timeutil

const
    AdminPrefix = "/api/admin"
    ProbePath = ".env"
    ProbeReason = "auto: probed /.env"
    BannedPage = "/banned"

proc respondBanned(ctx: Ctx)

func banGate*(): Middleware[AppConfig] =

    result = proc(ctx: Ctx, next: Next) {.gcsafe.} =
        {.cast(gcsafe).}:
            if ctx.req.path.startsWith(AdminPrefix):
                next()
            elif db.isIpBanned(ctx.ip):
                ctx.respondBanned()
            # Scanners send no Sec-Fetch-Site; skipping cross-site stops a third-party
            # <img src=".../x.env"> from banning every visitor of that page.
            elif ctx.req.path.toLowerAscii().contains(ProbePath) and
                    ctx.req.header("Sec-Fetch-Site") != "cross-site":
                db.upsertBan(ctx.ip, ProbeReason, timeutil.nowMillis())
                ctx.respondBanned()
            else:
                next()

proc handleAdminListBans*(ctx: Ctx) =

    returnif: not ctx.requireAdmin()
    ctx.req.respond(200, bansJson(db.selectBans()))

proc handleAdminBanIp*(ctx: Ctx) =

    returnif: not ctx.requireAdmin()
    let body = ctx.parseJsonBodyOr400()
    let ip = body{"ip"}.getStr.strip()
    if ip.len == 0:
        ctx.respondError(400, "ip is required")
        return
    let ban = BannedIp(ip: ip, reason: body{"reason"}.getStr.strip(), bannedAt: timeutil.nowMillis())
    db.upsertBan(ban.ip, ban.reason, ban.bannedAt)
    ctx.req.respond(200, bannedIpJson(ban))

proc handleAdminUnbanIp*(ctx: Ctx, ip: string) =

    returnif: not ctx.requireAdmin()
    if db.deleteBan(ip):
        ctx.req.respond(200, $(%*{"message": "Ban lifted"}))
    else:
        ctx.respondError(404, "Not banned")

proc respondBanned(ctx: Ctx) =

    if ctx.req.header("Accept").contains("text/html"):
        ctx.req.respond(303, "", "text/plain; charset=utf-8", [("Location", BannedPage)])
    else:
        ctx.req.respond(403, errorJson("Your IP address is banned."), extraHeaders = [("X-Banned", "1")])
