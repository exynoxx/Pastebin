# Security review — Pastebin on Pi 3B behind Tailscale Funnel

Date: 2026-09-19. Scope: `webframework/`, `pastebin-api/src/`, `nginx/`, both compose files,
`pastebin-api/Dockerfile`, `Taskfile.yml`, `rpi-omv-setup.md`, and the React frontend
(XSS surface and admin-token handling only). Every finding below was verified against the
code. Includes the bans feature and nginx changes landed in commit `e1b145f`.

## Verdict

From the public internet (via Funnel) there is **no path to code execution, data theft, or
admin takeover**. An internet attacker *can* crash the API (several memory-exhaustion
paths), run stored XSS on the site origin, and permanently ban arbitrary visitors.

Every full-compromise path is on the **LAN / tailnet side**, not through Funnel: a weak
SSH password with passwordless sudo, an unauthenticated image registry, and nginx trusting
a client-supplied `X-Forwarded-For` from direct (non-Funnel) connections.

---

## Status

Fixed in this working tree (verified: `nim check` clean, both compose files validate,
`pastebin-api/tests/e2e_limits.sh` passes 4/4):

| ID | Fix |
|----|-----|
| A2 | Client titles capped at 200 runes (`createPaste.nim`) |
| A4 | `MaxParts = 2048` guard in the multipart loop (`multipart.nim`) |
| A5 | `MAX_PASTE_BYTES` (10 MB) checked before JSON parse, both create endpoints |
| B2 | Pi registry bound to `127.0.0.1`; `task build` pushes through an SSH tunnel |
| B3 | nginx published on `127.0.0.1` in both compose files |

Still open, needs action on the Pi (not doable from the repo): **B1** (SSH keys / disable
password auth) and **B4** (rotate `ADMIN_TOKEN`, `chmod 600` the deployed `.env`).
Everything in section A beyond A2/A4/A5 is unfixed.

Deployment note: B2 changes the builder, so `task setup` must be re-run once before the next
`task build`. B3 takes effect on the next `task deploy`.

---

## A. Reachable from the internet

### A1. Stored XSS on the site origin via inline file view — High

- `pastebin-api/src/endpoints/files/uploadFile.nim:43` stores the multipart part's
  `Content-Type` verbatim (parsed at `webframework/multipart.nim:216`).
- `pastebin-api/src/endpoints/files/viewFile.nim:10` serves the blob inline with that type
  (`webframework/httpserver.nim:209`). `nosniff` is irrelevant when the declared type *is*
  `text/html` / `image/svg+xml` / `application/xhtml+xml`.
- `nginx/security-headers.conf:12`: CSP is `default-src 'self' http: https: data: blob: 'unsafe-inline'`
  — inline script allowed, so it mitigates nothing. It *is* applied to `/api/` responses
  (`nginx/nginx.conf:89`), so a real CSP there would work.

Exploit: `curl -F 'file=@evil.html;type=text/html' https://<host>/api/files/upload`, then open
`/api/files/<id>/raw` — JS runs on the `*.ts.net` origin. Impact ceiling: no cookies; the admin
token is in per-tab `sessionStorage` (`pastebin-frontend/src/pages/Admin.js:13-18`) and the
SPA's raw links open `target=_blank rel=noreferrer`, so direct token theft needs the admin to
navigate same-tab. Realistic uses: a fake `window.prompt('Admin token:')` on the real domain,
defacement/phishing on your origin, same-origin `fetch('/.env')` to ban the viewer (A3),
burning the viewer's quota.

Fix: in `viewFile`, allow-list inline types (`text/plain`, `image/*`, `video/*`, `audio/*`,
`application/pdf`); everything else → `application/octet-stream` + `Content-Disposition:
attachment`. Belt-and-braces in nginx:

```nginx
location ~ ^/api/files/[^/]+/raw$ {
    # same proxy_* + limits as /api/
    include /etc/nginx/security-headers.conf;
    add_header Content-Security-Policy "default-src 'none'; img-src 'self'; media-src 'self'; sandbox" always;
}
```

Independently tighten the site CSP (CRA builds have no inline scripts):
`default-src 'self'; img-src 'self' data: blob:; script-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'self'; object-src 'none'`.

### A2. Unbounded paste title — quota bypass and OOM — High (availability)

- `pastebin-api/src/endpoints/pastes/createPaste.nim:30-31`: an explicit title is only
  `.strip()`ed; only the *derived* title is capped (40 chars).
