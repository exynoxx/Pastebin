## GET /api/admin/access-log — most recent access-log rows, newest first (admin only).

import ../routes, guard
import ../../json
referencing accesslog

const
    DefaultLimit = 200
    MaxLimit = 1000

proc handleAdminAccessLog*(ctx: Ctx) =
    returnif: not ctx.requireAdmin()
    ctx.req.respond(200, accessLogJson(
        accesslog.recentEntries(ctx.clampedQueryInt("limit", DefaultLimit, 1, MaxLimit))))
