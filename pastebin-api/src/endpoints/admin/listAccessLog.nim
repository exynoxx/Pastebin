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