- `createPaste.nim:32`, `writequeue.nim:53`, `pastecache.nim:73`, `quota.nim:13-14`: size,
  quota, write-queue budget and cache budget all count `content.len` only.
- Title is stored inline in the `pastes` row and echoed by `GET /api/pastes` (up to 100 rows)
  and `GET /api/pastes/{id}`.

Exploit: `POST /api/pastes {"content":"x","title":"<50 MB>"}` at 3 req/s. Each costs 1 byte of
quota, pins ~50 MB in `pastecache` (eviction is by content bytes, so never evicted), ~50 MB on
disk, and the home page's recent list returns N × 50 MB to every visitor. The 250 MB container
is OOM-killed within a minute; nothing consumes quota.

Fix: cap the title in `createPasteRecord` (e.g. 200 chars, 400 on overflow) and count
`title.len` in size/quota and both cache costs. Same for `originalName` (bounded to 64 KB by
`multipart.nim:36`, but not counted — Low).

### A3. Cross-site permanent ban of any visitor — Medium

- `pastebin-api/src/endpoints/admin/bans.nim:45-47`: any request whose path contains `.env`
  (case-insensitive, any position, any method) permanently bans `ctx.ip`. No threshold, no
  expiry, no CSRF/fetch-metadata check.
- `nginx/nginx.conf:101-109` (commit `e1b145f`): routes `/.` paths to the API so the gate sees them.

Exploit: embed `<img src="https://<host>/.env">` on any page, forum post or HTML email. Every
viewer's real public IP (Funnel-supplied, not spoofable) is banned forever, including yours and
everyone behind the same NAT/CGNAT egress. Also matches innocuous paths like `/foo.environment`.

Fix: require a path-segment match (`path == "/.env"` or `startsWith("/.env")`); skip the ban
when `Sec-Fetch-Dest` is `image`/`script`/`style`/`font`/`iframe` or a `Referer` is present;
give auto-bans an expiry (e.g. 24 h) so collateral is bounded.

### A4. Multipart part-count memory amplification — Medium

- `webframework/multipart.nim:187-269`: per-part caps exist (64 KB headers, 1 MB value) but
  there is no cap on the *number* of parts. With `boundary=x` a part is ~6 bytes on the wire
  and ~96 bytes resident.

Exploit: one `POST /api/files/upload` with a 51 MB body of `\n\n\n--x` repeated ~8.9 M times
→ ~1 GB allocated vs `mem_limit: 250m` → OOM-kill; every unpersisted write-queue paste and the
unflushed access-log window are lost. Repeatable.

Fix: `if result.len >= MaxParts: raise newException(MultipartError, "too many parts")` at the
top of the loop (MaxParts ≈ 64).

### A5. JSON create path has no pre-parse size gate — Medium

- `pastebin-api/src/endpoints/pastes/createPaste.nim:56-59`: comment says the 51 MB request cap
  is enough; `std/json` allocates one node per value, so `[0,0,0,…]` at 51 MB ≈ 25 M nodes
  ≈ >1 GB. Even a legitimate 50 MB paste holds ~4 copies in flight.

Fix: `if ctx.req.bodyLen > cfg.maxPasteBytes: respondError(413)` before `parseJsonBodyOr400`
(`webframework/httpserver.nim:71-75` already exposes `bodyLen`).

### A6. Slow-client worker starvation — Medium

- `nginx/nginx.conf:83-84`: `proxy_request_buffering off` + `proxy_buffering off`, so slow
  clients reach the API.
- `webframework/httpserver.nim:277-289`: the only timeout is `SO_RCVTIMEO/SO_SNDTIMEO` — a
  per-syscall *idle* timeout, not a per-request deadline. `Content-Length: 50000000` dripped
  one byte every 29 s holds a worker indefinitely.
- `limit_conn api_all 30` / `api_write 3` are global, and > `WORKER_THREADS` (6), so one or
  two clients pin all six workers; nginx then queues → 504s.
- `httpserver.nim:102-108,180-186`: `streamFileRange` keeps looping after a failed `sendAll`
  (void return), so a stalled 50 MB download costs ~50 × 30 s = 25 min of one worker.

Fix: a wall-clock request deadline in the recv/send loops; `sendAll` returns bool and the
stream loop breaks on failure; a per-IP `limit_conn` below the worker count
(`limit_conn_zone $client_ip zone=api_per_ip:10m; limit_conn api_per_ip 4;`). Optionally
re-enable `proxy_request_buffering` for `/api/` (costs SD writes).

