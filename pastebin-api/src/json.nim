import std/json
import ./types

func withoutBlobId(x: JsonNode): JsonNode

func `%`*(b: BlobId): JsonNode = %b.string

func pasteJson*(p: Paste): string = $withoutBlobId(%p)
func storedFileJson*(f: StoredFile): string = $withoutBlobId(%f)
func pasteSummariesJson*(items: seq[PasteSummary]): string = $(%items)
func bannedIpJson*(b: BannedIp): string = $(%b)
func bansJson*(items: seq[BannedIp]): string = $(%items)
func adminContentJson*(rows: seq[AdminContentRow]): string = $(%rows)

func accessLogJson*(entries: seq[AccessEntry]): string = $(%entries)

func withoutBlobId(x: JsonNode): JsonNode =
    result = x
    result.delete("blobId")
