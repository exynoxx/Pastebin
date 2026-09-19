import ../routes, guard
import ../../json
referencing db

proc handleAdminListPastes*(ctx: Ctx) =
    returnif: not ctx.requireAdmin()
    ctx.req.respond(200, adminContentJson(db.selectAllContent()))
