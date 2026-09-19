# Simplification audit — Pastebin

Open over-engineering findings: what to delete, what the stdlib or the platform already ships, and
what flexibility nobody uses. Scope is complexity only — correctness and security are out of scope
and route to a normal review pass.

Re-audited 2026-09-19 against the current tree (~5,300 lines of real source, excluding
`node_modules/` and build output). Every claim below was re-verified by grep; the previous pass's
*applied* entries have been dropped — `b23400c` and `c619b3a` are the record.

Already closed since the last pass: the rate limiter, `NETWORK_LOG`, `docs/`, `loadtest/`, the
committed `src/main` binary, the `json.nim` serialize macro, `tmpfile.nim`, the access-log →
SQLite move (which retired `ACCESS_LOG_MAX_BYTES`/`ACCESS_LOG_MAX_ROWS` and the prune cron).

The nginx-vs-app limit overlap is now documented in CLAUDE.md → *Limits: nginx vs the app*; only the
directives it lets us delete are listed here.

---

## Tier 1 — product-changing, biggest payoff

These four change observable behaviour. Everything below Tier 1 does not.

⬜ `yagni:` **`writequeue.nim` + `pastecache.nim` — two subsystems, ~330 lines incl. tests.** A
`Channel`, a persister thread, a pending table, a byte budget, a rollback path and a hand-rolled
intrusive LRU, in front of a sub-millisecond WAL insert on a box doing ~6k requests/month.
`createPasteRecord` becomes `saveFromString` if large, then `insertPaste`; `getPaste` becomes one
`SELECT`. Also retires `CacheFullError` and its four copy-pasted `except` arms, `rawPaste`'s pending
branch, `deletePaste`'s `wasQueued`, and the `cacheMaxBytes div 4` derivation in `main.nim`.
**Trade:** POST waits ~1 ms instead of returning first; the 429 + `Retry-After` backpressure path
goes; the sub-second crash-loss window goes too. Decide on measurements, not on this file.

⬜ `shrink:` **Merge `routetable` + `middleware` + `dispatcher` + `server` into one `http.nim`.**
179 lines, 62 of them doc-comments arguing why each file is separate. `dispatchRequest` has exactly
one caller, `runChain` one, `RouteTable` one consumer. **~100 lines, −3 files**

⬜ `delete:` **HTTP Range support.** No `<video>`/`<audio>` anywhere in the SPA, downloads go through
`responseType:'blob'`, nginx has no `slice`. **Trade:** someone opening a large file's `/raw`
directly loses seeking (playback still works). **~45 lines** `[httpserver.nim:143-173,210-230]`

⬜ `delete:` **The legacy plaintext access-log importer.** One-time migration; `.env.example` already
says it can go once every environment has started. Takes `timeutil.parseMillisUtc` (verified: its
only caller), the two import tests, and the `/data/logs` mount in both compose files with it.
**~70 lines** `[accesslog.nim:110-153]`

---

## Tier 2 — behaviour-preserving deletion

⬜ `yagni:` **The generic app-state type `E` — 94 `[E]` + 10 `[P]` occurrences, one instantiation
(`AppConfig`).** Binding it concrete also retires the `var gRun {.global.}` + nimcall-thunk dance at
`server.nim:29-41`, which exists only because a generic `serve[E]` can't own a top-level global.
**~45 lines**

