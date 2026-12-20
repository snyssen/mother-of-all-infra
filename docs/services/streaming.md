# Streaming: downloads and the \*arr apps

How the `streaming` stack (`nix/hosts/apps-01/compose/streaming/`) finds, downloads and
cleans up media. Sonarr, Radarr, Lidarr and Prowlarr are configured from the repo by
Configarr. qBittorrent and SABnzbd download through gluetun (ProtonVPN). decluttarr
clears stuck downloads, and qbit_manage removes torrents once their media has left the
library. The other apps of the stack (Jellyfin, Audiobookshelf, Bazarr, Pinchflat and the
rest) are still configured in their own UIs.

The design and its decisions are recorded in the
[streaming stack overhaul](../archive/streaming-overhaul.md) (archived).

## Where things live

All paths are relative to `nix/hosts/apps-01/compose/streaming/`.

| What | File |
| --- | --- |
| Containers, images, mounts | `docker-compose.yaml` |
| Secrets, generated configs, systemd units, the switches below | `default.nix` |
| Settings of Sonarr, Radarr, Lidarr and Prowlarr | `configarr-config.nix` |
| qBittorrent's `qBittorrent.conf` and `categories.json` | `default.nix` |
| qBittorrent's forwarded port, set by gluetun | `qbittorrent-port.sh` |
| SABnzbd's `sabnzbd.ini` | `sabnzbd-config.nix` |
| Stuck-download cleanup | `decluttarr-config.nix` |
| Torrent removal after import | `qbit-manage-config.nix` |

API keys and the other secrets come from sops (`nix/hosts/apps-01/data/streaming.yaml`).
Each \*arr app's API key is pinned through its `<APP>__AUTH__APIKEY` variable, so every
consumer is templated from the same secret.

Media is under `/mnt/bulk/streaming`, mounted as `/data` in every container that needs
it: downloads in `/data/torrent` and `/data/usenet`, the library in `/data/media`. One
mount is what lets Sonarr and Radarr import by hardlink.

### Switches in `default.nix`

| Switch | Effect when `true` | Normal value |
| --- | --- | --- |
| `configarrDryRun` | Configarr only logs what it would change. | `false` |
| `decluttarrTestRun` | decluttarr only logs what it would remove. | `false` |
| `qbitManageDeletes` | qbit_manage removes torrents past their limit and moves orphans. Off, it only tags them and sorts them into groups. | `true` |

