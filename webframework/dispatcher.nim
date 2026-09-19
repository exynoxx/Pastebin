import httpserver, context, router, middleware

proc dispatchRequest*[E](
        router: Router[Handler[E]], cfg: E, req: Request,
        resolveIp: proc(req: Request): string {.gcsafe.},
        notFound: Handler[E], global: seq[Middleware[E]]) {.gcsafe.} =
    {.cast(gcsafe).}:
        let ip = resolveIp(req)
        let m = router.match(req.httpMethod, req.path)
        let ctx = Ctx[E](req: req, ip: ip, params: m.params, cfg: cfg)
        let handler = if m.found: m.payload else: notFound
        if global.len == 0:
            handler(ctx)
        else:

            runChain(ctx, global, proc() {.gcsafe.} =
                {.cast(gcsafe).}: handler(ctx))
