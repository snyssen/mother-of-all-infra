# Streaming stack overhaul — plan

Status: **Tools evaluated and Transmission/qBittorrent switch analysed 2026-12-10;
nothing changed yet.** Grew out of the
[data retention plan](retention.md#torrents), which hands its torrent policy over to
this one.

## Goal

The `streaming` stack (`nix/hosts/apps-01/compose/streaming/`) works, but it is the
least declarative stack on apps-01, and it has no answer for three problems:

1. **Torrents outlive their media.** Imports are hardlinks, so a torrent whose media
   has left the library still holds the full space. The policy, decided in the retention
   plan: **seed while the media is in the library, remove the torrent (with its data) as
   soon as it isn't.**
2. **Stuck downloads** (stalled, failed imports, endless metadata fetching) sit in the
   queues until someone notices.
3. **Silent corruption in the library.** Several music tracks were found cut short:
   playback stops partway through. Nothing detects this today.

And one goal in its own right:

4. **Declarative configuration**, as for the rest of apps-01: settings in git, secrets
   from sops, nothing that only exists because it was clicked together in a UI.

## Current state

| | Declarative today | Configured in the app's UI |
|---|---|---|
| Download clients | Transmission's `settings.json` and SABnzbd's `sabnzbd.ini`, installed by `streaming-download-clients-config` (secrets from sops); the VPN (gluetun) and Transmission's peer port (`transmission-peer-port` timer) | Nothing |
| \*arr apps (Sonarr 4, Radarr 7, Lidarr 3, Prowlarr 3, Bazarr 1.6) | Image, mounts, `PUID`/`PGID`, Traefik routes | **Everything else**: download clients, indexers, root folders, quality profiles, custom formats, naming, connections, API keys. Stored in each app's `config.xml` and SQLite database, backed up by `streaming-config`. |
| Jellyfin, Audiobookshelf, Pinchflat, Lidatube, Lidify, AudioMuse | Image, mounts, OIDC client on Authelia's side | App settings |
| PeerTube | Mostly (`peertube.nix`) | |

Layout: everything is under `/mnt/bulk/streaming`, mounted as `/data` in the \*arr apps,
Transmission (`/data/torrent`) and SABnzbd (`/data/usenet`), following TRaSH Guides. One
mount is what makes hardlinks possible. Whether they actually happen is
[the first thing to check](#phase-0-checks-before-anything-else).

## Tools evaluated

Read on 2026-12-10 from each project's README and release pages. Cleanuparr was also
checked against its source code, because its docs site could not be fetched.

### Download and torrent cleanup

| Tool | Fit | Verdict |
|---|---|---|
| **[Cleanuparr](https://github.com/Cleanuparr/Cleanuparr)** | Supports **Transmission**, SABnzbd, Sonarr, Radarr, Lidarr. Stuck, failed, slow and metadata-stalled cleanup with a strike system, and a re-search after removal. **Unlinked downloads work with Transmission** (see below). Also scans for orphaned files no torrent claims. v2.11.3 (2026-11-29), active, GPL-3.0. | **Adopt if staying on Transmission.** The only tool that covers problems 1 and 2 with Transmission. Its drawback is the configuration model. |
| [decluttarr](https://github.com/ManiMatter/decluttarr) | Declarative YAML config, secrets from env or file, which is exactly the model wanted. But it supports **qBittorrent and SABnzbd only**: `remove_done_seeding` and `remove_stalled` are qBittorrent-only, and it never checks hardlinks. No releases; installed from a branch. | **Adopt with qBittorrent**, for the queue cleanup ([switch analysis](#transmission-or-qbittorrent)). |
| [prunerr](https://github.com/rpatterson/prunerr) | Transmission, hardlink-aware, but it's a *perma-seed* tool: it keeps everything seeding and deletes only when disk space runs low. That's the opposite of the policy. The GitHub mirror is stale (last release 2023-11); development moved to GitLab, unverified. | Reject |
| [Maintainerr](https://github.com/Maintainerr/Maintainerr) | Library cleanup driven by watch status, with Jellyfin support, and Transmission support since v3.28. | Out of scope: deleting media stays a manual decision. Noted in case that changes. |
| [qbit_manage](https://github.com/StuffAnThings/qbit_manage) | qBittorrent only. Tags torrents with no hardlinks outside the download root (`noHL`). A `share_limits` group with `cleanup: true` removes matching torrents **with their data**, through a recycle bin with its own retention. Also cleans up orphaned files, with retention. YAML config, secrets via `!ENV`, ships with `dry_run` on, runs on a schedule. | **Adopt with qBittorrent**, for the torrent policy ([switch analysis](#transmission-or-qbittorrent)). |

**How Cleanuparr does the torrent policy with Transmission.** Read from its source,
`main` on 2026-12-10:

- Transmission's service inherits the "unlinked" capability shared by every torrent
  client.
- For the torrents in the categories it is told to watch, the *Unlinked* job checks the
  files' hardlink counts. When nothing outside the torrent links to them, it marks the
  torrent: either by adding a Transmission 4 **label** (`UseTag`), or by moving the data
  to a subdirectory. **Use the label**: it's harmless and doesn't move data.
- A *seeding rule* for Transmission (`TransmissionSeedingRule`) can match that label
  (`TagsAny`) and remove the torrent after a maximum seed time, **with its data** when
  `DeleteSourceFiles` is set.
- "Ignored root dirs" keep links *inside* the download directory (cross-seeding) from
  counting as library links.
- The result is exactly the policy: unlinked, then labelled, then removed. It splits
  safely into a harmless step (labelling) and a destructive one (deleting), which can be
  turned on separately.

**Its drawback: settings live in SQLite** (`/config/cleanuparr.db`, or optionally
Postgres), edited in its web UI on port 11011. They aren't in a file. That's the same
situation as the \*arr apps today, so it makes nothing worse, but it isn't declarative.
Two ways to handle it:

- **Accept it**, and back up its `/config` with `streaming-config`. Recommended to
  start with.
- **Seed it from Nix**: the UI is backed by a REST API (`/api/...` controllers), so a
  oneshot could PUT the config after start. That's fragile across upgrades, so only do it
  if the config turns out to drift.

### Transmission or qBittorrent

The torrent client's UI is almost never opened, so the choice comes down to which
client makes the rest of this plan simpler. Analysed 2026-12-10.

**What qBittorrent does *not* change: Cleanuparr.** In Cleanuparr's source, Transmission
and qBittorrent have exactly the same feature set: queue checks, file blocking, orphan
claims, seeding cleanup, unlinked, seeder filters, dead torrents, tag filters, error
recovery. Switching gains nothing if Cleanuparr is the tool.

**What it does bring**

1. **A fully declarative torrent lifecycle.** The two qBittorrent-only tools
   together cover what Cleanuparr does, with config files instead of a UI database:
   - **qbit_manage** does the retention policy:
     - `tag_nohardlinks` tags torrents in the \*arr categories whose files have no
       hardlink outside the download root (`/data/torrent`).
     - A `share_limits` group on that tag, with `cleanup: true` and a short
       `max_seeding_time`, removes the torrent and its data. The data goes through its
       recycle bin first (`recyclebin.empty_after_x_days`), which is a grace period for
       free.
     - The library (`/data/media`) is outside the download root, so the default
       `ignore_root_dir: true` is right. Links *inside* `/data/torrent`, such as
       cross-seeds, don't count as "still in the library".
     - It also moves orphaned files to a holding directory with their own retention,
       and refuses to touch more than a set number of them in one run.
   - **decluttarr** does stuck downloads, for Sonarr, Radarr, Lidarr, and SABnzbd as
     well: failed downloads and imports, missing metadata, slow and stalled downloads.
     Stalled and metadata detection need qBittorrent, which is why it's no use with
     Transmission.
   - Both are YAML, rendered by `sops.templates` like `sabnzbd.ini`. Secrets come through
     `!ENV`, and decluttarr also takes `api_key_file`. That meets
     [goal 4](#goal) for the download side, which Cleanuparr can't.
2. **Port forwarding without the timer.** gluetun runs
   `VPN_PORT_FORWARDING_UP_COMMAND` each time ProtonVPN hands out a port, and its wiki
   gives the qBittorrent version: a `wget` to `/api/v2/app/setPreferences` setting
   `listen_port`, plus a down command resetting it, which works around a qBittorrent bug
   on reconnects. That replaces `transmission-peer-port` and its timer, which polls
   every 5 minutes. The repo's comment explains why Transmission couldn't do this:
   gluetun's image can't do Transmission's RPC session handshake.
3. **Native categories and tags.** Transmission has no categories: the \*arr apps (and
   Cleanuparr) use the last directory of the download path instead. qBittorrent's
   categories and tags are what the tools above match on.
4. **The ecosystem default.** TRaSH Guides and most \*arr tooling assume qBittorrent
   first, which this evaluation shows: decluttarr and qbit_manage are the
   qBittorrent-only half.

**What it costs**

| Item | Work |
|---|---|
| Container | Swap `torrent` for `lscr.io/linuxserver/qbittorrent`, same `network_mode: service:vpn`, same mounts (`/config` → `/mnt/bulk/torrent`, `/data/torrent`). |
| Web UI port | **Not 8080**: SABnzbd already listens on 8080 in the shared `vpn` namespace. Set `WEBUI_PORT` (for example 8090), point the Traefik `torrent` service at `vpn:8090`, and use the same port in gluetun's up command. |
| Config | Install `qBittorrent.conf` before start, as `settings.json` is today. qBittorrent writes its config back on exit, like Transmission, so it gets installed on every start. Keys to set: save path `/data/torrent`, categories, the localhost auth bypass (`WebUI\LocalHostAuth=false`), and an auth whitelist for Traefik's network, which keeps today's model of no client login behind Authelia. Without a configured login, recent versions print a new temporary password on every start. **Check the exact key names against the current version.** |
| Disk I/O | libtorrent 2 uses memory-mapped files by default, which has a history of trouble on network filesystems, and `/mnt/bulk` is NFS. Set the disk I/O type to POSIX-compliant, or use the image's `libtorrentv1` tag. Unverified for this setup: watch memory and throughput after the switch. |
| gluetun | Add the up and down commands. Remove `transmission-peer-port` and its timer from `default.nix`. |
| \*arr apps | Add qBittorrent as a download client in Sonarr, Radarr and Lidarr with the same categories (`tv`, `movies`, `music`), and disable Transmission. Remove it once its queue is empty. UI work, or Configarr if [phase 4](#phase-4-configarr) comes first. |
| Existing torrents | See below. |
| Backups | None today and none after: the client's config holds no state worth keeping beyond the torrent list. |

**The existing torrents.** Two options:

- **Start fresh (recommended).** Point the \*arr apps at qBittorrent and let Transmission
  run, without the forwarded port, until its last download finishes. Then remove every
  Transmission torrent *with data* and drop the container. This frees no space for media
  still in the library, because the library copy is the other hardlink. It only frees
  space for torrents already orphaned, which is the cleanup the policy wants anyway. The
  only loss is the seeding of old torrents. Before removing torrents from a private
  tracker, check whether it requires a minimum seed time.
- **Migrate.** Add each `.torrent` from Transmission's `/mnt/bulk/torrent/torrents/` to
  qBittorrent with the same save path and category, then let it recheck. That's
  scriptable through qBittorrent's API, but no well-known tool was found, and the
  recheck reads every byte over NFS. Only worth it if keeping old torrents seeding
  matters.

**Effort: small to moderate**, about the size of one stack change plus UI work in three
\*arr apps. Risk is low. The two clients can overlap, so there's no download downtime,
and going back means pointing the \*arr apps at Transmission again. Only one of the two
can hold the forwarded port at a time.

**Recommendation: switch, and use qbit_manage plus decluttarr instead of Cleanuparr.**
With the UI irrelevant, the deciding points are declarative config (goal 4) and losing
the peer-port timer. Two tools instead of one is the price. If the switch doesn't
happen, Transmission plus Cleanuparr remains a complete answer to problems 1 and 2.

### Library integrity

| Tool | Fit | Verdict |
|---|---|---|
| **[checkrr](https://github.com/aetaric/checkrr)** | Runs ffprobe, a magic-number check and a MIME-type check, and stores a hash of every good file (bbolt DB) to notice later changes. Has `ffmpeg-quick` and `ffmpeg-full` modes, which look decode-based but are undocumented. On failure, it deletes the file and asks the \*arr app to grab it again. Sonarr and Radarr are documented; Lidarr is accepted as a `service` but the flow isn't described. Each app has `process: false` for report-only. YAML config, ntfy notifications, daily cron. v3.6.1 (2026-02), slow but alive. | **Adopt in report-only mode** first. Whether it catches *truncated* audio is undocumented, so test it on the known-bad tracks before trusting it. |
| [Tdarr](https://github.com/HaveAGitGat/Tdarr) | Has health checks, but it's a distributed transcoder, which is far too heavy for this. | Reject |

**Before any tool: find out why the tracks are truncated.** The pool is btrfs RAID1
with checksums and a scrub (hypervisor-01), so files rotting on disk is the least
likely cause. More likely:
- an interrupted download or import;
- the prod → apps-01 migration copy;
- a bad release.

Two checks:

- **Compare with the backups.** `music` is backed up on-site and off-site. A snapshot
  from before the cutover (`ar:location:music`, host `snyssen.be`) holding the same track
  at a larger size points to the migration, and the fix is a restore, not a re-download.
  Do this **before** the [retention plan](retention.md#autorestic-snapshots) forgets
  the pre-cutover snapshots.
- **Scan the music library once**: `flac -t` for FLAC, and a full decode
  (`ffmpeg -v error -i <file> -f null -`) for everything else. Either reports a file that
  ends early. This is also the reference list to test checkrr against.

### Declarative \*arr configuration

| Tool | Fit | Verdict |
|---|---|---|
| **[Configarr](https://github.com/raydak-labs/configarr)** | TRaSH custom formats and quality profiles, as Recyclarr does. Its recent releases add download clients, notification connections, import lists, and general and auth settings. Secrets via `!secret`/`!env`/`!file`, which fits sops-rendered files. Sonarr 4 and Radarr 5–7; Lidarr experimental. v1.41.1 (2026-11-29), frequent releases. | **Evaluate first.** The only maintained tool that goes past quality profiles. |
| [Recyclarr](https://github.com/recyclarr/recyclarr) | TRaSH quality profiles, custom formats, quality definitions, naming. Sonarr and Radarr only. v9 runs as a server with scheduled syncs. Very active. | Fallback, if Configarr's extra scope turns out unreliable. It covers profiles only. |
| [Buildarr](https://github.com/buildarr/buildarr) | The most complete model: idempotent, and can delete what isn't in the config. But Lidarr and Bazarr are still to-do, Sonarr 4/Radarr 7 support is unconfirmed, and there's been no release since 2024-04. | Reject, stalled |
| [Flemmarr](https://github.com/Flemmarr/Flemmarr) | Raw API payloads. Not idempotent, and its author says they don't maintain it. | Reject |
| [nixarr](https://github.com/nix-media-server/nixarr) | A NixOS module: the apps as native services, the VPN as a network namespace (VPN-Confinement, from a wg-quick file), and some settings sync (Prowlarr apps, Sonarr/Radarr download clients, Bazarr). No releases; "not 100% stable". | Not piecemeal: its VPN and settings sync assume its own native services. Only as a [full alternative](#alternative-move-to-nixarr), which would replace the containers and gluetun. |

**What none of them covers**: root folders and Prowlarr's indexers (Prowlarr already
pushes its indexers to the \*arr apps, so that part is effectively centralised),
Bazarr, Jellyfin, Audiobookshelf. Those stay in their UIs, backed up by
`streaming-config`.

**A foundation that every tool needs: API keys from sops.** Configarr, Cleanuparr,
checkrr and any exporter all need each \*arr app's API key. The Servarr apps read
`<APP>__<SECTION>__<KEY>` environment variables over `config.xml`
(`SONARR__AUTH__APIKEY`, `RADARR__AUTH__APIKEY`, ...). Pinning each key from sops
through the stack's env file makes the keys known to Nix, so every consumer can be
templated from the same secret. Verify the variable names on each app's current
version first.

### Monitoring (optional)

[Exportarr](https://github.com/onedr0p/exportarr) is a Prometheus exporter for Sonarr,
Radarr, Lidarr, Prowlarr, Bazarr and SABnzbd: queue sizes, missing items, health
checks. Its last release is v2.3.0 (2025-08), so check that it still works against the
current apps before adopting it. It doesn't cover Transmission.

## Plan

Each phase stands alone, can be reverted, and is worth doing even if the later ones
never happen. Phase 2 has two variants, depending on the
[client decision](#transmission-or-qbittorrent).

### Phase 0: checks before anything else

- **Hardlinks actually work.** For media imported from torrents, the library file and
  the torrent file should share an inode (`stat -c '%i %h'` on both). Files with a single
  link under the torrent directory were either never imported or were *copied*:
  `find /mnt/bulk/streaming/torrent -type f -links 1`. If imports copy, Cleanuparr would
  see every torrent as unlinked. Fix the layout before phase 2.
- **The truncated tracks**: the backup comparison and the library scan
  [above](#library-integrity).

### Phase 1: API keys from sops

Pin each \*arr app's API key through env vars, with the current keys moved into
`nix/hosts/apps-01/data/streaming.yaml`, so they don't change. Nothing else changes.

### Phase 2: torrent lifecycle and queue cleanup

**With qBittorrent** ([recommended](#transmission-or-qbittorrent)):

1. Switch the client, as described in the analysis: `qBittorrent.conf`, `WEBUI_PORT`,
   gluetun's up and down commands, and the \*arr download clients. Drain Transmission,
   then remove it and `transmission-peer-port`.
2. **decluttarr** for the queue jobs, with its config rendered by sops.
3. **qbit_manage**, first with `dry_run` on: `tag_nohardlinks` for the \*arr categories,
   orphan cleanup, and a `share_limits` group on `noHL` with `cleanup: true`. Check a
   week of dry-run output, then turn it on. Keep the recycle bin, with
   `empty_after_x_days` at around 7.

**With Transmission**, Cleanuparr:


1. Add the container to the stack. It needs:
   - the \*arr apps and Transmission reachable. Transmission is on the `vpn` service's
     network, as the \*arr apps reach it today;
   - `/mnt/bulk/streaming` mounted **at the same path the clients see** (`/data`), to
     stat the files;
   - its `/config` in `/var/lib/app-data/cleanuparr`, added to the `streaming-config`
     plan;
   - a Traefik route behind Authelia.
2. Turn on the **queue cleaner** (stuck, failed, slow) for Sonarr, Radarr and Lidarr.
3. Turn on **Unlinked** with `UseTag`, for the \*arr categories only, *without* a
   seeding rule. It only adds labels. Check after a week that the labelled torrents are
   exactly those whose media is gone.
4. Add the **seeding rule**: torrents carrying the unlinked label, a short maximum seed
   time, `DeleteSourceFiles` on. Leave Transmission without global seed limits, and leave
   *Remove Completed* **off** in the \*arr apps.

Things to know:

- Torrents added to Transmission by hand fall outside the \*arr categories, so they are
  never touched.
- A season pack stays until its last episode is gone. That depends on how Cleanuparr
  counts files: check in step 3.
- If an \*arr app's recycle bin is set, deleted media keeps its link until the bin is
  emptied, which acts as a built-in grace period.

### Phase 3: checkrr, report-only

Add it with `process: false` for every \*arr app and ntfy notifications.
- Start with `checkpath` on **music** only, then the rest.
- Run it weekly, not daily: the first run reads every file over NFS, and later runs hash
  them again.
- Its DB is state worth keeping: put it in `/var/lib/app-data/checkrr` and back it up.

Once it has caught the known-bad tracks, and only then, consider `process: true` for
Lidarr. Restoring from a backup may still be the better fix (phase 0).

### Phase 4: Configarr

Start with what has the most UI drift: quality profiles and custom formats for Sonarr
and Radarr (TRaSH). Then download clients and notifications. Rendered by
`sops.templates` like `sabnzbd.ini`, and run as a oneshot after `compose-streaming`, or
on its own schedule. Lidarr last: its support is experimental.

### Phase 5 (optional): Exportarr

### Alternative: move to nixarr

A different direction, not a phase. Move the \*arr apps, Jellyfin and Transmission to
native NixOS services through nixarr, with its VPN namespace instead of gluetun. It
would be the most "Nix" result, but it replaces a working VPN setup (ProtonVPN port
forwarding through gluetun, `transmission-peer-port`), drops the linuxserver images, and
depends on a module labelled not fully stable. Not recommended now; revisit if
Configarr stalls.

## Open questions

- **Transmission or qBittorrent**: see the [analysis](#transmission-or-qbittorrent). The
  recommendation is to switch.
- If staying on Transmission: should Cleanuparr's database go to the central Postgres
  (it supports it) instead of SQLite, so the `databases` plan covers it?
- checkrr's full scan over NFS on ~10 TB: how long does it take, and does it compete with
  the nightly backups? Measure it on music first.
- How far should Configarr go? Quality profiles only, or every setting it supports?
