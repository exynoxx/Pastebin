import std/strutils

type
    Route[P] = object
        verb: string
        segments: seq[string]
        hasParams: bool
        payload: P

    Router*[P] = object
        routes: seq[Route[P]]

func splitPath*(p: string): seq[string] =
    p.strip(chars = {'/'}).split('/')

func isParam(seg: string): bool =
    seg.len >= 2 and seg[0] == '{' and seg.endsWith('}')

func add*[P](r: var Router[P], verb, pattern: string, payload: P) =
    let segs = splitPath(pattern)
    var hasParams = false
    for s in segs:
        if isParam(s): hasParams = true
    r.routes.add Route[P](verb: verb, segments: segs, hasParams: hasParams, payload: payload)

func tryMatch[P](route: Route[P], segs: seq[string], params: var seq[string]): bool =
    if segs.len != route.segments.len: return false
    params.setLen(0)
    for i, pat in route.segments:
        if isParam(pat): params.add segs[i]
        elif pat != segs[i]: return false
    true

func match*[P](r: Router[P], verb, path: string):
        tuple[found: bool, payload: P, params: seq[string]] =
    # Two passes so literal routes win over `{param}` routes: /api/files/upload must never be
    # swallowed by /api/files/{id}.
    let segs = splitPath(path)
    var params: seq[string]
    for route in r.routes:
        if route.verb == verb and not route.hasParams and tryMatch(route, segs, params):
            return (true, route.payload, params)
    for route in r.routes:
        if route.verb == verb and route.hasParams and tryMatch(route, segs, params):
            return (true, route.payload, params)
    (false, default(P), @[])
