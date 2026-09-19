# Deploy latency — measured profile

Measured 2026-09-14 against the live Pi (`100.120.214.111`, tailnet). Question: why does
`task` (code → running on the Pi) take over a minute, and what gets it under 30 s.

Everything here is wall-clock from that session. Numbers marked *directional* are not.

## Headline

| | before | after |
|---|---|---|
| one-line API change → serving | **~87 s** | **~61 s median** (57 / 61 / 98) |

Only one change is responsible for the improvement: `stop_grace_period: 0s`. See Changes below.

**30 s was not reached.** The two remaining costs are container recreate on the Pi (31–38 s)
and network transfer (21–60 s, and all of the variance). Neither is addressed yet.

## Phase profile

Three consecutive runs, idle Pi, a genuinely novel source edit each time (so the nim compile
and the pushed layer really differ):

| run | build+push | pi pull | up→serving | total |
|---|---|---|---|---|
| 1 | 36.1 s | 23.8 s | 36.3 s | 98.0 s |
| 2 | 17.8 s | 6.5 s | 30.8 s | 57.0 s |
| 3 | 17.2 s | 4.0 s | 38.1 s | 61.1 s |

Inside `build+push`, attributed from `--progress=plain`:

- `#15` nim cross-compile: **11.1 s** — full 87k-line recompile every build, no nimcache reuse.
- `#19` push of the 3.4 MB binary layer: **10.9 s** ≈ 2.5 Mbit/s.
- nginx image builds in parallel and is cache-hit (~3 s) when the frontend is untouched.

## Changes made

### `stop_grace_period: 0s` on `pastebin-api` (`docker-compose.rpi.yaml`)

The API installs **no SIGTERM handler** — zero hits for `SIGTERM`/`onSignal` across
`pastebin-api/src/` and `webframework/`. So Docker sent SIGTERM, waited out the full 10 s
grace for a signal nothing would act on, then SIGKILLed anyway.

| `docker stop` | samples |
|---|---|
| before | 18.3 s / 21.6 s / 33.4 s |
| after | 8.3 s / 11.4 s / 12.9 s |

Worth **~15–20 s** of every deploy; `up→serving` fell from 53 s to 31–38 s.

No new data loss. Pastes sitting in `writequeue`'s pending table (RAM only, sub-second in
steady state) were *already* being destroyed by the SIGKILL at the end of the grace period —
this only skips the pointless wait before it. A SIGTERM handler that drains the queue would
fix that loss and save the same time, but it was deliberately not taken: kill-and-go was the
call.

### `docker image prune -f` on the Pi

58 → 7 images, **576 MB** reclaimed from the SD card.

**No speed effect.** `compose up -d` on an existing container measured ~9 s both before and
after — the image-graph size was never a bottleneck. Keep it for card wear, not for latency.
Likewise `up -d --no-deps pastebin-api` gained nothing measurable: nginx was not being
restarted anyway.

## What actually dominates now

### 1. Container recreate — 31–38 s, the largest single item

A real deploy changes the image, so compose **destroys and recreates** the container instead
of restarting it:

| | measured |
|---|---|
| stop + start existing container | 17–20 s |
| force-recreate (what a deploy does) | 34–48 s |

The gap is Docker *creating* a container — overlay mount, three bind mounts, network attach —
against `/var/lib/docker` on the **SD card**. Barely varies, so it is not network.

Disk throughput, O_DIRECT 256 MB sequential (measured in a parallel session):

| | write | read |
|---|---|---|
| SD card (`mmcblk0p2`, docker root) | 3.1 MB/s | 5.4 MB/s |
| btrfs `sdb` (db + blobs + registry) | 3.2 MB/s | 27.1 MB/s |
| ext4 `sda1` (`/mnt/usb`, stale) | 7.6 MB/s | 25.2 MB/s |

Container create is read-heavy, and SD reads are ~5× slower than either USB disk — so moving
Docker's data-root is the highest-value remaining change. Two caveats:

- btrfs `sdb` writes no faster than the SD card (3.2 vs 3.1), so a data-root there speeds up
  container *create* (reads) but not layer *extraction* (writes). Only `sda1` writes faster.
- On a Pi 3B, USB and ethernet **share one USB 2.0 bus**, so a USB data-root competes with the
  network transfer that a deploy also needs.
- *Directional:* sequential `dd` is not Docker's workload (many small files + metadata). Treat
  the 5× read gap as a direction, not a predicted speedup.

