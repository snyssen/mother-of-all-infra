# Streaming stack overhaul — plan

> [!WARNING]
> **Obsolete — kept for history.** This plan is carried out and closed. It records why
> the streaming stack is set up the way it is, as it was decided; the stack itself is
> described in [Streaming](../services/streaming.md). Do not follow it as instructions.

Status: **Closed 2026-12-18.** Tools evaluated 2026-12-10. Decided 2026-12-11: switch
to qBittorrent, with qbit_manage and decluttarr, and no integrity tool. Phase 0 done:
Lidarr no longer hardlinks music, the rest is unchanged. Phase 1 done. Phase 2 done
2026-12-17: qBittorrent live, decluttarr and qbit_manage removing for real after five
days of preview. Phase 3 (Configarr) done 2026-12-12. Phase 4 (Exportarr) dropped
2026-12-18. Grew out of the [data retention plan](../plans/retention.md#torrents), which
handed its torrent policy over to this one.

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
   playback stops partway through. Found in phase 0: Lidarr's tag writing on files
   Transmission was seeding, now stopped. No integrity tool is added (see
   [library integrity](#library-integrity)).

And one goal in its own right:

4. **Declarative configuration**, as for the rest of apps-01: settings in git, secrets
   from sops, nothing that only exists because it was clicked together in a UI.

## Starting state

As it was on 2026-12-10, before the overhaul. For the end state, see
[below](#end-state).

| | Declarative then | Configured in the app's UI |
|---|---|---|
| Download clients | Transmission's `settings.json` and SABnzbd's `sabnzbd.ini`, installed by `streaming-download-clients-config` (secrets from sops); the VPN (gluetun) and Transmission's peer port (`transmission-peer-port` timer) | Nothing |
| \*arr apps (Sonarr 4, Radarr 7, Lidarr 3, Prowlarr 3, Bazarr 1.6) | Image, mounts, `PUID`/`PGID`, Traefik routes | **Everything else**: download clients, indexers, root folders, quality profiles, custom formats, naming, connections, API keys. Stored in each app's `config.xml` and SQLite database, backed up by `streaming-config`. |
| Jellyfin, Audiobookshelf, Pinchflat, Lidatube, Lidify, AudioMuse | Image, mounts, OIDC client on Authelia's side | App settings |
| PeerTube | Mostly (`peertube.nix`) | |

Layout: everything is under `/mnt/bulk/streaming`, mounted as `/data` in the \*arr apps,
Transmission (`/data/torrent`, qBittorrent's after
[phase 2](#phase-2-qbittorrent-and-the-torrent-lifecycle)) and SABnzbd (`/data/usenet`),
following TRaSH Guides. One
mount is what makes hardlinks possible. Whether they actually happen is
[the first thing to check](#phase-0-checks-before-anything-else).

### End state

As of 2026-12-18:

| | Declarative | Configured in the app's UI |
|---|---|---|
| Download clients | qBittorrent's `qBittorrent.conf` and `categories.json`, and SABnzbd's `sabnzbd.ini`, installed by `streaming-download-clients-config` (secrets from sops). gluetun sets qBittorrent's forwarded port (`qbittorrent-port.sh`); the `transmission-peer-port` timer is gone. | Nothing |
| Download cleanup | decluttarr (`decluttarr-config.nix`) for stuck downloads, qbit_manage (`qbit-manage-config.nix`) for torrents whose media has left the library | Nothing |
| Sonarr, Radarr, Lidarr, Prowlarr | API keys from sops (phase 1). Everything else through Configarr (`configarr-config.nix`), including profiles, naming, clients, indexers and notifications. | Lidarr's quality profiles and tag writing |
| Bazarr, Jellyfin, Audiobookshelf, Pinchflat, Lidatube, Lidify, AudioMuse | Image, mounts, OIDC client on Authelia's side | App settings |
| PeerTube | Mostly (`peertube.nix`) | |

Goals 1, 2 and 4 are met for the download side. Goal 3 has its cause found and stopped
(phase 0), with the damaged tracks fixed by hand as they come up.

## Tools evaluated

Read on 2026-12-10 from each project's README and release pages. Cleanuparr was also
checked against its source code, because its docs site could not be fetched.

### Download and torrent cleanup

| Tool | Fit | Verdict |
|---|---|---|
| **[Cleanuparr](https://github.com/Cleanuparr/Cleanuparr)** | Supports **Transmission**, SABnzbd, Sonarr, Radarr, Lidarr. Stuck, failed, slow and metadata-stalled cleanup with a strike system, and a re-search after removal. **Unlinked downloads work with Transmission** (see below). Also scans for orphaned files no torrent claims. v2.11.3 (2026-11-29), active, GPL-3.0. | Not chosen. The only tool covering problems 1 and 2 with Transmission, but its config lives in a UI database. Kept as the [fallback](#fallback-cleanuparr-with-transmission) if the switch is abandoned. |
| [decluttarr](https://github.com/ManiMatter/decluttarr) | Declarative YAML config, secrets from env or file, which is exactly the model wanted. But it supports **qBittorrent and SABnzbd only**: `remove_done_seeding` and `remove_stalled` are qBittorrent-only, and it never checks hardlinks. No releases; installed from a branch. | **Adopt**, for the queue cleanup, with qBittorrent ([switch](#switch-to-qbittorrent)). |
| [prunerr](https://github.com/rpatterson/prunerr) | Transmission, hardlink-aware, but it's a *perma-seed* tool: it keeps everything seeding and deletes only when disk space runs low. That's the opposite of the policy. The GitHub mirror is stale (last release 2023-11); development moved to GitLab, unverified. | Reject |
| [Maintainerr](https://github.com/Maintainerr/Maintainerr) | Library cleanup driven by watch status, with Jellyfin support, and Transmission support since v3.28. | Out of scope: deleting media stays a manual decision. Noted in case that changes. |
| [qbit_manage](https://github.com/StuffAnThings/qbit_manage) | qBittorrent only. Tags torrents with no hardlinks outside the download root (`noHL`). A `share_limits` group with `cleanup: true` removes matching torrents **with their data**, through a recycle bin with its own retention. Also cleans up orphaned files, with retention. YAML config, secrets via `!ENV`, ships with `dry_run` on, runs on a schedule. | **Adopt**, for the torrent policy, with qBittorrent ([switch](#switch-to-qbittorrent)). |

### Switch to qBittorrent

**Decided 2026-12-11: switch.** The torrent client's UI is almost never opened, so the
choice came down to which client makes the rest of this plan simpler. Analysis from
2026-12-10.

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
| \*arr apps | Add qBittorrent as a download client in Sonarr, Radarr and Lidarr with the same categories (`tv`, `movies`, `music`), and disable Transmission. Remove it once its queue is empty. UI work, or Configarr if [phase 3](#phase-3-configarr) comes first. |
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

**Why switch**: with the UI irrelevant, the deciding points are declarative config
(goal 4) and losing the peer-port timer. Two tools instead of one is the price.

#### Fallback: Cleanuparr with Transmission

Only if the switch is abandoned (for example, qBittorrent misbehaves on NFS).
Transmission plus Cleanuparr is still a complete answer to problems 1 and 2.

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
It would be accepted and its `/config` backed up with `streaming-config`; its database
could also go to the central Postgres. Seeding it from Nix through its REST API is
possible but fragile across upgrades.

Setup, if it comes to that: the container with `/mnt/bulk/streaming` mounted at `/data`
(the path the clients see, to stat the files) and a Traefik route behind Authelia; the
queue cleaner first; *Unlinked* with `UseTag` and no seeding rule for a week, to check
the labels; then the seeding rule with `DeleteSourceFiles`.


### Library integrity

| Tool | Fit | Verdict |
|---|---|---|
| **[checkrr](https://github.com/aetaric/checkrr)** | Runs ffprobe, a magic-number check and a MIME-type check, and stores a hash of every good file (bbolt DB) to notice later changes. Has `ffmpeg-quick` and `ffmpeg-full` modes, which look decode-based but are undocumented. On failure, it deletes the file and asks the \*arr app to grab it again. Sonarr and Radarr are documented; Lidarr is accepted as a `service` but the flow isn't described. Each app has `process: false` for report-only. YAML config, ntfy notifications, daily cron. v3.6.1 (2026-02), slow but alive. | **Reject** (decided 2026-12-11, after reading its source). |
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
  Do this **before** the [retention plan](../plans/retention.md#autorestic-snapshots) forgets
  the pre-cutover snapshots.
- **Scan the music library once**: `flac -t` for FLAC, and a full decode
  (`ffmpeg -v error -i <file> -f null -`) for everything else, comparing the duration
  decoded with the one in the header. Decoder errors alone are not enough: a truncated
  MP3 decodes without a single error, and only the missing seconds give it away.

**No integrity tool, decided 2026-12-11.** Phase 0 found the cause of the truncation
(Lidarr's tag writing on files Transmission was seeding) and removed it, and checkrr
would add little on top of what is there:

- Bitrot is btrfs's job: checksums, RAID1 repair, a monthly scrub, and alerts on its
  error counters.
- Its `ffmpeg-full` mode (source read at `323bef3`, 2026-07-11) runs
  `ffmpeg -v error -i <file> -f null -` and calls a file bad on *any* stderr line. It
  never compares durations. On the phase 0 scan it would miss the 241 truncated MP3s
  and flag ~700 MP3s whose only fault is a harmless "invalid new backstep" or "Header
  missing"; with `process: true` it would delete them.
- Its per-file hash flags every change, and Lidarr rewrites tags all the time, so for
  music it would be noise.
- Its Lidarr removal (`connections/lidarr.go`) keeps the *last* album whose artist path
  matches rather than the file's own, so it usually does nothing. When it does find
  the file, it deletes it and rescans, but never sends an album search.

If a check is ever wanted, phase 0's scan script is the one to keep: on a monthly
timer, over files changed since its last run, reporting to Prometheus.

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

**A foundation that every tool needs: API keys from sops.** Configarr, decluttarr
and any exporter all need each \*arr app's API key. The Servarr apps read
`<APP>__<SECTION>__<KEY>` environment variables over `config.xml`
(`SONARR__AUTH__APIKEY`, `RADARR__AUTH__APIKEY`, ...). Pinning each key from sops
through the stack's env file makes the keys known to Nix, so every consumer can be
templated from the same secret. Verify the variable names on each app's current
version first.

### Monitoring (optional)

[Exportarr](https://github.com/onedr0p/exportarr) is a Prometheus exporter for Sonarr,
Radarr, Lidarr, Prowlarr, Bazarr and SABnzbd: queue sizes, missing items, health
checks. Its last release is v2.3.0 (2025-08), so check that it still works against the
current apps before adopting it. It doesn't cover the torrent client.

## Plan

Each phase stands alone, can be reverted, and is worth doing even if the later ones
never happen.

### Phase 0: checks before anything else

- **Hardlinks actually work.** For media imported from torrents, the library file and
  the torrent file should share an inode (`stat -c '%i %h'` on both). Files with a single
  link under the torrent directory were either never imported or were *copied*:
  `find /mnt/bulk/streaming/torrent -type f -links 1`. If imports copy, qbit_manage would
  tag every torrent `noHL` and delete it. Fix the layout before phase 2.

  *Done 2026-12-11: hardlinks work.* `torrent/` and every `media/` folder are one btrfs
  subvolume on hypervisor-01, and Lidarr has `copyUsingHardlinks` on. Of the 31 media
  files under `torrent/`, the 15 of Gorillaz's *The Mountain* share their inode with the
  library. The other 16 are the two torrents whose import failed, both still in Lidarr's
  queue as `importFailed`: Digitalism's *I Love You, Dude* (album already imported
  2026-04-14, so the library has an older, separate copy) and U2's *Days Of Ash EP*
  (match 79.1 % against the 80 % threshold). None was copied. Two findings for phase 2
  below: [failed imports](#phase-2-qbittorrent-and-the-torrent-lifecycle) and
  [Lidarr's tag writing](#phase-2-qbittorrent-and-the-torrent-lifecycle).
- **The truncated tracks**: the backup comparison and the library scan
  [above](#library-integrity).

  *Backup comparison done 2026-12-11: the cutover copy truncated nothing.* Compared
  against the last pre-cutover snapshot (`0b28883c`, 2026-11-09 18:41, the evening before
  the copy) by file size, from `restic ls`, no restore needed:
  - 60,765 files then, 60,795 now;
  - 908 larger and 366 smaller, all of the smaller ones MP3s. None lost more than 6 %
    or about 400 KB: the size of tags and embedded art, which Lidarr rewrites and scrubs
    (`writeAudioTags: sync`, `scrubAudioTags: true`);
  - 2 gone (two `music_vi` themes) and 32 new.

  A track cut short today was already cut short in the backup, so restoring won't fix
  it: re-download it through Lidarr.

  *Library scan done 2026-12-11: about 1,500 damaged files, most of them from one
  likely cause, which is still active.* Every one of the 38,497 audio files under
  `music/` and `music_vi/` was decoded on hypervisor-01 (1 h 25 min). The results are in
  `/root/music-scan.tsv` there: verdict, header duration, decoded duration, error
  count, path.
  - **36,933 ok.**
  - **673 short**: more than 2 s missing, in 113 album folders. Most of them are whole
    albums missing a few seconds per track, cut in the middle of the last frame. One
    example: Aphex Twin's *26 Mixes for Cash*, CD 1 track 1, stops at 450.1 s of 454.7.
    Others include Depeche Mode's *Black Celebration* (22 tracks), Pendulum, Caravan
    Palace and Kygo. Another 88 FLACs are cut by less than 2 s (verdict `errors`), very
    likely the same damage.
  - **83 unreadable**, 73 of them with a September 2023 mtime. They are filled with
    zeros, wholly or mostly: Beck's *One Foot in the Grave* and Tears for Fears'
    *Everybody Loves a Happy Ending*, among others. That was a one-off event on the
    legacy box. Of the 145 files whose mtime is in that month, 135 are damaged.
  - **~700 MP3s with one or two decoder errors** ("invalid new backstep", a single
    "Header missing"): encoder noise at the start or end of the stream, harmless.

  None of this is recent bitrot. Every damaged file has the same size in the oldest
  music snapshot (`60cd6cc2`, 2026-07-31) as at the cutover, apart from tag rewrites.

  **The likely cause of the short tracks: Lidarr's tag writing on hardlinked files
  that Transmission is still seeding.** The evidence:
  - Transmission handled 126 of the 341 grabs in Lidarr's history, but 41 of the 52
    grabs behind albums with short tracks. Of the albums Lidarr downloaded, 17 % have
    short tracks; of the rest, 2 %.
  - Every short FLAC sampled carries an embedded picture. The audio it lost is never
    smaller than its metadata block: from 0.99 to 4.2 times its size.
  - The cut falls at the end of the file, mid-frame, as an `ftruncate` would leave it.

  The mechanism, which fits but has not been reproduced: Lidarr writes tags and art in
  place on the one inode, so the file grows. When Transmission next rechecks or resumes
  the torrent, it finds a file longer than the torrent says and truncates it back to the
  original length. That drops as many bytes of audio from the end as the tags added.
  Repeated retags (76k `trackFileRetagged` events since 2024-04) would explain losses
  larger than the metadata. The torrents involved are gone, so their original sizes
  can't be checked. Short files still turn up with October and November 2026 mtimes, so
  this is still going on (see [Lidarr's tag writing](#phase-2-qbittorrent-and-the-torrent-lifecycle)).

  The cause is stopped: Lidarr copies instead of hardlinking since 2026-12-11
  ([phase 2](#phase-2-qbittorrent-and-the-torrent-lifecycle)), and the only music
  torrent that still shared an inode (Gorillaz's *The Mountain*, all `ok`) was removed.

  Fix: by hand, album by album, as they come up. Not a bulk re-download through Lidarr:
  many albums were bought, digitally or on CD, and imported by hand, so no indexer may
  have them, and 146 of the damaged files aren't tracked by Lidarr at all. The dry run
  for the bulk version (81 Lidarr albums, 698 files) is in
  `/root/music-check/plan-lidarr.tsv` on apps-01, with every damaged file in
  `damaged-mapped.tsv` next to it.

### Phase 1: API keys from sops

Pin each \*arr app's API key through env vars, with the current keys moved into
`nix/hosts/apps-01/data/streaming.yaml`, so they don't change. Nothing else changes.

*Done 2026-12-11*: deployed and checked. Each app's variable, `config.xml` and sops
secret hold the same key, its API answers with it, Prowlarr's three app links test
valid, and Bazarr, Lidify and Lidatube hold the same keys, with no errors. Sonarr, Radarr, Lidarr and Prowlarr get
`<APP>__AUTH__APIKEY` from the stack's env file (`arrApps` in
`compose/streaming/default.nix`). The four pinned images were tested locally first:
the variable's key gets a 200, any other key a 401. The values are the keys from each
app's `config.xml`, copied into `compose-stacks/streaming/<app>/api_key` without being
printed, so nothing that already holds one needs changing. Bazarr is left out: it has
no such variable, and nothing needs its key.

### Phase 2: qBittorrent and the torrent lifecycle

1. **Switch the client**, as described in the [switch section](#switch-to-qbittorrent):
   - the `qbittorrent` container on the `vpn` network, with `WEBUI_PORT` off 8080,
     POSIX disk I/O, and `qBittorrent.conf` installed before each start;
   - gluetun's up and down commands for the forwarded port;
   - qBittorrent as a download client in Sonarr, Radarr and Lidarr, Transmission
     disabled;
   - once Transmission's queue is empty: remove its torrents with their data (check
     private trackers' seed times first), then the container and
     `transmission-peer-port`. (In the end, Transmission was removed outright; see
     below.)

   Watch memory, throughput and the forwarded port for a week before going on.

   *Done 2026-12-12; the week of watching starts now.* Configarr's first real run created
   qBittorrent and deleted Transmission in Sonarr, Radarr and Lidarr. In all three, both
   clients pass the apps' own connection test, and `copyUsingHardlinks` is as declared.
   gluetun hands qBittorrent the forwarded port on `tun0`, and logs it as INFO.

   How it was built:
   - **Client:** qBittorrent 5.3.1 runs as `qbittorrent`, web UI on 8090. Its config is
     in `/var/lib/app-data/qbittorrent/config`, on the local disk rather than NFS.
     `qBittorrent.conf` and `categories.json` (`tv`, `movies`, `music`) come from
     `default.nix`.
   - **Key names:** checked by setting each through the API of a throwaway 5.3.1 and
     reading the file back.
   - **Port:** gluetun's up and down commands run `qbittorrent-port.sh`, replacing the
     `transmission-peer-port` timer.
   - **Transmission removed outright**, not left to drain: its queue was already
     empty, and no torrent comes from a private tracker (seeding is only for being a
     good citizen). Keeping it would also have meant two clients sharing
     `/data/torrent`, where qbit_manage's orphan cleanup would take Transmission's
     files for orphans. Left on disk, for a decision by hand:
     - `/mnt/bulk/torrent` on apps-01, its config, now unused;
     - three folders under `torrent/music` that no client holds any more: Gorillaz's
       *The Mountain* (hardlinked to the library, so safe to delete), Digitalism's *I
       Love You, Dude* (a failed import; the library has its own copy) and U2's *Days
       Of Ash EP* (the failed import still wanted: import it by hand in Lidarr first).
   - **Traefik:** `torrent.<domain>` points at qBittorrent.
   - **Tested locally** with the generated files and the pinned images:
     - settings load as written;
     - no login from localhost or from inside 172.16.0.0/12, a 403 from outside;
     - gluetun's image, in qBittorrent's namespace, sets the port and interface, and
       resets them with the down command.
   - **The \*arr side is Configarr's**, brought forward from phase 3: qBittorrent as
     the download client in Sonarr, Radarr and Lidarr, Transmission deleted there.
2. **decluttarr** for the queue jobs (failed, stalled, missing metadata, slow), with its
   config rendered by sops. Leave its seeding-removal job **off**: qbit_manage owns the
   torrent lifecycle.

   *Ready to deploy in test mode, 2026-12-12*, started without waiting out the week
   after the switch.
   - **Running:** v2.2.0 as the `decluttarr` service, long-running, in the vpn
     namespace, so it reaches everything on localhost. Its config,
     `decluttarr-config.nix`, is rendered by sops, and `decluttarrTestRun` in
     `default.nix` sets `test_run`.
   - **Download clients: qBittorrent only.** SABnzbd would only give it Usenet speeds
     for the slow job, which falls back on the apps' figures, and decluttarr logs a
     failed request's URL. With SABnzbd, that URL holds the API key: its first start,
     before SABnzbd was up, put the key in the journal and in Loki.
   - **Jobs on**, every 10 minutes, 3 strikes (about 30 min):
     - failed downloads, stalled, and missing metadata;
     - failed imports, limited to upgrade rejections, dangerous files and invalid
       video. A Lidarr import below its match threshold often only needs a manual
       import, and removing it would delete the download.
   - **Jobs off:** slow (see the test-mode findings below), done-seeding, `detect_deletions` and orphans (qbit_manage owns the
     torrent's life), and both search jobs (no library-wide re-downloads).
   - **Tested locally** with a throwaway Sonarr and qBittorrent: it connects to
     qBittorrent without a login and starts in test mode.
   - **Its side effect on qBittorrent:** on every real start it turns on the
     `.unwanted` folder, and creates the `Keep` and `Obsolete` tags.
     `Session\UseUnwantedFolder=true` is now in `qBittorrent.conf`, so that setting
     doesn't drift.
   - **Not available in v2.2.0:** `min_days_stalled`, which is on `main`. Until a
     release has it, a stalled torrent goes after 3 strikes, and a restart resets them.
   - **Test mode, 2026-12-12 to 12-17.** Its output is in Loki, which keeps it across
     restarts: `{job="containerlogs", compose_service="decluttarr"} |= "flagged"`. A
     strike line ends with `-> too many` once the download would be removed. It
     would have removed:
     - the two test downloads, as expected;
     - Apocalypse Now (2160p WEB-DL, stalled at 99.9% with no seeders since 12-14):
       rightly;
     - The Bad Guys 2 (2160p, 20 GB) as slow: wrongly. It stayed below 100 KB/s for
       about a day but finished on 12-16, four days after its grab. Small swarms are
       the norm for 4K WEB releases on public trackers, and qBittorrent itself was
       connected, port forwarded and unlimited.

     *Decided 2026-12-17:* `remove_slow` off, the rest live (`decluttarrTestRun =
     false`). A dead download is `remove_stalled`'s.
3. **qbit_manage**, for the torrent's life after import.

   *Ready to deploy without deletes, 2026-12-12.*
   - **Running:** v5.0.0 as the `qbit_manage` service, every 30 minutes, in the vpn
     namespace (qBittorrent lets it in without a login). Its config,
     `qbit-manage-config.nix`, holds no secret. qbit_manage writes its defaults back
     into the file, so `streaming-download-clients-config` installs it into
     `/var/lib/app-data/qbit_manage` before every start, instead of mounting it
     read-only.
   - **No `dry_run`:** it can't show the share limits, since in a dry run the `noHL`
     tags their groups match on are never set. Instead, `qbitManageDeletes` in
     `default.nix` turns off everything that deletes. It still tags and sorts
     torrents into groups, which is the preview.
   - **`tag_nohardlinks`** for `tv`, `movies` and `music`, with `ignore_root_dir`: a
     link elsewhere under `/data/torrent` doesn't count as being in the library.
   - **Share limit groups:**
     - `noHL` gets a 14-day seeding time (in all, not since the tag). With deletes on, the
       torrent and its data then go to the recycle bin. Off, qBittorrent only stops
       seeding it.
     - `default`, everything else, has no limit.
     - qBittorrent's global limits are off.
   - **Recycle bin and orphans:** both live under `/data/torrent` (`.RecycleBin`,
     `.orphaned`) and are emptied after 7 days. Orphans must be an hour old. Pieces
     still downloading (`*.!qB`) and the `.unwanted` folder are skipped. A run moving more
     than 50 files stops.
   - **Tested locally** on a throwaway qBittorrent, with one torrent whose link was
     gone, one hardlinked elsewhere, and an orphan file:
     - deletes off: the first is tagged `noHL` and limited to 14 days, the second gets
       no limit, and the orphan stays;
     - deletes on: the orphan moves to `.orphaned/tv/`.
   - **Checked 2026-12-17**, five days without deletes: `noHL` was only on the one
     music torrent (Lidarr copies), and the movies imported by hardlink had no limit.
     The leftovers listed under step 1 were cleared by hand, so nothing under
     `/data/torrent` was an orphan. *Deletes on* (`qbitManageDeletes = true`).
   - **Season packs, checked 2026-12-18** in qbit_manage v5.0.0's source
     (`CheckHardLinks.nohardlink` in `modules/util.py`): see the answer below.

No global seed ratio or idle limit in qBittorrent, and *Remove Completed* stays **off**
in the \*arr apps.

Things to know:

- Torrents added by hand fall outside the \*arr categories, so they are never touched.
- A season pack whose episodes are deleted one by one: does qbit_manage tag it when
  *some* files lose their link, or only when *all* do? Only the latter fits the policy.
  *Answered 2026-12-18, from v5.0.0's source: only when all do.* For a folder, it checks
  every file at least 10 % the size of the largest, and stops at the first one still
  linked.
- If an \*arr app's recycle bin is set, deleted media keeps its link until the bin is
  emptied. Together with qbit_manage's own bin, that's two grace periods.
- **A failed import looks exactly like deleted media**: no hardlink, so `noHL`. Phase 0
  found two such torrents, one of them (U2's EP) a download still wanted, waiting for a
  manual import. The `noHL` share limit needs a minimum seeding time long enough to
  notice and fix failed imports, and decluttarr's failed-import job must not remove
  these either.
- **Lidarr rewrites the tags of hardlinked files, and so the torrent's data.** Its
  tag writing is `sync` with scrubbing on: it writes tags at import and again whenever
  its metadata changes, in place, on the one inode both the library and the torrent
  point to. Phase 0 saw it at the Gorillaz import (`trackFileRetagged` events between
  15:37:08 and 15:37:28Z, the same seconds as the torrent files' last modification). A
  retagged torrent no longer matches its piece hashes: peers reject what it uploads,
  which private trackers can penalise, and a recheck in qBittorrent would mark it
  incomplete and download the original bytes back over the library's tags. The library
  scan in phase 0 points to worse with Transmission: a torrent truncated back to its
  original size, which cuts the end off the audio. That is most likely where the short
  tracks come from.

  *Decided 2026-12-11: Lidarr keeps writing tags and stops hardlinking.* Lidarr is
  there to keep the existing library tagged rather than to grow it, so its tags matter
  more than seeding what it downloads. To be done now, in Lidarr's UI and before any
  re-download: *Settings → Media Management → Use Hardlinks instead of Copy*: off
  (`copyUsingHardlinks: false`). The setting is per app, so Sonarr and Radarr keep
  their hardlinks. A music torrent then seeds its own untouched copy, briefly: with no
  link, qbit_manage tags it `noHL`, and the `noHL` share limit removes it after its
  minimum seeding time. That minimum is all the seeding music gets, and the copy
  costs the album's size twice only for that long.

### Phase 3: Configarr

*Brought forward and started 2026-12-12, before the rest of phase 2*: every later step
is easier with the \*arr settings in git, starting with the download clients.

- **How it runs:** `configarr` is a profile-only service in the stack's compose file,
  so Renovate updates its image and `compose up` never starts it. A oneshot unit
  (`systemd.services.configarr`) runs it with `docker compose run --rm configarr`:
  - on every (re)start of `compose-streaming`, once the apps answer, and whenever its
    config or mode changes;
  - with `STOP_ON_ERROR`, so a setting that fails to apply fails the unit and the
    deploy.
- **The config:** `configarr-config.nix`, rendered by sops (API keys from phase 1). It
  is Nix data rendered to JSON, which Configarr reads as YAML.
- **Dry run first:** `configarrDryRun` in `default.nix` sets `DRY_RUN`. Each new section
  goes in with it on; we read the diff in the journal, then turn it off.
- **First section:**
  - Download clients in Sonarr, Radarr and Lidarr: qBittorrent (`remove_completed` off,
    since qbit_manage owns the torrent's life) and SABnzbd, as the apps had it.
    `delete_unmanaged` removes the rest, which is Transmission.
  - The download-handling settings, as the apps had them.
  - `copyUsingHardlinks`: on for Sonarr and Radarr, **off for Lidarr** (phase 0).
- **Tested locally on 2026-12-12,** against a throwaway Sonarr 4.0.20 and qBittorrent
  5.3.1 sharing a namespace, as on apps-01, with Configarr 1.41.1:
  - the dry run reports and changes nothing;
  - a real run creates the client, deletes the unlisted one, and sets
    `copyUsingHardlinks`;
  - a second run changes nothing.

  Quality profiles, custom formats and the like are left alone while they aren't
  configured.
- **Not covered by Configarr:** Lidarr's tag writing, which lives in its metadata
  provider settings. It stays on, set in the UI.
- **No periodic run:** see the decision at the end of this phase.

**Everything else, decided 2026-12-12:** as much as Configarr can manage, with the TRaSH
Guides as the reference and a departure only where it's needed. Written and checked
locally the same day, against throwaway Sonarr, Radarr, Lidarr and Prowlarr on the pinned
images, with a throwaway ntfy:
- the dry run shows the plan, the real run applies it, a second run changes nothing.
  One exception, cosmetic: a dry run always lists the quality definitions as changing,
  though a real run finds them up to date;
- Lidarr's own "None" metadata profile can't be declared (Configarr wants a type in each
  list), so it's left as Lidarr has it.

- **Quality profiles, Sonarr and Radarr:** the TRaSH French guide's MULTi profiles.
  - `VO (WEB 2160p)`, from `[French MULTi.VO]`: the original audio is required, whatever
    the language. Everything currently on "Any" moves to it.
  - `VF (WEB 2160p)`, from `[French MULTi.VF]`: French audio required instead, for the
    titles watched dubbed. Assigned by hand.
  - In both, a MULTi release with the original and French tracks is preferred (+500).
  - Every indexer reads MULTi as original plus French, as the guide sets it.
  - Upgrades on, up to a custom format score of 10000.
  - **Departing from TRaSH:** WEB only, 2160p first, with WEB 1080p as the fallback. The
    guide's profiles also take Bluray encodes (20 to 40 GB a movie). Upgrading the whole
    library to those would take 8 to 15 TB, and 6.1 TB is free. Its Radarr profile also
    has no 1080p fallback other than remuxes.
  - Every other profile and custom format is deleted.
- **TRaSH naming** for Jellyfin: TVDB/TMDB ids in new folders, and the guide's file
  names. Only new folders and newly imported files take it; renaming what's there is a
  button in each app. Sonarr's season folders keep `Season {season}`, so that an
  existing season isn't split into two folders.
- **Media management:** as it was, except "Propers and Repacks" set to *Do not prefer*
  in Sonarr and Radarr, as TRaSH asks when custom formats rank repacks. Lidarr keeps
  *Prefer and upgrade*.
- **Notifications:** ntfy (`http://ntfy`, the `streaming` topic and token) in all four
  apps, with the events the Email ones had. The Email notifications, still on the old
  SMTP relay, are deleted.
- **Prowlarr:** its indexers, applications and sync profile, with nothing else allowed.
  NZBFinder's API key is new in sops (`prowlarr/nzbfinder_api_key`).
- **Declared as they are:** root folders, delay profiles, indexer settings, metadata files
  (all off), UI settings, backup policy, Lidarr's naming, metadata profiles and root
  folder.
- **Left in the UIs:**
  - Lidarr's quality profiles: there's no TRaSH guide for music, and with upgrades on
    Lidarr would also go after albums imported by hand;
  - Lidarr's tag writing;
  - Bazarr.

**Rollout** (steps 1 to 3 done 2026-12-12: every series and movie followed its profile,
the five unused defaults were deleted, and ntfy replaced Email in all four apps):
1. Add NZBFinder's API key to sops, then deploy with `configarrDryRun = true`, and read
   the dry run's diff in the journal.
2. Before the real run, rename "Any" to `VO (WEB 2160p)` in Sonarr and Radarr, and "Any -
   FR" to `VF (WEB 2160p)` in Radarr. Configarr matches profiles by name: renamed, the
   existing profiles become the new ones in place, and their series and movies follow.
   Otherwise the new profiles are created empty, and the old ones can't be deleted
   while in use.
3. Set `configarrDryRun = false`. Upgrades then start, as each title comes up in an RSS
   sync or a search.

*Decided 2026-12-12:*
- **No periodic run.** Configarr reruns whenever its config changes or the streaming
  stack restarts, which most deploys touching the stack do. A change made in a UI lasts
  until then.
- **No library-wide upgrade searches.** Upgrades come only as releases turn up in RSS
  syncs or in searches made by hand, so the existing library moves to 4K slowly, if at
  all.

### Phase 4 (optional): Exportarr

*Dropped 2026-12-18.* decluttarr clears the stuck queues, and the apps send their
health issues to ntfy (phase 3), which leaves little for queue and health metrics to
add. Its last release (v2.3.0, 2025-08) was also a risk. See
[monitoring](#monitoring-optional) if it's ever wanted.

### Alternative: move to nixarr

A different direction, not a phase. Move the \*arr apps, Jellyfin and the torrent client
to native NixOS services through nixarr, with its VPN namespace instead of gluetun. It
would be the most "Nix" result, but it replaces a working VPN setup (ProtonVPN port
forwarding through gluetun), drops the linuxserver images, and
depends on a module labelled not fully stable. Not recommended now; revisit if
Configarr stalls.

## Open questions

- ~~qBittorrent's exact `qBittorrent.conf` key names (auth bypass, whitelist, disk I/O
  type) on the current version, and whether POSIX disk I/O is enough on NFS or the
  `libtorrentv1` tag is needed.~~ Answered: the key names were checked against 5.3.1
  (phase 2), and POSIX is enough. Through 2026-12-17, about 85 GB down and 32 GB up on
  the NFSv4 mount, with no disk error in qBittorrent's log.
