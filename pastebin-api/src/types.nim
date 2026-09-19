type

    Visibility* = enum
        Public = "public"
        Private = "private"

    BlobId* = distinct string

    Paste* = object
        id*: string
        title*: string
        content*: string
        size*: int64
        isTruncated*: bool
        createdAt*: int64
        visibility*: Visibility
        blobId*: BlobId

    AdminContentRow* = object
        id*: string
        kind*: string
        title*: string
        contentType*: string
        size*: int64
        isTruncated*: bool
        hasBlob*: bool
        createdAt*: int64
        visibility*: Visibility
        ownerIp*: string

    PasteSummary* = object
        id*: string
        title*: string
        size*: int64
        createdAt*: int64
        kind*: string
        contentType*: string

    StoredFile* = object
        id*: string
        originalName*: string
        contentType*: string
        size*: int64
        uploadedAt*: int64
        visibility*: Visibility
        blobId*: BlobId

    BannedIp* = object
        ip*: string
        reason*: string
        bannedAt*: int64

    AccessEntry* = object
        id*: int64
        at*: int64
        ip*: string
        verb*: string
        path*: string
        status*: int
        durationMs*: int

    DownloadData* = object
        contentType*: string
        fileName*: string
        blobPath*: string

func len*(b: BlobId): int {.borrow.}

func normalizeVisibility*(v: string): Visibility =

    if v == "private": Private else: Public
