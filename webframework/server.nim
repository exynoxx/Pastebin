import httpserver, context, router, middleware, dispatcher, routetable
export httpserver, context, router, middleware, dispatcher, routetable

type
    ServerConfig* = object
        port*: int
        numThreads*: int
        bodySpillThreshold*: int
        maxBodyBytes*: int64
        requestTimeoutMs*: int

    ResolveIp* = proc(req: Request): string {.gcsafe.}

proc defaultNotFound[E](ctx: Ctx[E]) {.nimcall, gcsafe.}

proc serve*[E](routes: RouteTable[E], state: E, config: ServerConfig, resolveIp: ResolveIp) =

    var gRun {.global.}: proc(req: Request) {.gcsafe.}

    let notFound = if routes.notFound != nil: routes.notFound else: defaultNotFound[E]

    gRun = proc(req: Request) {.gcsafe.} =
        {.cast(gcsafe).}:
            dispatchRequest(routes.router, state, req, resolveIp, notFound, routes.global)

    proc onRequest(req: Request) {.nimcall, gcsafe.} =
        {.cast(gcsafe).}: gRun(req)

    listenAndServe(config.port, config.numThreads, config.bodySpillThreshold,
                   config.maxBodyBytes, config.requestTimeoutMs, onRequest)

proc defaultNotFound[E](ctx: Ctx[E]) {.nimcall, gcsafe.} =
    ctx.respondError(404, "Not found")