### A7. `location ~ /\.` bypasses all edge limits — Medium

- `nginx/nginx.conf:101-109`: regex locations beat the `/api/` prefix (`:61`). This block has
  no `limit_conn`, no `limit_req`, and inherits `proxy_request_buffering on`.

Exploit: `GET /api/pastes/.abc` or `GET /.x` hits the API unmetered (a SQLite read per hit);
`POST /.x` with a 51 MB body is fully buffered by nginx to the SD-card overlay before proxying.

Fix:

```nginx
location ~ /\. {
    limit_conn api_all 30;
    limit_conn api_write 3;
    limit_req zone=api_rps burst=10 nodelay;
    proxy_request_buffering off;
    proxy_buffering off;
    client_max_body_size 1k;      # probes have no body
    proxy_pass http://backend;
    # …existing proxy_set_header lines + include security-headers.conf
}
```

Or make `/api/` win: `location ^~ /api/`, and handle the probe in `location = /.env`.

### A8. Access-log line injection — Medium

- `webframework/httpserver.nim:252,255`: path is `decodeUrl()`ed before routing, so `%0a`,
  `%0d`, `%20` become LF/CR/space.
- `pastebin-api/src/accesslog.nim:84-85`: logs the decoded path, space-separated.
- `pastebin-api/src/endpoints/admin/listAccessLog.nim:15-21`: parses by plain split; its
  comment "paths are URL-encoded (no spaces)" is false.

Exploit: `GET /x%0a2026-09-19%2012:00:00Z%20203.0.113.5%20GET%20/.env%20403%201ms` writes a
forged second line attributing a `/.env` probe to any IP; the admin page offers to ban it.
`%20` alone shifts the status/duration columns.

Fix: keep the raw request-target on `Request` (`rawPath`) and log that, or strip bytes
`< 0x21` from the logged path; validate the status token is numeric when parsing.

### A9. Low

- **Error text leaks paths.** `uploadFile.nim:54`, `uploadFolder.nim:70` return
  `"Upload failed: " & e.msg` (temp/blob paths, SQLite errors). Return a constant; log `e.msg`.
- **Private ids published to ntfy.** `ntfy.nim:50-62` pushes title + id + click URL for every
  create/upload. ntfy.sh topics are world-readable to anyone who knows the name; "private"
  visibility is only id-unguessability. Use a long random topic or self-hosted ntfy; omit the
  title for private items.
- **Deleted paste can be re-cached.** `admin/deletePaste.nim:16-21` removes from cache before
  the row delete; a concurrent `getPaste` that already read the row re-`put`s it. Remove from
  cache again after the row delete.
- **Bare CR in a stored part header.** `multipart.nim:109` strips only a trailing CR; a mid-value
  CR is emitted verbatim in the response header (`httpserver.nim:114`). nginx rejects it (502),
  so harmless via the public path. Reject header bytes `< 0x20` in the parser.
- **Temp files via `genTempPath` + `open(fmWrite)`** (`httpserver.nim:82-83,339-341`,
  `multipart.nim:223-227`): no `O_EXCL`, mode 0644. Single-uid container → hygiene only.
  Use `createTempFile`.
- **Headers.** `security-headers.conf:6-11`: the "HSTS is meaningless" comment is wrong — nginx
  headers pass through Funnel to the browser over HTTPS. `Referrer-Policy
  no-referrer-when-downgrade` leaks private paste/file URLs in `Referer` to external links.
  `X-XSS-Protection` is deprecated. No `Permissions-Policy`.

  ```nginx
  add_header Strict-Transport-Security "max-age=31536000" always;
  add_header Referrer-Policy "strict-origin-when-cross-origin" always;
  add_header Permissions-Policy "camera=(), microphone=(), geolocation=()" always;
  # delete X-XSS-Protection
  ```
- **Resilience hardening** (`httpserver.nim`): Defects escape `except CatchableError` at `:373`
  and would kill the process (none found user-reachable — checks are on); the accept loop
  busy-spins on `EMFILE` at `:396-399` (add a short sleep); worst-case temp usage is
  ~600 MB on the container overlay (6 spilled bodies + 6 part copies).
- `stop_grace_period: 0s` (`docker-compose.rpi.yaml:57`) SIGKILLs the API on every deploy; any
  paste accepted in the second before is lost. Data-loss note, not security.

---

