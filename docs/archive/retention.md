# Data retention — plan

> [!WARNING]
> **Obsolete — kept for history.** This plan is carried out and closed. It records why
> each store has the retention it has, as it was decided; the code is authoritative for
> the current values. Do not follow it as instructions.

Status: **Closed 2026-12-20.** Inventory done 2026-12-10. Steps 1–3 and 5–7 done
2026-12-11, step 4 done 2026-12-17 as part of the
[streaming stack overhaul](streaming-overhaul.md). Step 8 can't run before 2027-05-23
and moved to [Backups](../operations/backups.md#forgetting-old-snapshots-by-hand).
Step 9 and the open questions were left as they are (see
[Not done, on purpose](#not-done-on-purpose)).

## Goal

Give every data store that grows on its own a deliberate retention policy, before
`/mnt/bulk` fills up. That means a store that adds data without anyone acting, such as
logs, metrics, recordings, caches and backups. Storage measured 2026-12-10 from
Prometheus:

| Filesystem | Used |
|---|---|
| `/mnt/bulk` (hypervisor-01 btrfs, NFS to apps-01) | 13.4 TB, **67%** |
| `/mnt/vmstore` (hypervisor-01) | 58% |
| backup server `disk1` / `disk2` | 44% / **71%** |
| ingress `/` (small VPS disk) | 48% |
| apps-01 `/` | 35% |

### The rule

| Category | Retention | Why |
|---|---|---|
| Media (movies, TV, music, audiobooks, podcasts, books, PeerTube) | **None.** Deleted by hand. | Whether something has been watched is a human decision. |
| Documents (Paperless, Nextcloud, Immich photos) and other user data | **None.** Kept forever. | Irreplaceable. |
| Monitoring and observability | **Yes** | Logs and metrics lose their value with age. |
| Recordings (Frigate) | **Yes** | An event matters for days. Anything worth keeping is downloaded and filed as a document. |
| Caches (Nix binary cache, federated media) | **Yes** | They can be rebuilt by definition. |
| Backups | **Yes**, long but not forever | Data that is kept forever is in every recent snapshot anyway. Everything else is obsolete after a while. |

## Inventory

Status per store, against the code as of 2026-12-10. **Action** links to the matching
section below.

### Already has a policy

| Store | Where | Policy | Defined in | Action |
|---|---|---|---|---|
| Prometheus TSDB | apps-01 `/var/lib/app-data/monitoring/prometheus` | 1 year, by time only. 7.8 GB for its first ~30 days; about 100–120 GB once a full year is kept. | `compose/monitoring/docker-compose.yaml` (since step 7: `prometheus-config.nix`) | [Add a size cap](#prometheus-size-cap) |
| Frigate recordings | `/mnt/bulk` (Frigate media) | Motion 3 d, detections 14 d, alerts 30 d, snapshots 30 d. Also deletes the oldest footage when the pool is nearly full. | `compose/frigate/frigate-config.nix` | None |
| Backrest, on-site and B2 | both restic repos | 14 daily, 4 weekly, 6 monthly, 1 yearly. Prune weekly on-site, monthly on B2. | `nix/hosts/apps-01/backrest.nix` | [Drop the yearly snapshot](#backups-drop-the-yearly-snapshot) |
| B2 hidden files | bucket `snyssen-be-autorestic` | Deleted 30 days after hiding. The key cannot delete, so this is the only real deletion. | Bucket lifecycle rule, set by hand at creation (see `docs/operations/backups.md`, appendix) | [Bring under Terraform](#b2-bucket-under-terraform) |
| blackfog restic | on-site REST server, `/blackfog/` | 48 hourly, 7 daily, 4 weekly | `nix/hosts/blackfog/backup.nix` | None |
| Postgres dumps (central, Immich, Dawarich) | `/mnt/bulk/backups/{postgres,immich,dawarich}` | 7 days. Older states live in restic. | each stack's `docker-compose.yaml` | None |
| Paperless export | `/mnt/bulk/paperless/export` | Mirrors the library (`--delete`) | `compose/paperless/default.nix` | None |
| Sharkey remote media | `/mnt/bulk/sharkey/files` | Cleared monthly | `compose/sharkey/default.nix` | None |
| ntfy cache | ntfy container | 48 h | `compose/ntfy/docker-compose.yaml` | None |
| CrowdSec LAPI | CrowdSec database | Latest 5,000 alerts, 7 d (image default) | `compose/crowdsec/crowdsec/config.yaml.local` | None. Long-term history lives in Loki ([keep it 365 d](#loki-logs)). |
| CrowdSec web UI statistics | `/var/lib/app-data/crowdsec-web-ui` | 365 d | `compose/crowdsec/crowdsec-web-ui-configuration.nix` | None |
| Nix store, every host | `/nix/store` | `nh clean --keep-since 4d --keep 3` | `nix/modules/nixos/nh.nix` | None |
| journald, every NixOS host | `/var/log/journal` | systemd default: by size, not age (10% of the filesystem, at most 4 GiB) | none (default) | None. Also covers apps-01's container logs (journald log driver). |
| Backup server Docker logs | backup server | 3 files × 100 MB | `ansible/hosts/host_vars/backup.snyssen.be/vars.yml` | None |

### Needs a policy, none today

| Store | Where | Today | Action |
|---|---|---|---|
| **Loki** | apps-01 `/var/lib/app-data/monitoring/loki` | Kept forever: no compactor, no `retention_period` | [Loki logs](#loki-logs) |
| **Nix binary cache** (Garage bucket `cache`) | apps-01 `/var/lib/app-data/garage` | Kept forever. argunix pushes every CI build. | [Binary cache](#binary-cache-garage) |
| **Synapse remote media** | `/mnt/bulk/matrix/synapse/media_store` | Kept forever. Also backed up, off-site included. | [Synapse remote media](#synapse-remote-media) |
| **Traefik log files on ingress** | ingress `/var/log/traefik/{access,traefik}.log` | Nothing rotates them | [Ingress Traefik logs](#ingress-traefik-logs) |
| **Pre-cutover autorestic snapshots** | both restic repos | Never forgotten: plan retention can't reach them | [Autorestic snapshots](#autorestic-snapshots) |
| **Seeding torrents** | `/mnt/bulk/streaming/torrent` | Seeded with no limit, as far as the repo shows | [Torrents](#torrents) |

### Left to app defaults, not in the repo

These may be fine as they are. Either confirm each one and write it down, or set it in
code.

| Store | Default | Note |
|---|---|---|
| Nextcloud trash and versions | `auto`: kept at least 30 days, deleted when space runs low | The only automatic deletion among documents. It can be pinned with `trashbin_retention_obligation` and `versions_retention_obligation`. |
| Paperless trash | 30 days (`PAPERLESS_EMPTY_TRASH_DELAY`) | |
| Immich trash | 30 days (set in the admin UI) | |
| Technitium query logs (Query Logs (Sqlite) app) and Technitium log files | App and server settings. The `technitium_dns_setup` role sets neither. | Check `maxLogDays` in the app's config and "delete log files after" in the logging settings. |
| Home Assistant recorder | 10 days (`purge_keep_days`) | Not in `homeassistant/home/config`. HAOS's own automatic backups are a UI setting too. |
| \*arr apps' own backups | About 4 weeks | Inside `/config`, already in restic. |
| UniFi autobackups | Controller setting | Backed up by the `unifi` plan. |
| Grafana | Dashboard versions and annotations, app defaults | Small |

### Unbounded but small: leave as is

| Store | Today |
|---|---|
| Speedtest Tracker results | `PRUNE_RESULTS_OLDER_THAN=0`: never pruned |
| SABnzbd history | `history_retention = 0`: kept forever |
| Umami analytics | No retention feature. Grows slowly in Postgres. |
| Dawarich location points | User data, treated like documents |
| Syncthing | No file versioning, so nothing piles up |
| Alertmanager, Gatus | Built-in caps |

### Not covered here

- **`/mnt/vmstore` on hypervisor-01** (58%): beyond the VM disks, check for old images
  left by `just hypervisor-build-vm-images`.
- **Per-store sizes.** Prometheus only reports whole filesystems. Before choosing the
  numbers below, run `du -sh` on apps-01 over the Loki, Garage and Synapse
  `media_store/remote_*` directories.

---

## Monitoring

### Loki logs

Loki deletes nothing unless its **compactor** runs with retention enabled. Chunks are
already compressed when they are written, so "compress, then delete" comes down to
choosing the age at which logs are deleted. Proposed: **90 days** for everything, and
**365 days** for `job="crowdsec-alerts"`. That stream is what the CrowdSec dashboard
reads its alert history from, and it should match the web UI's 365-day statistics.

In `compose/monitoring/loki-config.yaml`:

```yaml
compactor:
  working_directory: /loki/compactor
  retention_enabled: true
  retention_delete_delay: 2h
  delete_request_store: filesystem

limits_config:
  retention_period: 90d
  retention_stream:
    - selector: '{job="crowdsec-alerts"}'
      priority: 1
      period: 365d
```

Notes:

- Only the TSDB index (schema v13, from 2024-04-10) is cleaned by retention. Chunks from
  the old `boltdb-shipper`/v11 period stay until they are deleted by hand. Once retention
  has run, check `/loki/chunks` for anything older than the cutoff, and drop the v11
  entry from `schema_config` when nothing is left in it.
- `/loki/compactor` sits inside the existing bind mount, so it needs no new tmpfiles
  rule.

### Prometheus size cap

Keep a retention time of `1y`. A year is enough history, and it fits on disk.

Measured 2026-12-10: the oldest sample is ~30 days old (the stack started collecting
during the migration), and the TSDB has grown by 1.6–2.3 GB a week, rising slightly as
scrape jobs were added. That projects to **roughly 100–120 GB for a full year**.

Add a retention size of `200GB` as a safety net, not as the retention policy.
It stays out of the way at the expected size. If a cardinality explosion fills the TSDB,
Prometheus deletes the oldest blocks first, instead of the disk filling up. Check the
growth again once the year is full, and raise the cap if it gets close.

Both go in the config file's `storage.tsdb.retention` block (`prometheus-config.nix`),
not in flags: Prometheus 3 deprecated `--storage.tsdb.retention.time` and `.size`, so
the existing time flag moved there too.

Downsampling was considered and rejected. Prometheus can't do it on its own, and every
option (Thanos, a second Prometheus fed by recording rules) adds moving parts to save
space that isn't needed.

### Ingress Traefik logs

Yes, they can go to journald easily. The traefik module (`nix/modules/nixos/traefik.nix`)
gives both logs a `filePath`. Without one, Traefik writes to stdout, systemd sends that
to the journal, and journald's size cap becomes the retention. ingress already ships its
journal to Loki (`grafana-alloy.journald.enable`), so the logs keep reaching Loki, as
`unit="traefik.service"` instead of `job="varlogs"`. ingress is the only host that
imports the module.

Change, in the module's `staticConfigOptions`:

```nix
accesslog.format = "json";   # was: filePath = "/var/log/traefik/access.log"
log = {
  level = "INFO";
  format = "json";           # filePath removed
};
```

Then remove `LogsDirectory`/`LogsDirectoryMode`/`UMask` and delete the old files under
`/var/log/traefik`.

Measured on 2026-12-11 from Loki, over 7 days: the access log is 154 MB (about 22 MB a
day, in Traefik's common log format), Traefik's own log 39 KB, and everything ingress
already sends to the journal about 4 MB. JSON lines and journal overhead make that a
few times larger in the journal, against a default cap of about 2.6 GB: still more than
a week on the host, with Loki's 90 days behind it.

Also set: `LogRateLimitIntervalSec=0` on `traefik.service`. journald's default limit
(10,000 lines per 30 s per service) would drop access log lines during a scanner burst.

Things to know:

- **Both logs end up in one stream.** Access log lines have `RequestHost`, `RouterName`
  and so on, while Traefik's own log has `level`/`msg`. JSON keeps them apart in LogQL,
  for example `{unit="traefik.service"} | json | RouterName != ""`.
- **The access log is the chattiest thing on ingress.** It now shares journald's cap
  (10% of a ~26 GB disk) with everything else, so other logs on the host age out sooner.
  If that turns out to matter, set `SystemMaxUse=` explicitly, or give Traefik its own
  journal namespace (`LogNamespace=traefik`). A separate namespace needs its own Alloy
  `journal` source, so try the plain version first.
- **Update the docs** that point at the files: `docs/plans/crowdsec-appsec.md` mentions
  `/var/log/traefik/access.log` and `traefik.log`, and the `{host="ingress"}` LogQL
  examples there.
- **CrowdSec never read these files**, despite the AppSec work: its Traefik acquisition
  is apps-01's container. With the access log now JSON in the journal,
  `crowdsec/acquis.d/traefik-ingress.yaml` adds it, restricted to the requests ingress
  answered itself (no `OriginStatus`), since apps-01 already logs everything ingress
  forwards. That is about 69k requests a week, mostly 404s from scanners on hosts with
  no router and AppSec's 403s.

The fallback is a `services.logrotate.settings.traefik` entry: daily, `rotate 14`,
`compress`, `copytruncate`. Traefik doesn't reopen its files on a signal unless sent
`USR1`, so use a `postrotate` that sends one, or `copytruncate`.

---

## Recordings

Frigate is done: footage around alerts is kept 30 days, detections 14 days, motion
3 days, snapshots 30 days, and the oldest footage goes first when the disk is nearly
full. Nothing to change. Frigate's media isn't backed up, which is intended: an event
worth keeping is downloaded and filed as a document.

---

## Caches

### Binary cache (Garage)

The `cache` bucket only grows. Every CI run (argunix) and every
`just nix-build-cache*` pushes to it, and nothing removes old paths.

Garage (v2.6 here) supports S3 bucket lifecycle rules for expiring objects by age, and
for aborting incomplete multipart uploads. Chosen: **expire objects 90 days after
upload** (`cacheDays`; lower it if the cache's storage becomes an issue), and abort incomplete multipart uploads after 1 day.

Set it the same way as the existing `garage-website` unit: an idempotent oneshot after
`compose-garage.service`. Lifecycle configuration is only reachable through the S3 API,
not the `garage` CLI, so the oneshot calls `aws s3api put-bucket-lifecycle-configuration`
(or `mc ilm`) with the admin key:

```json
{"Rules": [
  {"ID": "expire", "Status": "Enabled", "Filter": {"Prefix": ""},
   "Expiration": {"Days": 30}},
  {"ID": "abort-mpu", "Status": "Enabled", "Filter": {"Prefix": ""},
   "AbortIncompleteMultipartUpload": {"DaysAfterInitiation": 1}}
]}
```

Know before choosing the number:

- **Expiry counts from upload, not from last use.** A path that every build still uses,
  such as a toolchain that hasn't changed, expires too. The next `nix copy` re-uploads it,
  because the `.narinfo` it checks for is gone. With CI building every host from `main`,
  anything still in use is back within a day.
- **A short window with a broken entry.** The `.nar` is uploaded just before its
  `.narinfo`, so both expire in the same daily lifecycle run. If a client reads in
  between, Nix fails to substitute that one path and builds it instead. That's harmless.
- **A proper LRU cleanup is out of reach.** Collecting garbage by what is still
  referenced would need something like `attic` or `harmonia` in place of a plain S3
  bucket. Not worth it for a cache.

### Synapse remote media

Synapse keeps a copy of every image and file seen from other servers, under
`media_store/remote_content` and `remote_thumbnail`, forever. That's the problem Sharkey
had, but worse: the `matrix` plan backs up the whole `media_store`, off-site included,
so this cache is paid for on B2.

In `compose/matrix/config/homeserver.yaml`:

```yaml
media_retention:
  remote_media_lifetime: 90d
```

**Do not set `local_media_lifetime`.** The bridges (WhatsApp, Signal, Discord, Meta)
upload every bridged image as *local* media, so a local lifetime would delete chat
history.

Also optional: exclude `remote_content`/`remote_thumbnail` from the `matrix` plan, since
Synapse fetches them again from the origin server on demand.

### Synapse: bridged media

Measured on apps-01 on 2026-12-11. History starts 2025-10-26.

| | Size | Older than 6 months |
|---|---|---|
| `local_content` / `local_thumbnails` on disk | 11 GB / 3.4 GB | |
| `remote_content` / `remote_thumbnail` on disk | 1.5 GB / 0.6 GB | |
| Local media from Discord ghosts (`@discord_*`) | 4.6 GB, 15,733 files | 3.9 GB |
| Signal ghosts | 3.9 GB | 1.8 GB |
| Own uploads (`@snyssen`) | 1.6 GB | 0.9 GB |
| WhatsApp, Meta, bridge bots, maubot | 0.25 GB together | |
| Database `matrix` | 4.6 GB, of which `state_groups_state` 3.1 GB, `event_json` 0.5 GB | |

Discord is the largest source of local media, and most of it is from the first months:
only about 0.7 GB arrived in the last 6. Those bridged channels are public chatter, not
personal history, so **Discord media gets a 6-month lifetime. The other bridges and own
uploads keep theirs forever.**

Synapse can't do this by itself: `local_media_lifetime` is server-wide (see above). The
options considered:

- **A scheduled cleanup (chosen).** A weekly timer selects the local media uploaded by
  `@discord_*` users with `created_ts` older than 6 months, and deletes each through the
  admin API (`DELETE /_synapse/admin/v1/media/<server>/<media_id>`), which removes the
  files, the thumbnails and the database rows together. First run frees about 3.9 GB
  plus thumbnails; after that it keeps Discord at roughly 6 months of media. Old Discord
  messages then show a broken image instead of the attachment.
- **The bridge's `direct_media`**, which stops copying new Discord media into Synapse.
  It needs a public federation endpoint for the bridge, and at about 0.7 GB per
  6 months it would save little once the cleanup runs. Rejected.
- **Message retention** for the Discord rooms. The messages themselves are small
  (`event_json` is 0.5 GB for every room), and purging events doesn't delete their media.
  Rejected.

Implementation: `compose/matrix/bridge-media-cleanup.nix`, a weekly timer
(Mondays 04:30) reporting to Gatus as `jobs / matrix bridge media cleanup`. Each bridge
has its own entry (`lifetimeDays`, `dryRun`); only Discord is in it. Dry run on
2026-12-11: 13,107 files, 3,846 MB.

- **Token**: a MAS compatibility token with Synapse admin rights, in sops as
  `compose-stacks/matrix/synapse/media_cleanup_token`. Checked in MAS 1.31's source: it
  is issued without an expiry, and nothing in `mas-config.yaml` expires idle sessions.
  It shows as the device `MEDIA_CLEANUP` on the account; signing it out revokes it.
  Synapse's MAS shared secret is no substitute: Synapse only accepts it on MAS's own
  endpoints.
- **Selection**, read from Postgres: local media uploaded by the bridge's ghost users
  (`@discord_*`), created more than `lifetimeDays` ago, not quarantined or protected, and not used as an avatar anywhere
  (the same four checks as Synapse's own `keep_profiles`), so ghosts keep their
  profile pictures.
- **Deletion** through the admin API, from inside the Synapse container to
  `localhost:8008`, so the first run's thousands of calls skip Traefik and CrowdSec.
- **`dryRun = true`** to start, per bridge: a run logs the count and size and deletes
  nothing.

**Other bridges, and our own media.** Adding a bridge is one entry, for example Signal
at 2 years. The limit is the selection: it covers only the other side of a chat.
- What we send from a bridged app arrives through double puppeting as our own user,
  mixed with what we upload from Element.
- Signal, WhatsApp and Meta rooms are encrypted (the bridges' `encryption.default`),
  so the server can't tell which room a file belongs to either.

A bridge's cleanup therefore removes the other side's media and keeps ours.

The only server-side lever on our own media is Synapse's `local_media_lifetime`. It is
all or nothing: it covers *every* local file, bridged or not, by **last access**, not
upload date, and keeps avatars. Used at all, it would have to be a long ceiling for
everything (say 2 years without being opened), with the per-bridge entries for
anything that should go sooner. Viewing an old image resets its clock. Undecided.

Not retention, but noted: `state_groups_state` is two thirds of the database. That's
Synapse's known state bloat, which the state compressor
([synapse_auto_compressor](https://github.com/matrix-org/rust-synapse-compress-state))
addresses. A separate change, if the database size starts to matter.

---

## Backups

### Backups: drop the yearly snapshot

In `nix/hosts/apps-01/backrest.nix`, remove `yearly = 1` from
`retention.policyTimeBucketed`. That leaves **14 daily, 4 weekly, 6 monthly: about
6 months of history.** The same object is used by the on-site and the `-offsite` plans,
so both change together.

Effects:

- On the next run, each plan forgets its yearly snapshot when that snapshot isn't also
  one of the 6 monthly ones. Space comes back at the next prune: Sunday on-site, the 15th
  on B2, and then 30 more days on B2.
- **Deleted media now leaves the backups after about 6 months instead of up to a year.**
  This is where most of the on-site space is: movies and TV, ~10 TB.
- `docs/operations/backups.md` states the depth in two places ("daily 14 / weekly 4 /
  monthly 6 / yearly 1"). Update both. The comment at the top of `backrest.nix` also
  calls the depth a match for autorestic's. That's no longer true, so reword it.

### Autorestic snapshots

Plan retention never touches the pre-cutover snapshots (`ar:location:*`, host
`snyssen.be`). They need `backrest-forget` / `backrest-forget-offsite`. Use the same
6-month cutoff as above, in two steps:

1. **Now**: forget everything older than 6 months, on both sides. With the cutoff on
   2026-06-10, this only reaches autorestic snapshots, because Backrest's start at
   2026-11-23. Narrow it with `--host snyssen.be` anyway, so it doesn't depend on that:

   ```sh
   backrest-forget          --before "6 months ago" --host snyssen.be --dry-run
   backrest-forget          --before "6 months ago" --host snyssen.be
   backrest-forget-offsite  --before "6 months ago" --host snyssen.be --dry-run
   backrest-forget-offsite  --before "6 months ago" --host snyssen.be
   ```

2. **From 2027-05-23**, when Backrest's own history spans 6 months: forget every
   remaining autorestic snapshot with `--before 2026-11-24 --host snyssen.be`. Backrest's
   monthly snapshots then cover the same period.

   To cut the B2 bill sooner, step 2 can run earlier. The trade-off is that restores
   then can't go back further than Backrest's own history.

On B2, freed space only shows on the bill after the monthly prune (the 15th) plus the
30-day hide-to-delete delay. Forgetting on the 1st to 14th of a month therefore pays off
about 6 weeks later. Starting a prune by hand from Backrest's repo page saves up to a
month.

### B2 bucket under Terraform

**Not required for retention.** It would turn the hide-to-delete rule from documentation
into code.

The bucket doesn't need recreating. The Backblaze provider (`Backblaze/b2`) supports
importing `b2_bucket` by bucket ID, so the existing bucket can be adopted in place with a
Terraform `import` block. The bucket ID is in `b2 bucket get snyssen-be-autorestic`.
Write `b2_bucket` to match the bucket exactly: name, `allPrivate`, `SSE-B2` default
encryption, and the lifecycle rule. Then `just tf <stack> plan` must show **no changes**
before anything is applied. `bucket_name` forces replacement, so a plan proposing
destroy/create means the resource doesn't match yet. Check that the provider version in
use documents import for `b2_bucket` before starting.

Keep the restic application key **out** of Terraform. An imported key has no secret in
state, and a Terraform-created key would put its secret in the state bucket. The key
stays as documented in the backups appendix.

This could live in a new `terraform/backblaze/` stack. The state bucket is already on
Backblaze, so credentials are the only new thing.

---

## Torrents

**Deleting a movie or series in the \*arr app does not remove its torrent.** "Delete
files" removes the library files, which go to the \*arr's recycle bin if one is set. It
never contacts the download client. Only the *Remove Completed* option ever removes
torrents.

That alone would not matter if the files were copies. They aren't. Transmission downloads to
`/mnt/bulk/streaming/torrent`, which Sonarr/Radarr/Lidarr see under the same `/data`
mount (`/mnt/bulk/streaming`). Importing therefore *hardlinks* the file into the library
instead of copying it. Two names point at the same data, and the space comes back only
when **both** are gone. Deleting from Jellyfin or the \*arr only removes the library
name, and the torrent's copy keeps seeding with the full space still in use. The
reverse is also true: removing the torrent with its data doesn't touch the library copy.

So torrents need a retention policy of their own. The one chosen: **seed for as long as
the media is in the library, and remove the torrent, with its data, once it isn't.** A
torrent whose data is hardlinked into the library costs no extra space, so seeding it is
free. The torrent client therefore keeps no seed ratio or idle limit, and *Remove
Completed* stays off in the \*arr apps.

**Implementation moved to the [streaming stack overhaul](streaming-overhaul.md)**,
done 2026-12-17: the client moved from Transmission to qBittorrent, and qbit_manage
applies this policy, with a 14-day grace period for torrents whose media is gone. See
[Streaming](../services/streaming.md#the-torrent-lifecycle).

---

## Order of work

Each step is independent and can be reverted. Ordered by space at stake, then by effort:

1. **Drop the yearly snapshot** and **forget autorestic snapshots older than 6 months.**
   Both cut the B2 bill. The first is one line; the second is a command run by hand.
   *Done 2026-12-11: yearly snapshot dropped and deployed; autorestic snapshots older
   than 6 months forgotten on both sides.*
2. **Loki retention.** Config only, in one file. *Done 2026-12-11 (90 days, 365 for
   `crowdsec-alerts`). Nothing deleted yet: apps-01's Loki started empty at the cutover,
   so it holds less than 90 days and no v11 chunks.*
3. **Synapse remote media.** Config only, and it also shrinks the backups.
   *Done 2026-12-11: `remote_media_lifetime: 90d` deployed. The backup exclusion is not
   done.*
   Then **Discord media after 6 months**: a weekly cleanup through the admin API, see
   [Synapse: bridged media](#synapse-bridged-media). *Done 2026-12-11: deployed and
   run (`compose/matrix/bridge-media-cleanup.nix`).*
4. **Torrents**: see the [streaming stack overhaul](streaming-overhaul.md), phases 0 and 2.
   *Done 2026-12-17, as part of that plan: qbit_manage removes torrents 14 days after
   their media leaves the library.*
5. **Garage lifecycle.** A new oneshot unit. *2026-12-11: `garage-lifecycle` in
   `compose/garage/default.nix` (90 days).*
6. **Ingress Traefik logs to journald.** *2026-12-11: in `nix/modules/nixos/traefik.nix`,
   plus CrowdSec's `acquis.d/traefik-ingress.yaml`. ingress deployed and the acquisition
   filter checked against the JSON lines. apps-01 deployed too; the old files under
   `/var/log/traefik` on ingress are left to delete by hand.*
7. **Prometheus size cap** (200 GB safety net). *2026-12-11: in
   `compose/monitoring/prometheus-config.nix`, with the time limit, both moved
   out of the deprecated flags. At the time the TSDB was 8.4 GB, on a
   1.07 TB root filesystem with 695 GB free. Deployed: Prometheus reports
   the 200 GB limit (checked 2026-12-20).*
8. Once Backrest has 6 months of history (2027-05-23): **forget the remaining autorestic
   snapshots.** *Moved to [Backups](../operations/backups.md#forgetting-old-snapshots-by-hand)
   when the plan closed.*
9. Optional: B2 bucket into Terraform; pinning the app defaults listed above.

## Not done, on purpose

Left when the plan closed. Each is optional, and none is needed for a store to have a
policy:

- Loki: 90 days for everything, or shorter for the chatty streams (ingress access log,
  container logs) and longer for the rest? Kept at 90 days.
- Synapse: 90 days for remote media, or as short as Sharkey's month? Kept at 90 days.
- Synapse `local_media_lifetime` as a long ceiling for every local file: undecided, not
  set.
- Excluding Synapse's `remote_content`/`remote_thumbnail` from the `matrix` backup plan.
- The B2 bucket under Terraform.
- Pinning the app defaults listed under
  [Left to app defaults](#left-to-app-defaults-not-in-the-repo).
- Old VM images on `/mnt/vmstore`.
