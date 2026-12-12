# Pastebin

A full-stack pastebin for sharing text snippets and files. Built to run on a **Raspberry Pi 3B
behind CGNAT**, so the whole design is memory-lean and exposed publicly via **Tailscale Funnel**
(no port-forwarding, no TLS cert on the box). Metadata lives in embedded **SQLite**; file/large-paste
**blobs** live on the filesystem (a USB stick at **`/mnt/usb`** in production — see Gotchas).

## Architecture

```
public ──HTTPS──▶ Tailscale Funnel edge ──HTTP──▶ nginx :80 ──▶ pastebin-api :8080
                  (terminates TLS)                (static SPA      (Nim, SQLite + blob store)
                                                   + /api proxy)
```

- **`pastebin-api/`** — **Nim backend, the deployed one.** Source of truth for all limits,
  quotas, and storage. (Was a .NET port; see Backend below.)
- **`pastebin-frontend/`** — React 18 SPA (Create React App / `react-scripts`). `npm run build` → static `/build`.
- **`nginx/`** — Reverse proxy + static serving. Serves the built SPA, proxies `/api/*` to the API,
  sets `X-Real-IP`/`X-Forwarded-For`, applies `security-headers.conf`. Serves **plain HTTP on :80** —
  TLS is terminated upstream by Funnel, so do NOT add an HTTPS redirect (it would loop).
- **`Taskfile.yml`** — deploy automation (`task --list`; see Deploy below).
- **`rpi-omv-setup.md`** — detailed reference for the physical Pi / OpenMediaVault box.

## Code conventions

- **Keep a feature together.** All the code for one feature lives in a single file, or — when it
  spans layers — in a single **vertical slice** (controller → service → store for that feature).
  Don't scatter one feature's logic across unrelated files.
- **Follow the existing onion structure.** Dependencies point inward (controllers → services →
  stores/domain), never the reverse. New code slots into the current layering; don't invent a
  parallel structure.
- **Reuse before you write.** Prefer the standard library and existing common/shared helpers over
  hand-rolled equivalents. Don't reinvent what already exists — simpler, cleaner code wins.
- **Comment the non-obvious, not the obvious.** The code is mostly self-explanatory — don't narrate
  what it plainly does. Do add a concise comment where a concept or gotcha isn't obvious, or where a
  high-level detail needs describing (the *why*, an invariant, a subtle edge case).
- **Public API first, private helpers last.** In a handler file, order top-to-bottom: `const` blocks
  and template/macro invocations (e.g. `serialize(...)`), then the public handler, then private
  helper procs/funcs at the bottom. Since Nim requires declaration-before-use, add a one-line forward
  declaration near the top for any private helper a public proc calls.

## Backend (`pastebin-api/`)

The Pi runs this **Nim** backend (`task build` builds `pastebin-api/Dockerfile`). It began as a
drop-in port of a .NET backend, but that .NET tree has been **deleted**, and the Nim backend has
since **deliberately diverged** from the old .NET wire/storage format to simplify itself (epoch-millis
timestamps instead of .NET `"o"` text, `""` instead of JSON `null` for empty `contentType`, base62
IDs, `{"id"}`-only create responses). Edit the Nim tree to change runtime behavior. Onion
structure under `pastebin-api/src/`:

- `main.nim` — entrypoint/wiring. `config.nim` — env-var limits + defaults. A couple of never-tuned
  limits (`pastePreviewChars`, `titleMaxChars`) are fixed constants, not env vars.
- **`endpoints/routes.nim` — the route map** (verb → path → handler). Start here to find any
  endpoint. One handler per file under `endpoints/{pastes,files,admin}/`: createPaste,
  rawPaste (`/api/pastes/{id}/raw` streams full text), recentPastes, getPaste; uploadFile,
  uploadFolder (folder→zip), downloadFile, viewFile, createPasteFromFile, getFile, deleteFile;
  admin listPastes/deletePaste (+ `guard.nim`).
