import std/times

proc nowMillis*(): int64 = (getTime() - fromUnix(0)).inMilliseconds

proc formatMillisUtc*(ms: int64): string = fromUnix(ms div 1000).utc.format("yyyy-MM-dd HH:mm:ss") & "Z"

proc parseMillisUtc*(s: string): int64 =
    (parse(s, "yyyy-MM-dd HH:mm:ss'Z'", utc()).toTime - fromUnix(0)).inMilliseconds
