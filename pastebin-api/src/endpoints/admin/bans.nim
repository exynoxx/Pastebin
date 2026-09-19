## Permanent per-IP bans: the enforcement gate plus the three admin endpoints that manage the list.
##
## Enforcement has to live in the app. Behind Tailscale Funnel the real client is only an HTTP
## header — nginx's $remote_addr is the docker-bridge gateway, identical for every public visitor
## (see clientip.nim) — so nginx `deny`, nftables and Tailscale ACLs all see nothing useful. The
## app already resolves the true client for quota/ownership, so it is the only layer that can do
## this. Bans are rows in SQLite: permanent, restart-proof, and still settable by shell
## (`sqlite3 …/pastebin.db "INSERT INTO banned_ips …"`) when the admin UI is unreachable.
##
## `banGate` is registered as a global middleware INSIDE the access log (see routes.nim), so a
## banned attempt is still recorded in the log the admin page reads. Order inside the gate matters:
##
##   1. /api/admin… always passes. Banning your own address must not lock you out of the page
##      holding the unban button; requireAdmin guards those routes instead.
##   2. Already banned => 403, and NO write — a scanner hammering the box then costs one indexed
##      read per request rather than an SD-card write per request.
##   3. A path containing ".env" => ban on the first hit, then 403. No threshold: no legitimate
##      client asks for that path. (Paths arrive percent-decoded from httpserver.)
##
## Global middleware runs even on unmatched routes, so a probe is caught before the 404 handler.

import std/[strutils, json]
import ../routes, guard
import ../../json
import ../../types
import webframework/middleware
referencing db
referencing timeutil

const
    AdminPrefix = "/api/admin"
    ProbePath = ".env"                  ## the one auto-ban trigger, matched case-insensitively
    ProbeReason = "auto: probed /.env"
    BannedPage = "/banned"              ## SPA route; nginx serves it without touching the API

proc respondBanned(ctx: Ctx)

func banGate*(): Middleware[AppConfig] =
    ## Global middleware: reject banned clients, and ban credential scanners on sight.
    result = proc(ctx: Ctx, next: Next) {.gcsafe.} =
        {.cast(gcsafe).}:
            if ctx.req.path.startsWith(AdminPrefix):
                next()
            elif db.isIpBanned(ctx.ip):
                ctx.respondBanned()
            elif ctx.req.path.toLowerAscii().contains(ProbePath):
                db.upsertBan(ctx.ip, ProbeReason, timeutil.nowMillis())
                ctx.respondBanned()
            else:
                next()

proc handleAdminListBans*(ctx: Ctx) =
    ## GET /api/admin/bans — every ban, newest first.
    returnif: not ctx.requireAdmin()
    ctx.req.respond(200, bansJson(db.selectBans()))

proc handleAdminBanIp*(ctx: Ctx) =
    ## POST /api/admin/bans {"ip": "…", "reason": "…"} — ban an address (or refresh an existing ban).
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
    ## DELETE /api/admin/bans/{ip} — lift a ban.
    returnif: not ctx.requireAdmin()
    if db.deleteBan(ip):
        ctx.req.respond(200, $(%*{"message": "Ban lifted"}))
    else:
        ctx.respondError(404, "Not banned")

# ---- private helpers -------------------------------------------------------

proc respondBanned(ctx: Ctx) =
    ## A top-level navigation — the scanner typing /.env into a browser, or any direct link — runs
    ## no JS, so the SPA's axios interceptor never sees the 403 and the visitor just stares at raw
    ## JSON. Only a server-side redirect reaches that first hit, so browsers (Accept: text/html)
    ## are sent to the taunt page; 303 so a banned POST navigation lands there as a GET.
    ## Everything else — the SPA's own XHRs, curl — gets the standard envelope plus the X-Banned
    ## marker the interceptor keys on.
    if ctx.req.header("Accept").contains("text/html"):
        ctx.req.respond(303, "", "text/plain; charset=utf-8", [("Location", BannedPage)])
    else:
        ctx.req.respond(403, errorJson("Your IP address is banned."), extraHeaders = [("X-Banned", "1")])