Turn on the dry run or test mode, or turn deletes off, while trying a change to the
matching config. Then read the result in the journal or in Loki (see [Logs](#logs)).

## Configarr: the \*arr settings

Configarr writes everything in `configarr-config.nix` into the apps through their APIs,
including quality profiles, custom formats, naming, root folders, download clients,
notifications and Prowlarr's indexers. Its `delete_unmanaged` options remove anything not
in the file.

- **When it runs:** the `configarr` unit (a oneshot running
  `docker compose run --rm configarr`) runs whenever `compose-streaming` (re)starts and
  whenever its config or mode changes. It has no timer.
- **Changes made in an app's UI** last only until the next run, which reverts them. Make
  lasting changes in the file.
- **A failed setting** stops the run (`STOP_ON_ERROR`), which fails the unit and the
  deploy.
- **Profiles are matched by name.** A profile renamed in the UI is no longer the
  declared one: the next run creates the declared profile again, empty, and fails to
  delete the renamed one while titles still use it.
- **Left in the UIs:** Lidarr's quality profiles, its tag writing (metadata provider
  settings), and all of Bazarr.

### Quality and language

Sonarr and Radarr have two profiles, from the TRaSH Guides' French MULTi profiles:

- **`VO (WEB 2160p)`**, the default: requires the original audio, whatever its language.
- **`VF (WEB 2160p)`**: requires French audio, for the titles the family watches dubbed.
  Set it by hand on those titles.

In both:
- A MULTi release, with the original and French audio, scores +500 and is preferred.
- Only WEB releases are allowed: 2160p first, with 1080p as the fallback.
- Subtitles are Bazarr's.

**Upgrades** happen in two ways:
- **RSS sync:** every 15 minutes in Sonarr and Lidarr and every 30 in Radarr, the apps
  read each indexer's list of new uploads. Any release for a monitored title that beats
  the file on disk is grabbed.
- **A search started by hand:** nothing searches across the whole library. Ways to search:
  - a movie's or series' page: *Search* to grab automatically, *Interactive Search* to
    pick from the scored list;
  - *Wanted → Cutoff Unmet*, for several titles at once.

  For a title wanted in French, set it to `VF (WEB 2160p)` (*Edit*) before searching.

Only monitored titles are searched. An upgrade deletes the old file, and the apps'
recycle bins are off.

## The torrent lifecycle

The policy, from the [data retention plan](../archive/retention.md#torrents): **seed while
the media is in the library, remove the torrent with its data once it isn't.**

- **qBittorrent** has no seed ratio or idle limit, and *Remove Completed* is off in the
  apps.
- **Categories:** each app downloads into its own (`tv`, `movies`, `music`), under
  `/data/torrent/<category>`. A torrent added by hand outside them is never touched.
- **qbit_manage** runs every 30 minutes:
  - **Tagging:** it tags a torrent `noHL` when none of its files is hardlinked outside
    `/data/torrent`. That means its media was deleted, replaced by an upgrade, or never
    imported.
  - **Season packs:** a pack is tagged only once none of its episodes is left in the
    library. It checks every file at least 10% the size of the largest, and stops at the
    first one still linked.
  - **The limit:** a `noHL` torrent is removed after 14 days of seeding in all, counted
    from completion, not from when it was tagged. Its data goes to
    `/data/torrent/.RecycleBin`, which is emptied after 7 days.
  - **Every other torrent** seeds without limit.
  - **Orphans:** files under `/data/torrent` that no torrent holds, if older than an
    hour, go to `/data/torrent/.orphaned`, which is emptied after 7 days. A run that
    would move more than 50 files stops instead.
- **A failed import looks like deleted media:** with no hardlink, it is tagged `noHL`
  too. The 14 days are the time to notice it and import it by hand (*Activity → Queue*,
  or *Wanted*) before the torrent and its files go.
- **Music is copied, not hardlinked.** Lidarr rewrites tags in place. On a shared inode
  that would corrupt the torrent, and the old Transmission setup truncated tracks that
  way. So every music torrent is `noHL` from the start and seeds for 14 days.

## decluttarr: stuck downloads

decluttarr checks the Sonarr, Radarr and Lidarr queues every 10 minutes:

- **What it removes:** downloads that failed, stalled, or never got metadata.
- **Imports:** it removes a failed import only when the app refused it as not an
  upgrade, as a dangerous file, or as an invalid video file. Other failed imports, such
  as a Lidarr album below its match threshold, are left for a manual import.
- **When:** a download is removed at the run after its third strike, so after 30 to 40
  minutes.
- **What follows:** the app blocklists the release and searches again.
- **Restarts:** strikes are kept in memory, so a restart starts them over.
- **Slow downloads are left alone** (`remove_slow` off). Large 4K releases on public
  trackers are often slow but still finish. A dead one stalls, and that job removes it.
- **Torrents it never removes after import:** that's qbit_manage's job (above).

## Port forwarding

gluetun gets a forwarded port from ProtonVPN and runs `qbittorrent-port.sh` to set it,
with the `tun0` interface, in qBittorrent. The same script resets it when the tunnel goes
down. qBittorrent's web UI (`torrent.`) needs no login of its own, behind Authelia.

## Logs

Every container logs to Loki, labelled `{job="containerlogs", compose_service="<service>"}`:

| Question | LogQL |
| --- | --- |
| What decluttarr is striking or removing | `{job="containerlogs", compose_service="decluttarr"} \|~ "flagged\|triggered removal"` |
| What qbit_manage tagged or removed | `{job="containerlogs", compose_service="qbit_manage"}` |
| What Configarr changed | `{job="containerlogs", compose_service="configarr"}`, or `journalctl -u configarr` on apps-01 |
