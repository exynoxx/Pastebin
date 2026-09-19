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

func segEq(path: string, a, b: int, seg: string): bool =

    if b - a != seg.len: return false
    for i in 0 ..< seg.len:
        if path[a + i] != seg[i]: return false
    true

func tryMatch[P](route: Route[P], path: string, lo, hi: int,
                 params: var seq[string]): bool =

    params.setLen(0)
    var idx = 0
    var start = lo
    let n = route.segments.len
    while true:
        var segEnd = start
        while segEnd < hi and path[segEnd] != '/': inc segEnd
        if idx >= n: return false
        if isParam(route.segments[idx]):
            params.add path[start ..< segEnd]
        elif not segEq(path, start, segEnd, route.segments[idx]):
            return false
        inc idx
        if segEnd >= hi: break
        start = segEnd + 1
    idx == n

func match*[P](r: Router[P], verb, path: string):
        tuple[found: bool, payload: P, params: seq[string]] =

    var lo = 0
    var hi = path.len
    while lo < hi and path[lo] == '/': inc lo
    while hi > lo and path[hi - 1] == '/': dec hi
    var params: seq[string]
    for route in r.routes:
        if route.verb == verb and not route.hasParams and tryMatch(route, path, lo, hi, params):
            return (true, route.payload, params)
    for route in r.routes:
        if route.verb == verb and route.hasParams and tryMatch(route, path, lo, hi, params):
            return (true, route.payload, params)
    (false, default(P), @[])