## B. Reachable from LAN / tailnet only

These are the real compromise paths. CGNAT + Funnel (one mapping, `443 → http://localhost:80`,
`Taskfile.yml:190`) keep them off the public internet — the only reason they are not Critical.

### B1. SSH: 4-letter dictionary password, `pi` with passwordless sudo + `docker` group — High

- `.taskenv` (`PI_PASS=`, 4 lowercase letters, common word — its own header admits it);
  `rpi-omv-setup.md:54-60,144,212`.

Exploit: any LAN device (guest WiFi, IoT, a compromised laptop) or tailnet peer runs a
wordlist against `ssh pi@<pi>`; falls in seconds → root → SQLite DB, all blobs, `.env`
(admin token, ntfy topic, Tailscale auth key), Docker socket, and the ability to replace the
images every public visitor is served.

Fix: `ssh-copy-id pi@rpi`, then `/etc/ssh/sshd_config.d/hardening.conf`:

```
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
```

Blank `PI_PASS=` in `.taskenv` (Taskfile already falls back to key auth, `Taskfile.yml:55-56`).
Change the account password regardless (OMV login).

### B2. Docker registry on `0.0.0.0:5000`, no auth, no TLS — supply-chain poisoning — High

- `Taskfile.yml:87` `-p {{.REG_PORT}}:5000` (all interfaces); `Taskfile.yml:44` pushes to
  `{{.PI_IP}}:5000` directly. The comment in `docker-compose.rpi.yaml:27-28` claiming pushes go
  over an SSH tunnel is stale.

Exploit: anyone on LAN/tailnet adds `<pi>:5000` to `insecure-registries`, pushes a malicious
`pastebin-nginx:rpi` (runs as container root, owns host :80) or `pastebin-api:rpi` (DB + blobs
mounted rw, `ADMIN_TOKEN` in env). The next `task deploy` (`Taskfile.yml:157-161`) runs it.
Also disk-fill DoS by pushing layers.

Fix: `-p 127.0.0.1:{{.REG_PORT}}:5000` and push through `ssh -N -L 5000:127.0.0.1:5000` opened
by the `build` task (Docker trusts `127.0.0.0/8` as insecure by default, so the custom
`--config` builder can go away).

### B3. nginx :80 on all interfaces + appended `X-Forwarded-For` — IP spoofing — Medium

- `docker-compose.rpi.yaml:72-73` publishes `80:80` on all interfaces (also
  `docker-compose.yaml:40`).
- `nginx/nginx.conf:78,106` `$proxy_add_x_forwarded_for` *appends*; `nginx.conf:31-35`
  `limit_req` keyed on first XFF; `clientip.nim:18` takes `split(',',1)[0]`; consumers:
  `bans.nim:43,46`, `quota.nim:13`, `guard.nim:101,108`, `accesslog.nim:84`.
- Via Funnel this is correct (Funnel rewrites XFF — verified live 2026-07-04). It is wrong for
  any client that reaches nginx directly.

Exploit from LAN/tailnet: `curl -H 'X-Forwarded-For: 1.2.3.4' http://<pi>/.env` bans anyone;
rotating a fake XFF per request defeats the admin lockout, the 3 r/s rate limit, and the
100 MB per-IP quota; arbitrary strings land in the `ip` column of `access.log`.

Fix (one line; Funnel targets `localhost:80` so nothing breaks):

```yaml
ports:
  - "127.0.0.1:${PASTEBIN_HTTP_PORT:-80}:80"
```

(nginx `realip`/`set_real_ip_from` does not help — the untrusted hop *is* the direct client.)

### B4. Admin token strength and `.env` handling — Medium

- `.env`: `ADMIN_TOKEN` is 9 chars. `.env.example:58-62` endorses 5-char tokens on the strength
  of the per-IP lockout — which B3 shows is bypassable. `Taskfile.yml:151` scp's `.env` (also
  `TS_AUTHKEY`, `NTFY_TOPIC`) to the Pi as mode 0644.
- `guard.nim:90` length check is not constant-time (minor with the lockout).

Fix: `openssl rand -base64 24`; `chmod 600` the deployed `.env`; make `TS_AUTHKEY` one-shot
and revoke after `task funnel`.

### B5. Low

