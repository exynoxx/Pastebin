import std/[tables, locks, times]
import ../routes

const
    BaseCooldownSec* = 2
    MaxCooldownSec*  = 300

type
    AdminGate = object
        lockedOut: bool
        retryAfterSeconds: int

    IpFail = ref object
        fails: int
        lockedUntil: int64
        lastSeen: int64

var
    gFails: Table[string, IpFail]
    gLock: Lock
    gLastSweep: int64

proc initAdminGuard*() =
    initLock(gLock)
    gFails = initTable[string, IpFail]()

proc sweep(nowSec: int64) =

    returnif: nowSec - gLastSweep < MaxCooldownSec
    gLastSweep = nowSec
    var stale: seq[string]
    for ip, st in gFails:
        if nowSec >= st.lockedUntil and nowSec - st.lastSeen > MaxCooldownSec:
            stale.add ip
    for ip in stale: gFails.del ip

proc adminPrecheck(ip: string): AdminGate =

    let nowSec = getTime().toUnix()
    withLock gLock:
        sweep(nowSec)
        if ip in gFails:
            let st = gFails[ip]
            st.lastSeen = nowSec
            if nowSec < st.lockedUntil:
                result = AdminGate(lockedOut: true, retryAfterSeconds: int(st.lockedUntil - nowSec))

proc registerAdminFailure(ip: string) =

    let nowSec = getTime().toUnix()
    withLock gLock:
        if ip notin gFails:
            gFails[ip] = IpFail()
        let st = gFails[ip]
        st.fails.inc
        st.lastSeen = nowSec
        var cd = BaseCooldownSec
        for _ in 2 .. st.fails:
            cd = min(cd * 2, MaxCooldownSec)
        st.lockedUntil = nowSec + cd

proc clearAdminFailures(ip: string) =

    withLock gLock:
        gFails.del ip

func constantTimeEq(a, b: string): bool =

    if a.len != b.len: return false
    var diff = 0
    for i in 0 ..< a.len:
        diff = diff or (ord(a[i]) xor ord(b[i]))
    diff == 0

proc requireAdmin*(ctx: Ctx): bool =

    let gate = adminPrecheck(ctx.ip)
    if gate.lockedOut:
        ctx.req.respond(429, errorJson("Too many failed admin attempts. Try again later."),
            extraHeaders = [("Retry-After", $gate.retryAfterSeconds)])
        return false
    if ctx.cfg.adminToken.len == 0 or
       not constantTimeEq(ctx.req.header("X-Admin-Token"), ctx.cfg.adminToken):
        registerAdminFailure(ctx.ip)
        ctx.req.respond(401, errorJson("Unauthorized"))
        return false
    clearAdminFailures(ctx.ip)
    true
