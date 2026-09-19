import std/[strutils, sequtils]
import webframework/httpserver

func resolveClientIp*(req: Request): string =
    [
        req.header("X-Forwarded-For").split(',', 1)[0].strip(),
        req.header("X-Real-IP").strip(),
        req.remoteAddress,
        "unknown",
    ]
    .filterIt(it.len > 0)[0]