- Services: `db.nim` (SQLite via `db_connector`; creates schema `pastes`+`files` on startup),
  `blobstore.nim` (blob store, 2-char sharding `ab/ab12…`, atomic temp→final writes, seekable/Range
  reads; `saveFromString` for inline-overflow, `saveFromFile` for uploads — paste content <256 KB
  stays inline in SQLite, larger → blob), `quota.nim` (per-IP cap `MAX_STORAGE_BYTES_PER_IP`,
  100 MB; usage summed from the DB only), `writequeue.nim` + `pastecache.nim`
  (async write buffer / LRU read cache — see below), `ntfy.nim`, `timeutil.nim` (Unix epoch-millis timestamps), `ids.nim` (8-char base62
  public IDs for pastes/files), `types.nim`, `apperrors.nim`, `json.nim` (response bodies via
  `std/json`'s `%` over the domain records).
- **`writequeue.nim` — async write buffer; `pastecache.nim` — read cache.** Two separate modules
  with no knowledge of each other; `createPasteRecord` writes to both (queue first, then cache) and
  returns the id immediately.
  - **`writequeue.nim`** owns durability. `enqueue` holds the full content in a pending table and
    sends the id down a `Channel`; a single background **persister thread** writes the blob (large)
    + SQLite row, then drops the pending copy. `rawPaste` serves from the pending copy until it is
    on disk, then from the blob (Range-capable) or the row. Over **`CACHE_MAX_BYTES`** (128 MB) of
    unwritten content, `enqueue` returns false and the create is rejected with **HTTP 429 +
    `Retry-After`** — there is no synchronous persist-before-respond fallback. Unwritten content is
    never dropped to make room (it isn't on disk yet). Admin `deletePaste` calls `cancel`, which
    also makes the persister roll back a write already in flight.
  - **`pastecache.nim`** is a plain byte-bounded LRU of *display* Pastes (inline content or an
    8 KB preview) serving `getPaste`, populated on create and on a DB read. Everything in it is
    also on (or headed for) disk, so any entry can be evicted at any time — no pinning, no dirty
    flag, no mutation. Budget is `CACHE_MAX_BYTES div 4`, derived in `main.nim` so there's still
    one knob.
  ⚠️ A paste lives only in RAM between the POST response and the write (sub-second, steady
  state), so a hard crash in that window loses it — same accepted trade-off as the access log. The
  `recent` list stays DB-only, so a brand-new public paste appears there a few seconds late.
  Concurrency mirrors `accesslog.nim`: one process-wide `Lock` per module; `--mm:atomicArc` has no
  cycle collector, so the intrusive LRU list is always unlinked before any bulk drop (`reset`).
- `clientip.nim` — `resolveClientIp`, the client IP for **rate-limit + quota bucketing**. Uses the
  **first `X-Forwarded-For` entry**: Funnel sets XFF to the real public client (dropping any
  client-supplied XFF, so the leftmost hop isn't spoofable via the public path), then nginx appends
  the docker-bridge gateway → `"<client>, 172.18.0.1"`. `X-Real-IP` is nginx's `$remote_addr` (that
  constant gateway), a fallback only — preferring it (an old bug) collapsed every user into one bucket.
- **`../webframework/`** — hand-rolled HTTP stack, no framework dep. **Extracted out of this tree to
  the repo root** so it can be reused; the API reaches it via `--path:".."` in `nim.cfg` and imports
  it package-style (`import webframework/…`). Generic over an app state type `E` (the API binds
  `E = AppConfig`): `httpserver.nim` (`std/net`; streams bodies over the spill threshold to a temp
  file; Range support), `router.nim` (literal + `{param}`, allocation-free path matching), `context.nim`
  (`Ctx[E]` + response/handler helpers), `middleware.nim` (onion chain), `dispatcher.nim` (per-request
  glue), `routetable.nim` (`RouteTable[E]` registration facade), `server.nim` (`serve` entry),
  `multipart.nim` (custom parser). Temp files come from `std/tempfiles`. **There is no app-level
  concurrency limiter** — each worker thread handles one connection at a time, so max in-flight
  requests is exactly `WORKER_THREADS`; burst shedding belongs to nginx's `limit_conn` (see Limits
  below).
- `pastebin.nimble` — deps: `db_connector`, `zippy` (folder→zip); needs `nim >= 2.0`.

Local dev (no Docker; `nim` is on PATH at `~/.nimble/bin/nim`):
- Type-check: `cd pastebin-api && nim check --hints:off src/main.nim` (exit 0 = clean).
- Build: `nim c -o:<out> src/main.nim`.
- Run e2e: `SQLITE_PATH=<dir>/db.sqlite BLOB_STORAGE_PATH=<dir>/blobs PORT=18080
  ADMIN_TOKEN=<tok> <binary>`, then curl `http://127.0.0.1:$PORT/api/…`.
  Blob paths (vs inline SQLite) trigger at paste content >256 KB and on any file upload.

## Deploy

Never build on the Pi (900 MB RAM thrashes). Cross-build arm64 images on a fast workstation, push
them to a **Docker registry running on the Pi**, and have the Pi pull only the changed layers. This
is all driven by **`Taskfile.yml`** (`task --list` for the menu):

- `task setup` — one-time: start the `pastebin-registry` container on the Pi (storage on the data
  stick) + create a local `buildx` builder that trusts the Pi's plain-HTTP registry.
- `task` (= `task build` + `task deploy`) — normal release: `buildx --platform linux/arm64 --push`
  the API + nginx images to `<pi-ip>:5000`, then SSH to the Pi to `docker compose pull` + `up -d`
  (the Pi pulls from its own `127.0.0.1:5000`, trusted-insecure by default under `127.0.0.0/8`).
- `task funnel` — one-time: install Tailscale on the Pi and expose the site via Funnel (idempotent).
- `task ps` / `task logs` — status / follow the API logs on the Pi.

Auth is hands-free: the Pi password lives in **`.taskenv`** (gitignored, `PI_PASS=<pi-password>`) and `ssh`/`scp`
are `sshpass`-wrapped; leave `PI_PASS` empty to use an SSH key instead.

**Deploy runs over the tailnet — the Pi is no longer on a fixed LAN, so always deploy via Tailscale.**
`.taskenv` pins `PI_IP` to the Pi's tailnet address `100.120.214.111` (host `rpi`), where its registry
(`:5000`) and SSH (`:22`) are reachable, so plain `task` just works. Prerequisites: (1) `tailscaled`
running locally (`sudo systemctl start tailscaled` — needs the user's sudo password); (2) the
`pastebin-builder` buildx builder must trust the tailnet registry `100.120.214.111:5000` (insecure-registry
trust is pinned to one `host:port`, so recreate it as in `task setup`).

- **Build stages run natively, not emulated.** Both Dockerfiles pin their build stage to
  `FROM --platform=$BUILDPLATFORM …` (the workstation's amd64) and target arm64 only for the final
  runtime image. The React build is static JS (arch-neutral). The Nim API build stays QEMU-free by
  compiling Nim→C natively on amd64, then cross-compiling that C to arm64 **glibc** with `zig cc`
  (glibc, not musl, so the runtime's `dlopen` of libsqlite3/openssl works — see the Dockerfile
  header). **Don't drop the `--platform=$BUILDPLATFORM` pins** or the heavy steps run under emulation
  again (minutes slower).
- **Only changed layers cross the wire.** The registry lives ON the Pi (the always-on box with a
  stable address; the build machine is on WiFi/DHCP). `buildx --push` sends only new layers, so
  steady-state deploys are ~15 s. `--provenance=false --sbom=false` skips attestation manifests
  (they turn each image into a multi-manifest index and dominated the first push's ~500 MB / ~4 min).
- Public URL: **https://<host>.<tailnet>.ts.net/**. SSH: `pi@<pi-ip>` (OpenMediaVault box).

**Compose files:** `docker-compose.yaml` (local dev, named volumes; nginx on `:80`, override
via `PASTEBIN_HTTP_PORT`), `docker-compose.rpi.yaml` (production: data-stick bind-mounts, memory caps,
non-root user, log rotation, `Production` env, GC heap limit; images pulled from `${REGISTRY}`).

## RPi runtime & restart survival

The stack recovers on its own after a reboot — no manual `task deploy` needed (verified 2026-07-02):

- `docker` and `tailscaled` are both `systemctl enabled`.
- Containers carry restart policies — `deploy-pastebin-api-1` & `pastebin-nginx` = `unless-stopped`,
  `pastebin-registry` = `always`. Docker restarts the already-created containers from locally cached
  images, so the registry is **not** needed to restart the stack (only to deploy new images).
- The data stick is in `/etc/fstab` (`nofail`) and `docker.service` has `RequiresMountsFor=/mnt/usb`
  (drop-in `data-root-mount.conf`), so Docker waits for the stick (which also holds its data-root)
  before starting — no empty-bind-mount race on a clean boot. (OMV's own `waitAllMounts.conf` still lists the old btrfs
  disk's mount in `After=`; harmless, it's ordering only.)
- Tailscale Funnel config persists (`tailscale funnel --bg`), so `https://<host>.<tailnet>.ts.net → :80`
  returns automatically.
- **WiFi failover**: the Pi is wired-primary but auto-connects to WiFi (`wlan0`) if `eth0` loses its
  carrier, and reverts when the cable returns — so an unplugged/dead ethernet link doesn't take the
  site down (Tailscale rides `wlan0`'s same-LAN IP). Driven by `wifi-failover.service` +
  `wifi-regdomain.service` + `/etc/netplan/90-wifi-failover.yaml`. See `rpi-omv-setup.md` → Network.
- ⚠️ `RequiresMountsFor=` + `nofail`: if the stick fails to mount at boot, Docker (and so the site) won't
  start rather than bind-mounting an empty SD-card dir and creating a fresh empty DB.

**magnetico** (DHT crawler + search UI) rides the same prod compose (`docker-compose.rpi.yaml`,
upstream image `ghcr.io/tgragnato/magnetico`, not built here). SQLite at
`<data-disk>/magnetico/` (uid 65532), UI on **:8080 LAN/tailnet only** (never put it behind
Funnel), `mem_limit` = `memswap_limit` = 400m (no swap), behind compose profile `magnetico` (off by
default — see `pi-incident-2026-09-27.md`), rates cut well below defaults for the Pi. Watch disk I/O as the DB
grows — upstream issue #591 reports SQLite thrash when the container is memory-capped.

Box: Pi 3B, Debian 12 (bookworm), kernel 6.12 aarch64, 906 MB RAM / 512 MB swap, Docker 28.4.0 /
Compose v2.39.2, OpenMediaVault 7. OMV's web UI was moved off :80 → **:9000** so nginx can own :80.

## Access log

One row per request in **SQLite** (`access_log`: `at ip verb path status duration_ms`), written by
`accesslog.nim` — an app-level middleware registered as the **outermost** global layer in
`routes.nim`, so it records every access including 404s. (Requests nginx sheds at the edge never
reach it — those are in nginx's log.) Read back by `GET /api/admin/access-log`, newest first and
**paged**: `?limit=` (100 from the admin UI) plus `?before=<row id>`, a rowid cursor rather than an
OFFSET so rows arriving mid-paging can't shift the window. A short page means nothing older is
left; the admin view appends each page into the one list on screen.

Entries are **buffered in memory and inserted in one batched transaction** every
`ACCESS_LOG_FLUSH_MS` (30 s) by a background thread — never one INSERT per request. The buffer is
swapped out under the lock and written outside it, so a request thread never waits on SQLite. Same
accepted trade-off as before, one window wider: a hard crash loses up to the last 30 s of entries.

`ACCESS_LOG_PATH` is now only (a) the **on/off switch** (`""` = disabled) and (b) the **legacy
plaintext log** — the pre-SQLite `access.log` (and any `access.log.<n>` left by the old size
rotation) is imported into the table once at startup, oldest file first, then renamed
`.imported` so a restart can't double-import. Both compose files still mount `/data/logs` for that
migration; the mount can be dropped once every environment has started at least once.

Rows are kept **forever** — no rotation, no row cap, and the old external prune cron is gone (it
was never actually installed on the Pi). At this box's rate (~6k requests/month, ~80 B/row) the
table grows a few hundred KB a year; prune by hand if that stops being true.

## Limits: nginx vs the app

nginx and the API each enforce the same three limits, and **nginx wins two of them**, so the
code-side copies are backstops for a request that bypasses the proxy — which, in the deployed
topology, nothing does. Know which layer actually fires before tuning either:

| Limit | nginx | API | Who actually fires |
|---|---|---|---|
| Concurrency | `limit_conn api_all 30`, `api_write 3` | none — max in-flight == `WORKER_THREADS` (6 prod) | **nginx.** An app-level cap of 30 was deleted: it sat above the worker count, so its 503 branch was unreachable. |
| Body size | `client_max_body_size 51M` | `MAX_REQUEST_BYTES` ~51 MB | **nginx**, on `Content-Length`, before a byte of body is read. Keep the two in sync anyway. |
| Idle timeout | `proxy_*_timeout 600s` | `REQUEST_TIMEOUT_MS` 30 s | **the API** — its 30 s is 20× tighter, so nginx's 600 s never expires first. |

Consequence worth remembering: a burst gets shed by nginx with a 503 that **never reaches the API**,
so it appears in nginx's log and not in `access.log`. Note also that `REQUEST_TIMEOUT_MS` is honoured
only from the image default — neither compose file forwards it, so setting it in `.env` does nothing.

## Gotchas

- SQLite uses WAL → the data dir must be a real POSIX filesystem (not FAT32/exFAT).
- nginx `client_max_body_size` and the API's `MAX_REQUEST_BYTES` must stay in sync (~51 MB default:
  the 50 MB `MAX_FILE_UPLOAD_BYTES` file limit plus multipart-envelope headroom). Both reject an
  oversize upload on `Content-Length` *before* the body is streamed/spilled — the guard that keeps a
  big upload from thrashing the Pi's SD-card-backed temp/swap and wedging the box.
- CORS: the API sets no `Access-Control-*` headers — the SPA is same-origin (relative `/api` base),
  so cross-origin browser access is blocked by default. (The old wildcard `AllowAll` in nginx, a
  leftover from the deleted .NET backend, has been removed.)
- Compose recreates the API container only when `pastebin-api:rpi` resolves to a new image ID;
  if a deploy is interrupted (e.g. Pi reboot mid-`docker load`), the image can land corrupt — re-ship.
- **Production data lives on the 7.5 GB ext4 stick at `/mnt/usb`** (`/dev/sda1`, UUID `<usb-uuid>`,
  `ffff:5678` no-name stick, USB port 1-1.4, fstab-mounted outside OMV) **since 2026-11-15.** Everything
  the stack owns sits under `/mnt/usb/pastebin/`: `deploy/` (compose + `.env`), `db/` (SQLite), `blobs/`,
  `logs/`, `registry/`. `.taskenv`'s `DATA_UUID` names this stick; the Taskfile resolves its mountpoint.
  **Docker's data-root is on it too** (`/etc/docker/daemon.json` → `"data-root": "/mnt/usb/docker"`,
  images + container layers, off the old SD card). The pre-move copy is `/var/lib/docker.old` on the SD
  card (rollback only; delete once trusted). `/mnt/usb/stale-2026-06/` is an old June copy — not live.
- **The old 30 GB btrfs stick (`/dev/sdb`, UUID `<data-uuid>`, SKYMEDI `1516:1226`, port 1-1.5) is
  faulty — don't put live data back on it.** It hung/dropped off the bus on 2026-10-19 (last write
  09:11 UTC, I/O-error panic in magnetico 14:57) and the box sat wedged on blocked I/O for 4 weeks
  without a watchdog reset. Its copy of `pastebin/` is a frozen pre-migration snapshot; only
  magnetico's (stopped) data still points there. Malformed serial descriptor, declares 500 mA.
  Journal is volatile, so the next drop leaves no trace unless you watch `dmesg` live.
- **A *different* btrfs disk (UUID `<omv-disk-uuid>`) is still missing.** OMV's own `shared`/`internal`
  shares and Pi-hole's data reference it, but it isn't attached, so *those* silently fall back to the
  SD-card rootfs. It is unrelated to the pastebin data disk (`<data-uuid>`) above — don't conflate them.
