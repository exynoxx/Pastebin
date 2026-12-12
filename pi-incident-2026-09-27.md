# Pi incident, 2026-09-26/27: hourly reboots and a 7 h site outage

Investigated 2026-09-27. Unless marked CEST, all times are UTC; CEST = UTC+2.

## Summary

- **Symptom:** from 12:20 to 19:22 on Sep 27, `https://rpi.deer-hue.ts.net/` returned **502**. Before that, the Pi had **rebooted uncleanly about every hour for about 27 h**.
- **Trigger:** magnetico, deployed Sep 26 07:38. Its memory growth pushed the box into swapping onto a 2016 SD card. The card failed reads, processes crashed, and the 15 s hardware watchdog reset the board.
- **Scope of the explanation:** that chain accounts for 11 of the 13 resets. Two resets, plus two WiFi dropouts, look like hardware (power, SD card or WiFi chip), and the logs can't prove which.
- **Temporary fix:** nginx was started by hand, and the site returned 200. magnetico has been left stopped, and the box has been stable since.

## Chain of events

1. **Sep 26 07:38: magnetico deployed.** Before this the Pi had been up for 6.5 days, and about 65 days before that.
2. **magnetico crawls hard.**
   - It adds about 40–55 torrents per minute; its DB reached 242 MB in about a day.
   - It has `mem_limit: 400m`, but Docker's `MemorySwap` is 800 MB, so it can push **400 MB into swap**.
   - Swap is `/var/swap`, 512 MB via `dphys-swapfile`, on the **SD card**. The card is "SD16G", manufactured 04/2016.
   - Memory cgroups are enforced, so the kernel pages magnetico out instead of killing it.
3. **After about 40–55 min of crawling**, host memory sits at 500–750 of 906 MB, with page cache squeezed to about 50–100 MB.
4. **A scheduled job adds the last push.**
   - `omv-mkrrdgraph` runs every 15 minutes and adds about 250 MB per run; cron.hourly runs at :17.
   - Memory goes to about 95%, load to 17–31, and iowait to about 77%.
5. **The SD card fails swap reads.**
   - Today at 12:18 there were 7× `I/O error, dev mmcblk0` / `Read-error on swap-device`.
   - One read was outside swap, inside `/usr/bin/dockerd`.
   - Whatever owns the lost page dies with SIGBUS. If PID 1 stalls for more than 15 s, OMV's `RuntimeWatchdogSec=15` hardware watchdog resets the board.
   - `vcgencmd get_rsts` = `0x20`, a watchdog/software reset. The power-on bit `0x1000` is not set, so this was not a power loss.
6. **The cycle repeats.** The reboot takes about 3 min, magnetico restarts, and the cycle phase-locks to the hour. 10 of 14 crashes happened at :29–:33.

### Today's variant: why the site stayed down

| Time | Event |
|---|---|
| 12:17 | Memory at 93–95%, load 17.7 |
| 12:18:07 | SD card swap read errors |
| 12:18:45 | containerd crashes with SIGBUS |
| 12:19:44 | dockerd crashes with SEGV |
| 12:20:18 | magnetico crashes with SIGBUS, which frees the memory, so the box does **not** reset |
| 12:20:25 | dockerd restarts. Because `live-restore` is off, it kills the containers that are still running and marks them `HasBeenManuallyStopped` |
| After | `unless-stopped` doesn't restart nginx or magnetico. The registry uses `restart: always`, so it comes back. With nothing listening on :80, Funnel returns 502 |
| 12:15 onward | cron is alive but runs no jobs, so DuckDNS and the OMV graphs go stale. This is likely more collateral damage from the swap failure |

## Evidence

- **magnetico is the trigger.**
  - All resets started after it was deployed.
  - On Sep 26–27 WiFi was dead for 15 h. magnetico sat idle, memory stayed flat at about 280 MB, and the box passed every :17 and :30 slot.
  - Since magnetico died at 12:20 there have been no crashes (8 h and counting).
- **Real crash times** come from `torrents.discovered_on` in magnetico's DB and from uptime resets in collectd's `uptime.rrd`. `last -x` times are fake-hwclock values that always end in :17, so they can't be used.
- **Storage.**
  - The btrfs data disk `sdb` is healthy: device stats all 0, and today's scrub found no errors.
  - `pastebin.db` passes `integrity_check`.
  - The ext4 rootfs is clean, with errors_count 0.
- **Thermal.** No problem: 53–58 °C, and `get_throttled=0x20000` (one freq-cap event, no undervoltage flag this boot).

## Unexplained: 2 resets and 2 WiFi dropouts

- **Two resets on Sep 27, at about 08:25 and 08:32.** Memory was 256–445 MB, load about 1.3, and magnetico was idle. The reset came within about a minute of normal samples. One boot never reached multi-user.
- **WiFi (`wlan0`) died twice** (Sep 26 16:05 → reboot, Sep 27 07:43 → reboot) and came back only after a reboot.
- **eth0 has had no carrier since at least Sep 20**, so the box runs on WiFi.

Likely causes are a power sag (the undervoltage warning seen earlier fits), the failing SD card hanging I/O, or the WiFi chip. None can be confirmed, for three reasons:

- journald is `Storage=volatile`.
- rsyslog files have been empty since Sep 2025.
- Nothing records throttle or voltage state.

## Fixes (priority order)

| # | Fix | Why |
|---|---|---|
| 1 | Keep magnetico off. To bring it back: `memswap_limit` = `mem_limit` ≈ 250m, `GOMEMLIMIT` below that, and much lower `--leech-max-n` / `--indexer-max-neighbors` | Removes the trigger |
| 2 | Swap → zram; disable `dphys-swapfile` | Breaks the path from memory pressure to SD errors to a reset |
| 3 | Replace the SD card, and keep an image until then | Old card, failing reads |
| 4 | `"live-restore": true` in `/etc/docker/daemon.json`, and/or `restart: always` | A dockerd crash then no longer leaves nginx down |
| 5 | journald `Storage=persistent` with `SystemMaxUse` | The next crash or undervoltage leaves evidence |
| 6 | Check the PSU and cable (official 5.1 V / 2.5 A) and the eth0 cable | For the hardware-looking resets and the WiFi drops |
| 7 | `sudo systemctl restart cron` | Stalled since 12:15 |
| 8 | Remove the stale OMV filesystem `63bf471e` | Clears the monit mount retry every 30 s (log noise) |
