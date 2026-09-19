import std/strformat
import apperrors
import common/templates
referencing db

proc ensureWithinQuota*(ownerIp: string, newSize, maxStorageBytesPerIp: int64) =

    let usage = db.sumUsageForOwner(ownerIp)
    if usage + newSize > maxStorageBytesPerIp:
        let quotaMb = maxStorageBytesPerIp div (1024 * 1024)
        raise newException(PayloadTooLargeError,
            &"Storage quota exceeded for your address ({quotaMb} MB). Delete old pastes or try later.")