- **Docker hardening** (`docker-compose.rpi.yaml:25-80`): nginx runs as container root; neither
  service has `read_only`, `cap_drop: [ALL]`, `no-new-privileges`, `pids_limit`. Floating base
  tags (`nginx:alpine`, `debian:bookworm-slim`, `node:20-alpine`, `registry:2`); zig tarball
  fetched without checksum (`pastebin-api/Dockerfile:29`); `npm ci || npm install`
  (`nginx/Dockerfile:10`) silently degrades to an unlocked install.
- **Other LAN/tailnet services** (`rpi-omv-setup.md:132-181`): OMV web UI :9000 without TLS,
  `omv_cterm` web shell :4999, Pi-hole :8080/:443/:53 (`listeningMode=all`), Samba, LLMNR,
  WS-Discovery. Restrict via Tailscale ACL; disable `omv_cterm`; confirm the OMV admin
  password was changed from the default.
- **Taskfile hygiene**: `SSHPASS` exported into every task's environment including the buildx
  processes (`Taskfile.yml:29-30`); `rpi-omv-setup.md:251` documents `StrictHostKeyChecking=no`
  (remove); dead `RATE_LIMIT_GLOBAL_CONCURRENCY` in `.env:31`.

---

## C. Checked and found solid

- **SQL:** every runtime statement uses `?` binding, including the new `banned_ips` queries and
  `LIMIT ?` via `clampedQueryInt`. Only constant table/column names are concatenated (`PRAGMA`/
  `ALTER` in schema migration). Ban lookup is exact match.
- **Path traversal:** filesystem paths derive only from DB-sourced 32-hex `BlobId`s
  (`blobstore.nim:16-27`, from `urandom`); no client value touches a path. `zipEntryName`
  strips `.`/`..`/separators.
- **IDs:** `ids.nim` uses `std/sysrand` with rejection sampling; ~47.6 bits, enumeration
  infeasible at 3 r/s.
- **Admin guard:** header-only (never query string, so never logged), constant-time byte
  compare, fail-closed on empty `ADMIN_TOKEN`, escalating per-IP lockout with no thread-blocking
  sleep, applied as first line of all six admin handlers and `DELETE /api/files/{id}`.
- **Bans:** `banGate` global inside the access log; admin-prefix bypass is intentional and safe;
  ban/unban routes guarded; banned clients cost one indexed read.
- **HTTP parsing:** release build has bounds checks on (no `-d:danger`/`--checks:off`);
  request smuggling impossible (one request per connection, `Transfer-Encoding` ignored);
  Content-Length overflow/negative/mismatch handled; 64 KB header cap; `decodeUrl` never raises;
  `{param}` can never contain `/`; Range parsing correct on every edge case tested.
- **Response construction:** all app-supplied header values are constants or integers;
  `Content-Disposition` sanitizer (`downloadFile.nim:11-33`) is CRLF/quote-safe and RFC 5987.
- **Frontend:** no `dangerouslySetInnerHTML`/`innerHTML`/`eval`; user content rendered as React
  text; files rendered only via `<img>` for `image/*`; every `target=_blank` has
  `rel=noreferrer`; URLs built from server-issued ids only.
- **Topology:** API :8080 is `expose:` only (docker bridge); Funnel exposes exactly one mapping;
  no port forwards (CGNAT); `client_max_body_size 51M` matches `MAX_REQUEST_BYTES`; body
  rejected on `Content-Length` before streaming; no CORS headers; `server_tokens off`;
  `add_header` inheritance handled correctly in every location; API runs as uid 1654 with
  `mem_limit 250m`, no privileged/host-network/socket mounts; `.env`/`.taskenv` gitignored and
  no secrets in tracked files.

---

## D. Fix order

1. **B1 + B3 + B2** — SSH keys only; bind nginx to `127.0.0.1:80`; bind the registry to
   `127.0.0.1:5000` and push over an SSH tunnel. Three small changes remove every
   full-compromise path.
2. **A2, A4, A5** — title cap counted in quota/cache; `MaxParts` in the multipart loop; body
   size gate before JSON parse. Removes the one-request OOM kills.
3. **A1** — inline-type allow-list in `viewFile` + `sandbox` CSP on `/api/files/*/raw`; tighten
   the site CSP.
4. **A3 + A7** — follow-up on commit `e1b145f`: path-segment match, skip sub-resource fetches,
   expiring auto-bans; add limits and unbuffered proxying to `location ~ /\.`.
5. **A6, A8** — request deadline + stop-on-failed-send; log the raw path.
6. **B4** — rotate `ADMIN_TOKEN` to 24+ random bytes; `chmod 600` the deployed `.env`.
