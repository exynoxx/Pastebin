## GET /api/admin/access-log — one page of access-log rows, newest first (admin only).
##
## Paged with `?before=<id>` — the id of the last row of the page just shown — so the admin view can
## walk back through the whole table 100 rows at a time. A short page means there is nothing older.

import ../routes, guard
import ../../json
referencing accesslog

const
    DefaultLimit = 100
    MaxLimit = 1000

proc handleAdminAccessLog*(ctx: Ctx) =
    returnif: not ctx.requireAdmin()
    ctx.req.respond(200, accessLogJson(accesslog.recentEntries(
        ctx.clampedQueryInt("limit", DefaultLimit, 1, MaxLimit),
        ctx.clampedQueryInt("before", int.high, 1, int.high).int64)))
