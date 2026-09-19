import router, context, middleware

export Handler

type
    RouteTable*[E] = object
        router*: Router[Handler[E]]
        global*: seq[Middleware[E]]
        notFound*: Handler[E]

func get*[E](t: var RouteTable[E], path: string, handler: Handler[E]) =
    t.router.add("GET", path, handler)

func post*[E](t: var RouteTable[E], path: string, handler: Handler[E]) =
    t.router.add("POST", path, handler)

func delete*[E](t: var RouteTable[E], path: string, handler: Handler[E]) =
    t.router.add("DELETE", path, handler)

func put*[E](t: var RouteTable[E], path: string, handler: Handler[E]) =
    t.router.add("PUT", path, handler)

func patch*[E](t: var RouteTable[E], path: string, handler: Handler[E]) =
    t.router.add("PATCH", path, handler)

template get*[E](t: var RouteTable[E], path: string, handler: proc(ctx: Ctx[E], param1: string) {.nimcall.}) =
    t.get(path, proc(ctx: Ctx[E]) {.nimcall.} = handler(ctx, ctx.params[0]))

template get*[E](t: var RouteTable[E], path: string, handler: proc(ctx: Ctx[E], param1, param2: string) {.nimcall.}) =
    t.get(path, proc(ctx: Ctx[E]) {.nimcall.} = handler(ctx, ctx.params[0], ctx.params[1]))

template post*[E](t: var RouteTable[E], path: string, handler: proc(ctx: Ctx[E], param1: string) {.nimcall.}) =
    t.post(path, proc(ctx: Ctx[E]) {.nimcall.} = handler(ctx, ctx.params[0]))

template post*[E](t: var RouteTable[E], path: string, handler: proc(ctx: Ctx[E], param1, param2: string) {.nimcall.}) =
    t.post(path, proc(ctx: Ctx[E]) {.nimcall.} = handler(ctx, ctx.params[0], ctx.params[1]))

template delete*[E](t: var RouteTable[E], path: string, handler: proc(ctx: Ctx[E], param1: string) {.nimcall.}) =
    t.delete(path, proc(ctx: Ctx[E]) {.nimcall.} = handler(ctx, ctx.params[0]))

template delete*[E](t: var RouteTable[E], path: string, handler: proc(ctx: Ctx[E], param1, param2: string) {.nimcall.}) =
    t.delete(path, proc(ctx: Ctx[E]) {.nimcall.} = handler(ctx, ctx.params[0], ctx.params[1]))

func use*[E](t: var RouteTable[E], m: Middleware[E]) =

    t.global.add m

func onNotFound*[E](t: var RouteTable[E], handler: Handler[E]) =

    t.notFound = handler
