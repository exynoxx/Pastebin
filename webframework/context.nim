import std/json
import httpserver

export httpserver

type
    Ctx*[E] = object
        req*: Request
        ip*: string
        params*: seq[string]
        cfg*: E

    Handler*[E] = proc(ctx: Ctx[E]) {.nimcall.}

func header*[E](ctx: Ctx[E], name: string): string = ctx.req.header(name)
func queryParam*[E](ctx: Ctx[E], name: string): string = ctx.req.queryParam(name)
func httpMethod*[E](ctx: Ctx[E]): string = ctx.req.httpMethod
func path*[E](ctx: Ctx[E]): string = ctx.req.path
func remoteAddress*[E](ctx: Ctx[E]): string = ctx.req.remoteAddress
func origin*[E](ctx: Ctx[E]): string = ctx.req.header("Origin")

proc respond*[E](ctx: Ctx[E], statusCode: int, body: string,
                 contentType = "application/json; charset=utf-8",
                 extraHeaders: openArray[(string, string)] = []) =

    ctx.req.respond(statusCode, body, contentType, extraHeaders)

template parseJsonBodyOr400*(ctx: untyped): JsonNode =

    var node: JsonNode
    try:
        node = parseJson(ctx.req.bodyString())
    except CatchableError:
        ctx.respondError(400, "Invalid request body")
        return
    node

func errorJson*(msg: string): string =

    $(%*{"error": msg})

proc respondError*(req: Request, code: int, msg: string) =
    req.respond(code, errorJson(msg))

proc respondError*[E](ctx: Ctx[E], code: int, msg: string) =
    ctx.req.respond(code, errorJson(msg))