Docker is genuinely on the SD card, and **explicitly pinned there**:
`/etc/docker/daemon.json` exists (37 bytes, dated 2026-06-29) and contains exactly
`{"data-root": "/var/lib/docker"}`. Someone set that deliberately; find out why before
changing it. The two `docker.service.d` drop-ins — `data-root-mount.conf` and
`waitAllMounts.conf` — despite the first one's name set only `RequiresMountsFor=` and `After=`
for the **btrfs** disk, not `--data-root`.

### 2. Network — 21–60 s, and all of the variance

`eth0` carrier is **0**: the Pi is running on WiFi failover (`wlan0`, 192.168.0.32), and the
build box is on WiFi too (`wlp2s0`, 192.168.0.31). WiFi → AP → WiFi, with WireGuard on top.

5 MB scp: 3.65 s over the tailnet (≈1.4 MB/s), 2.77 s over the LAN IP (≈1.8 MB/s) — so WiFi is
the floor and WireGuard adds ~25 % on top.

Until both ends are wired, every deploy number swings by ±40 s regardless of what else is
fixed. This is the cheapest fix available (plug in a cable) and it makes everything else
measurable.

### 3. Nim compile — 11.1 s

Recompiles all 87k lines every build; the `RUN` layer has no nimcache persistence. A
`RUN --mount=type=cache,target=/src/nimcache` with `--nimcache:` pointed at it should reduce a
one-module change to one recompile + relink. Verify the incremental C output survives the zig
cross-compile before trusting it. Host reference: `nim c -d:release` cold = 8.4 s with gcc.

### 4. SSH handshakes — ~4 s

`task deploy` opens 4+ separate connections at ~0.9 s handshake each. Add
`-o ControlMaster=auto -o ControlPath=… -o ControlPersist=60` to the `SSH`/`SCP` vars in
`Taskfile.yml`.

## Measurement gotchas

Both cost real time this session; avoid repeating them.

- **buildx caches an edit you already built.** Re-applying the same one-line change measures a
  cache hit (1–7 s), not a compile. Inject a unique literal (e.g. a timestamp) per run.
- **Don't poll health over a fresh SSH connection.** One handshake per attempt (~0.9 s) added
  tens of seconds to `up→serving`. Run the poll loop *inside* a single SSH session.
- **`dd conv=fsync` on the SD card reported 254 MB/s** — page cache, not disk. Use
  `oflag=direct` / `iflag=direct`.
- **A concurrent session benchmarking the Pi invalidates everything.** Load average hit 4.94
  with 24–39 % iowait and inflated runs to 71–106 s. Check `/proc/loadavg` and for `D`-state
  processes before trusting a number.
- **`cat … 2>/dev/null || echo "(none)"` turns a permission error into a confident negative.**
  This is how `/etc/docker/daemon.json` (mode 600, root-only) got reported as absent, and a
  destructive `tee` written on top of that. Anything under `/etc` on this box needs `sudo` or an
  explicit exit-code check — never a `||` fallback that cannot tell "missing" from "forbidden".

## Pi state at time of measurement

Up 60 days, 325/906 MB used, 182 MB swap, 52.6 °C, no throttling (`throttled=0x0`).
btrfs data disk mounted (`1226ab66-…`, 421 MB of 30 GB used). Funnel up, site returning 200.
Containers: `deploy-pastebin-api-1` + `pastebin-nginx` (`unless-stopped`), `pastebin-registry`
(`always`).

`/mnt/usb` (`sda1`, 7.5 GB ext4) still holds only a stale copy — nothing live reads it. It is
also, per the table above, the fastest-writing disk on the box.

## Runbook: moving Docker's data-root off the SD card

Section 1 identifies this as the highest-value remaining change. This is the how.

### Which disk

Both candidates are USB and both are in `/etc/fstab` with `nofail`:

| | `sda1` (`/mnt/usb`) | `sdb` (btrfs data disk) |
|---|---|---|
| device | 7.5 GB flash stick | 30 GB "USB Drive" |
| filesystem | **ext4** | btrfs |
| free | 6.8 GB of 7.3 | 29 GB of 30 |
| write / read | **7.6** / 25.2 MB/s | 3.2 / **27.1** MB/s |
| `docker.service` ordering | none — must be added | already has `RequiresMountsFor` |
| storage driver | **`overlay2`, unchanged** | may switch — see below |
| holds | stale copies only | live db + blobs + registry |

Docker currently uses 1.1 GB, so either fits.

**`sda1` is the lower-risk *migration*** — which is not the same as the better host, see
endurance below. It is ext4, the same backing filesystem Docker reports today (`Backing
Filesystem: extfs`), so `overlay2` keeps working and the existing image store rsyncs across and
simply resolves. It is also the fastest-writing disk on the box, which is the half `sdb` does
not improve.