⬜ `delete:` **Dead framework surface, zero callers repo-wide:** `Ctx.respond`, the `Ctx` accessors
`header`/`queryParam`/`origin`/`remoteAddress`, the `respondError(Request, …)` overload, `bodyLen`,
the `put`/`patch` verbs, all three 2-param binding templates, the 1-param `post`, and `onNotFound`
(so `server.nim:31`'s nil-check is dead too). **~35 lines**
`[context.nim:26-42, routetable.nim:26-65, httpserver.nim:71-75]`

⬜ `shrink:` **`guard.nim`'s lockout machinery.** `AdminGate` is a 2-field type with one producer and
one consumer; `sweep` garbage-collects a table holding a handful of IPs; `for _ in 2 .. st.fails: cd =
min(cd*2, …)` reinvents `min(BaseCooldownSec shl min(st.fails-1, 8), MaxCooldownSec)`;
`BaseCooldownSec`/`MaxCooldownSec` are exported with no outside users. Keep `constantTimeEq` and the
escalation itself. Header lines 7-12 describe a deleted implementation. **~35 lines**

⬜ `shrink:` **`uploadFile` + `uploadFolder` are the same handler twice** — same size check, quota,
`StoredFile` constructor, `insertFile`, `notifyFileUploaded`, respond, and three `except` arms,
differing only in how the bytes arrive. One `storeUpload(...)`. **~25 lines**

⬜ `delete:` **`webframework/nim.cfg` is never read.** Nim reads config from the project dir and its
parents; the only build is `nim c src/main.nim` from `pastebin-api/`. All three settings already live
in `pastebin-api/nim.cfg`. Its comments cite `docs/PERFORMANCE.md` and `bench/build.sh`, neither of
which exists. **15 lines, −1 file**

⬜ `shrink:` **One `respondAppError(ctx, e)` instead of the 413/429 block copy-pasted into four
handlers.** `apperrors.nim:3-5` already documents this as the intended design. **~15 lines**

⬜ `shrink:` **`createPasteFromFile` is `createPaste` with a different content string** — identical
JSON parse, title/visibility read, `createPasteRecord`, `{"id"}` response, identical except-arms.
**~20 lines, −1 file**

⬜ `shrink:` **`viewFile` is `downloadFile` minus one header**, and `DownloadData` exists only to
carry three fields ten lines. One `respondBlob(ctx, id, attachment: bool)`. **~13 lines, −1 file, −1 type**

⬜ `yagni:` **`common/templates.nim` and the `common/` top-level project.** `referencing` (51 uses)
aliases `from m import nil` at equal character count and is the sole reason `--path:"src"` exists;
`returnif` (17 uses) aliases `if cond: return`; `getOr404` belongs beside `parseJsonBodyOr400` in
`context.nim`, which `context.nim:43-44` already says. Only `swallowException` earns its keep — move
it into `httpserver.nim`. **~15 net lines, −1 dir, −1 path flag**

⬜ `yagni:` **`?limit=` on `/api/pastes` and `/api/admin/access-log`** — no frontend request sends it.
Retires `clampedQueryInt`, `queryParam`, the `rawQuery` field and the `std/uri.decodeQuery` use.
**~12 lines**

⬜ `delete:` **`dispatcher.nim:26-30`'s `if global.len == 0` fast path** plus its 5-line
justification. `routes.nim:46-47` always registers two middleware, so the branch is unreachable.

⬜ `delete:` **`db.nim`'s `columnExists`/`addColumnIfMissing` + the four migration calls.** The two
`visibility` ones are already dead (declared in `CREATE TABLE`); the `owner_ip` two stop mattering
once `owner_ip` is added to `CREATE TABLE`. Production migrated long ago. **~20 lines** `[db.nim:37-47,111-114]`

⬜ `shrink:` **Four files that are mostly ceremony:** `quota.nim` (17 lines for a 4-line proc with one
DB call), `apperrors.nim` (2 type lines under a header), `timeutil.nim`, `clientip.nim` (15 of 23
lines are header/imports, and it pulls in `std/sequtils` to `filterIt` a freshly-allocated
4-element seq per request). Fold each into its only caller. **~55 lines, −4 files**

---

## Tier 3 — hand-rolled stdlib

⬜ `stdlib:` **Request-line and header parsing → `std/httpcore.parseHeader` + `HttpHeaders`.**
`parseRequestLineAndHeaders` hand-indexes the request line and trims each header with four `while`
loops; the 3-line comment above it defends this on allocation grounds, for a pastebin behind nginx.
Storing `HttpHeaders` also deletes `httpserver.nim:59-64`'s `cmpIgnoreCase` linear scan.
**~34 lines** `[httpserver.nim:234-275]`

⬜ `stdlib:` **Four small reimplementations.** `sendAll` → `std/net.send(Socket, string)` (already
loops until the whole string is sent); `segEq` → `strutils.continuesWith`; `unquote` →
`strip(chars = {'"'})`; `writeExact` → one `writeBuffer` + error check. **~20 lines**
`[httpserver.nim:98, router.nim:33, multipart.nim:67,143]`

⬜ `shrink:` **`router.nim`'s manual segment walk.** `tryMatch` walks `'/'` boundaries by index, plus
a manual slash trim, purely to avoid one `split('/')` per request. **Keep** the two-pass
literal-before-param ordering at `:72-77` — that is load-bearing (`/api/files/upload` vs
`/api/files/{id}`). **~25 lines**

⬜ `stdlib:` **`(x / 1024).toFixed(2) + ' KB'` open-coded at 4 sites while `formatBytes` sits
imported in the same files.** Also fixes a 40 MB file reading as "40960.00 KB".
`[App.js:142,206,267, FilePasteView.js:89]`

---

## Tier 4 — frontend

⬜ `shrink:` **Six copies of fetch → loading → error → "Back to Home".** One `useFetch(url, fallback)`
plus one `<ErrorCard>`; `pages/PasteView.js` then folds into `App.js` beside `FileView`.
**~60 lines, −1 file** `[PasteView.js, App.js:506-576, Admin.js:46-89]`

⬜ `native:` **The `createObjectURL` / `createElement('a')` / `click()` / `revokeObjectURL` dance,
duplicated in two files** → `<a href={...} download>`. `TextPasteView.js:41` already does exactly
this. Kills the `downloading` state and the only `responseType:'blob'` usage. **~40 lines**
`[App.js:370-390, FilePasteView.js:15-38]`

⬜ `shrink:` **`handleFileUpload` and `handleFolderUpload` are ~85% identical.** One
`uploadTo(url, formData, label)`. **~45 of 112 lines** `[App.js:171-278]`

⬜ `delete:` **The `.file-info` block rendered verbatim in two files.** **~28 lines**
`[App.js:125-159, FilePasteView.js:74-101]`

⬜ `yagni:` **`sizeColor` — a util export plus a 12-line inline style to paint an 8px dot next to a
byte count that is already printed in text beside it.** One caller. **~20 lines**
`[format.js:29-34, Admin.js:330-340]`

⬜ `shrink:` **`rateLimitMessage` — 24 lines and a module-level `Intl.RelativeTimeFormat` for one 429
toast.** One template string. **~18 lines** `[App.js:15-40]`

⬜ `yagni:` **`timeAgo`** — both callers print it immediately after `toLocaleString()` of the same
timestamp, on an admin-only page. Two renderings of one value. **~13 lines**

⬜ `native:` **Hidden `<input type=file>` + `getElementById().click()` + a `ref` callback to set
`webkitdirectory`.** Wrap each input in a `<label>`; `webkitdirectory` is a valid JSX attribute in
React 18, so the comment at `App.js:94-95` is stale. **~12 lines** `[App.js:82-116]`

⬜ `delete:` **`import React` in 6 files that never reference `React.*`** — automatic JSX runtime;
`TextPasteView.js` already omits it. Keep it in `index.js` (`React.StrictMode`). **6 lines**

⬜ `native:` **`Object.groupBy(pastes, p => p.ownerIp || 'unknown')`** replaces the `reduce`-into-object
grouping. Check the `>0.2%` browserslist target first. **~7 lines** `[Admin.js:165-175]`

⬜ `delete:` **Dead CSS: 6 lines of 502** — `code { … }` (no `<code>`/`<pre>` in the tree),
`.textarea-container { display: block }` (default), `body { margin: 0 }` (covered by the `*` reset).
The stylesheet is otherwise clean; all 42 class selectors are live. Don't go hunting here.

⬜ `yagni:` **`Banned.js`** — 13 lines, 3 of them comment, no props or state, one caller. Inline. Low priority.

### Dependencies

No unused dependencies; all four runtime deps have real imports, and the 20-line `overrides` block is
live CVE pinning — leave it.

⬜ `delete:` **Create React App / `react-scripts` 5.0.1** — last released April 2022, deprecated
February 2025. Nothing in `src/` uses a CRA-specific API. Vite + `@vitejs/plugin-react` with
`build.outDir: 'build'` keeps `nginx/Dockerfile:19` unchanged. **~1,200 locked packages;
`node_modules` ~394 MB → ~60 MB.** Roughly 30 minutes of work.

⬜ `yagni:` **`react-router-dom` for 5 flat routes** with no `<Link>`, `<Outlet>`, `useLocation` or
nesting — only `useNavigate` and `useParams`. ~25 lines of `pushState` + `popstate` replaces it, and
drops the `@remix-run/router` override pin. Marginal.

⬜ `stdlib:` **`axios` → `fetch`** for 11 call sites. The genuine blocker is `onUploadProgress`
(`App.js:190,254`), which `fetch` cannot do — keeping the upload % bar needs ~15 lines of raw `XHR`.
Cut the dep only if you drop the progress readout.

---

## Tier 5 — config and infra

⬜ `delete:` **nginx `proxy_read_timeout` / `proxy_send_timeout` / `client_body_timeout` 600s.**
`REQUEST_TIMEOUT_MS` (30 s, via `SO_RCVTIMEO`/`SNDTIMEO`) is 20× tighter, so none of the three can
fire first. This is the redundant copy, not the app's. **3 lines** `[nginx.conf:71-73]`

⬜ `native:` **`error_page 500 502 503 504 /50x.html` + its `location` block.** `nginx/Dockerfile:19`
replaces `/usr/share/nginx/html` with the CRA build, which contains no `50x.html` — so every error
page is an internal 404 today and nginx's built-in body is what actually renders. The `root` inside
the location also duplicates the server-level one. **6 lines** `[nginx.conf:108-112]`

⬜ `shrink:` **`upstream backend { }` + `X-Forwarded-Proto`.** One server, no `keepalive`, no failover
→ `proxy_pass http://pastebin-api:8080/api/;` inline; nothing in the API ever reads
`X-Forwarded-Proto`. **Keep** `proxy_http_version 1.1` — `proxy_request_buffering off` needs chunked
upstream. **4 lines**

⬜ `yagni:` **Dead and pass-through config knobs.** `INLINE_PASTE_MAX_BYTES` and `CACHE_MAX_BYTES` are
set by nothing anywhere — make them consts at their use sites, as CLAUDE.md already prescribes for
`pastePreviewChars`. `NTFY_SERVER_URL` and `ACCESS_LOG_FLUSH_MS` are only ever passed as
`${X:-<the code default>}`. `.env:31 RATE_LIMIT_GLOBAL_CONCURRENCY=30` has had no reader since
`ratelimit.nim` was deleted. **~20 lines**

⬜ `yagni:` **Taskfile's `PI_DATA_DIR`-or-`DATA_UUID` resolution, open-coded three times**
(`setup` L70-79, `deploy` L136-145, `funnel` L176-184). `.taskenv` only ever sets `DATA_UUID`;
`PI_DATA_DIR` has never been used. One `findmnt -rno TARGET -S UUID=$DATA_UUID` replaces all three,
and drops `PI_DATA_DIR` from `Taskfile.yml:50`, `.taskenv.example:18`, `.env.example:29`. **~45 lines**

⬜ `shrink:` **`.env.example` is a third copy of defaults that already live in `config.nim` and both
compose files.** Keep only what has no usable default — `TS_AUTHKEY`, `ADMIN_TOKEN`, the three
`*_HOST_PATH`, `PUBLIC_BASE_URL`, `NTFY_TOPIC` — plus a pointer to `config.nim`. `MAX_REQUEST_BYTES`
is currently declared in six places. **~45 of 74 lines**

⬜ `shrink:` **The two compose files are 27 byte-identical non-comment lines out of ~45.** A base
carrying both `build:` and `image:`, with `docker-compose.rpi.yaml` shrinking to a ~15-line override
(`user`, `mem_limit`, `logging`, bind mounts). `WORKER_THREADS` 8-vs-6 becomes an `.env` value on the
Pi, not a second file. `Taskfile.yml:151,157,161` would scp two files and pass `-f … -f …`. **~45 lines**

⬜ `delete:` **`pastebin-api/build.sh`.** Nothing invokes it: the Dockerfile cross-compiles itself, the
Taskfile calls `docker buildx`, CLAUDE.md documents local builds as plain `nim c`. **13 lines**

⬜ `shrink:` **Dockerfile and compose leftovers.** `nginx/Dockerfile:10 RUN npm ci || npm install` —
the lockfile is committed, so the fallback only fires when it is stale, silently producing an
unreproducible image instead of failing; drop it. The stale 2-line `./dist` comment above line 19
describes a branch that isn't there. `expose: "8080"` in both compose files is a documentation-only
no-op under Compose v2 (4 lines). `.dockerignore` excludes `.taskenv` but not `.env` or the root
`*.md`. **~9 lines**

⬜ `shrink:` **`API_CONTAINER` (`Taskfile.yml:53`)** defaults to `deploy-pastebin-api-1` and is
overridden nowhere — inline it. Keep `task ps` / `task logs`: one-line ssh wrappers, but referenced
by README and CLAUDE.md and they save typing the host. **1 line**

---

## Tier 6 — this file and its siblings

⬜ `delete:` **One-off report docs at the repo root, ~630 lines.** `SECURITY_REVIEW.md` (363) and
`deploy-perf.md` (264) are untracked, have zero inbound links from README or CLAUDE.md, and record a
point-in-time pass. `.gitignore:22` already carries `CODE_REVIEW.md`, so this has happened before.
Fold anything still live into CLAUDE.md and delete them. **This file** should shrink the same way:
when a tier empties, delete the tier, not archive it.

Also untracked and gitignored on disk, safe to `rm` locally: `backups/` (28 K, July), `.idea/` (40 K),
`.superpowers/`.

### Stale text still standing

- `accesslog.nim:3-4` — cites the rate limiter shedding 503s; `ratelimit.nim` no longer exists.
- `db.nim:7` — "Mirrors pastebin-api/services/SqliteConnectionFactory.cs"; no `.cs` file in the repo.
- `.env.example:62` — advertises a "fixed delay on every failed attempt" that `guard.nim` removed.
- `webframework/nim.cfg:4,8` and `dispatcher.nim:13` — cite `docs/PERFORMANCE.md` and `bench/`,
  neither of which exists (moot once the file is deleted, per Tier 2).
- `App.js:94-95` — says `webkitdirectory` needs a ref; it is a valid JSX attribute in React 18.

---

## Deliberately not cut

- **`guard.nim`'s `constantTimeEq` and the escalation itself.** Security boundary; the nearest stdlib
  alternative is a new dependency.
- **`accesslog.nim`'s buffered batch writer.** No stdlib equivalent, and the buffer is the whole point.
- **The two-pass literal-before-param route ordering (`router.nim:72-77`).** Load-bearing.
- **`multipart.nim`'s chunked scanner** (`copyUntilNeedle`, `readLine2`, `fillChunk`). No stdlib
  equivalent, and every `MultipartEntry` field is read by the upload handlers.
- **`formatBytes`.** `Intl.NumberFormat` has no auto-scaling byte unit. Keep it — and start *using* it
  at the four sites that bypass it.
- **`db.nim`'s `int64OrZero`** — 12 call sites, real duplication saved.
- **`BlobId` as `distinct string`.** Costs a `{.borrow.}` and a few casts; prevents a real id-swap bug
  between the SQLite key and the filesystem key.
- **`Loading.js`** — 2 lines, 4 callers. Earns its keep.
- **The npm `overrides` block.** All 11 targets resolve to real nodes in the lock tree; live CVE pins.
- **`index.css`.** 42 of 42 class selectors live (`.alert-success`/`.alert-warning` are built by
  `` `alert-${message.type}` ``). The least over-engineered file in the frontend.

---

## Net

| | Removable |
|---|---|
| Nim | ~600 lines |
| JS / CSS | ~250 lines (~19% of `src/`) |
| Config / infra | ~195 lines |
| Report docs | ~630 lines |
| Files / dirs | −7 files, −1 top-level project dir |
| npm deps | 1 (2 more with a product trade) |
| npm transitive packages | ~1,200 (via Vite) |

**net: -1,045 lines of code, -630 lines of non-code, -7 files, -1 dep possible.**

Tier 1 is the only part that changes behaviour; Tiers 2–6 are mechanical. Best ratio if you want one
sitting: Tier 4's first two items (~100 lines, both with a working example already in the codebase)
and Tier 5's config dedup (~135 lines across the Taskfile, `.env.example` and the compose pair).
