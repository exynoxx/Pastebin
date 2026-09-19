import context

type
    Next* = proc() {.gcsafe.}

    Middleware*[E] = proc(ctx: Ctx[E], next: Next) {.gcsafe.}

proc runChain*[E](ctx: Ctx[E], chain: seq[Middleware[E]], final: Next) =

    if chain.len == 0:
        final()
        return
    proc at(i: int): Next =
        result = proc() {.gcsafe.} =

            {.cast(gcsafe).}:
                if i >= chain.len: final()
                else: chain[i](ctx, at(i + 1))
    at(0)()