The catch with `sdb`: on a btrfs data-root, Docker may select the **`btrfs` storage driver**
instead of `overlay2`. If it does, the copied overlay2 images are not readable and everything
has to be re-pushed and re-pulled. Driver selection here is version-dependent — do not assume
either way; run `docker info` immediately after the switch and check `Storage Driver` before
deleting anything. Forcing `"storage-driver": "overlay2"` is possible but btrfs is not on
Docker's supported-backing list (ext4 / xfs with ftype=1).

Against both: on a Pi 3B, **USB and ethernet share one USB 2.0 bus**, so a USB data-root
competes with the network transfer a deploy also needs. Currently moot — `eth0` is down and the
Pi is on WiFi — but it is a real cost once the cable is back. `lsblk` confirms both are
`TRAN=usb`; neither is internal.

**Unresolved: endurance, which cuts against `sda1`.** The secondary argument for this whole
change is SD-card lifespan, and `sda1` is a 7.3 GB device — a capacity only flash sticks come
in, and it is the leftover one holding stale copies. Cheap sticks generally have worse write
endurance and far worse small-random-write behaviour than the SD card they would be replacing,
and Docker's churn is exactly that workload. So `sda1` may win the latency argument on
sequential reads while *losing* the lifespan argument that motivated it. This is not measured —
it is the open question, not a finding. (The model strings settle nothing either way:
`ProductCode` and `USB Drive` are both generic placeholders.)

The stronger argument for `sdb` does not rest on endurance at all: the live SQLite db and every
blob already sit on it. If `sdb` is not trustworthy enough for Docker's image store, that is a
far larger existing problem than where the image store lives. That is what makes resolving its
storage-driver question (above) worth more than picking `sda1` by default.

### Procedure

Requires dockerd down, so the site is offline for the copy (~2.5 min at 7.6 MB/s for 1.1 GB).

```bash
sudo systemctl stop docker docker.socket        # the socket too, or activation restarts it
sudo rsync -aHAX /var/lib/docker/ /mnt/usb/docker/

# daemon.json ALREADY EXISTS and already pins data-root (to /var/lib/docker). Edit the value;
# do not `tee` over the file — today its only key is data-root, but overwriting blind destroys
# anything else that has since been added (log limits, insecure-registries, ...).
sudo cp /etc/docker/daemon.json /etc/docker/daemon.json.bak
sudo sed -i 's|"/var/lib/docker"|"/mnt/usb/docker"|' /etc/docker/daemon.json
sudo python3 -c 'import json;print(json.load(open("/etc/docker/daemon.json")))'  # still valid?

# dockerd must REFUSE to start when the stick is absent. Without this it silently creates an
# empty store and every image and container looks deleted — the same failure mode CLAUDE.md
# already documents for `nofail` on the data disk.
printf '[Unit]\nRequiresMountsFor=/mnt/usb\n' \
  | sudo tee /etc/systemd/system/docker.service.d/data-root-usb.conf

sudo systemctl daemon-reload && sudo systemctl start docker
docker info | grep -iE "root dir|storage driver"   # verify BEFORE deleting the old store
```

Then bring the stack back and confirm the site returns 200 before reclaiming:

```bash
sudo mv /var/lib/docker /var/lib/docker.old       # rename, don't delete
# ... verify containers + site ...
sudo rm -rf /var/lib/docker.old
```

Rollback is restoring `daemon.json.bak` over `daemon.json`, removing the `data-root-usb.conf`
drop-in, then `mv /var/lib/docker.old /var/lib/docker` and restarting dockerd — which is why
the old store is renamed rather than deleted, and the config backed up rather than rewritten.

### Mechanisms not chosen

- **Bind-mount over `/var/lib/docker`** via fstab. Works and keeps Docker unaware, but if the
  source is not mounted dockerd builds a fresh empty store on the SD card. `daemon.json` +
  `RequiresMountsFor` fails loudly instead.
- **Symlink `/var/lib/docker`.** Discouraged by Docker's own docs; some tooling follows it
  inconsistently.

### Expected payoff — unproven

Container create is read-heavy and SD reads are ~5× slower than either USB disk, so this
targets the 31–38 s recreate. But the 5× figure is sequential `dd`, not Docker's many-small-
files workload. Measure a full recreate before and after; do not assume a 5× improvement.

Independent of latency, this is the change that matters most for **SD-card lifespan** —
Docker's write churn is what kills these cards, and that argument holds even if the deploy
time does not move.
