import std/sysrand

const Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"

proc newId*(): string =

    while result.len < 8:
        let b = int(urandom(1)[0])
        if b < 248: result.add Alphabet[b mod 62]
