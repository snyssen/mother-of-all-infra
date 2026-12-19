{
  lib,
  config,
  pkgs,
  ...
}:
let
  # Every plan backs up daily at 00:30 and keeps the same depth: daily 14 / weekly 4 /
  # monthly 6, about 6 months of history. The legacy autorestic config also kept one
  # yearly snapshot; it was dropped to bound how long deleted data (media above all)
  # stays in the backups (docs/plans/retention.md). The off-site copies run three
  # hours later, so a night's on-site backups get the disks first.
  #
  # These two objects are passed through to Backrest's config.json verbatim — the
  # module types them as free-form, so a misspelled field is accepted here and only
  # surfaces as a broken config at runtime. Field names below were read out of the
  # backrest binary itself rather than guessed.
  schedule = cron "30 0 * * *";
  offsiteSchedule = cron "30 3 * * *";
  cron = expr: {
    cron = expr;
    clock = "CLOCK_LOCAL";
  };
  retention.policyTimeBucketed = {
    daily = 14;
    weekly = 4;
    monthly = 6;
  };

  # `offsite = false` keeps a plan on-site only, as prod did for movies and tv.
  mkPlan =
    {
      paths,
      stopUnits,
      offsite ? true,
    }:
    {
      inherit
        paths
        stopUnits
        schedule
        retention
        offsite
        ;
      repo = "backup_snyssen_be";
    };

  # Each plan, plus its `<plan>-offsite` twin in B2 unless it is on-site only. Two plans
  # rather than one plan and a copy: a Backrest plan targets a single repo, and this is
  # what prod's autorestic did too (one backup per backend). `mirrorOf` keeps the twins
  # out of `backrest-restore` and gathers them into `backrest-restore-offsite`.
  withOffsite =
    plans:
    let
      plain = lib.mapAttrs (_: plan: removeAttrs plan [ "offsite" ]) plans;
      offsite = lib.mapAttrs' (
        name: plan:
        lib.nameValuePair "${name}-offsite" (
          plain.${name}
          // {
            repo = "snyssen_be_autorestic";
            schedule = offsiteSchedule;
            mirrorOf = name;
          }
        )
      ) (lib.filterAttrs (_: plan: plan.offsite) plans);
    in
    plain // offsite;

  # Every plan reports each backup's outcome to its Gatus external endpoint
  # (backups_<plan>, declared from these same plan names in
  # compose/monitoring/gatus-config.nix), as prod's autorestic pushed to Uptime Kuma per
  # location. A missing push is what catches a backup that never ran at all. Warnings
  # (some files unreadable) count as failures, so they get looked at; a backup skipped
  # for having nothing new counts as a success. Hook failures are ignored (Backrest's
  # default): a monitoring hiccup must not fail the backup itself.
  gatusPush = import ./compose/monitoring/gatus-push.nix { inherit config pkgs; };
  heartbeat = key: success: conditions: {
    inherit conditions;
    actionCommand.command = ''
      #!${pkgs.bash}/bin/bash
      ${gatusPush} ${key} ${success}
    '';
  };
  withHeartbeat =
    plan: attrs:
    attrs
    // {
      hooks = [
        (heartbeat "backups_${plan}" "true" [
          "CONDITION_SNAPSHOT_SUCCESS"
          "CONDITION_SNAPSHOT_SKIPPED"
        ])
        (heartbeat "backups_${plan}" "false" [
          "CONDITION_SNAPSHOT_ERROR"
          "CONDITION_SNAPSHOT_WARNING"
        ])
      ];
    };
  # The repos' own check and prune runs report the same way, to endpoints
  # backups_check-<site> and backups_prune-<site> (declared in gatus-config.nix, with
  # heartbeats matching the schedules below): weekly or monthly jobs that fail silently
  # are exactly the ones nobody notices.
  repoHeartbeats = site: [
    (heartbeat "backups_check-${site}" "true" [ "CONDITION_CHECK_SUCCESS" ])
    (heartbeat "backups_check-${site}" "false" [ "CONDITION_CHECK_ERROR" ])
    (heartbeat "backups_prune-${site}" "true" [ "CONDITION_PRUNE_SUCCESS" ])
    (heartbeat "backups_prune-${site}" "false" [ "CONDITION_PRUNE_ERROR" ])
  ];
in
{
  # Production's two restic repositories, continued from where autorestic left them at
  # the cutover rather than started afresh: the files are the same, so restic finds
  # their data already stored and the first backups upload next to nothing (which, for
  # B2, is also what it is billed on). The whole history stays in one place.
  #
  # Sharing a repo with autorestic's snapshots is safe because a plan's retention only
  # ever forgets snapshots tagged with that plan *and* `created-by:<instance>` (checked
  # in Backrest 1.14's source). Autorestic's own snapshots (`ar:location:*`) are left
  # alone for good, which is what we want: they are the only pre-cutover state. The one
  # thing that would touch them is a repo-level `forgetPolicy`, which forgets every
  # snapshot in the repo; never set one here.
  #
  # Pruning and checking are the repos' own jobs, which prod never pruned at all
  # (forgetting without pruning frees nothing) and checked weekly, structure only.
  sops.secrets = {
    "backrest/repos/backup_snyssen_be/password".sopsFile = ./data/common.yaml;
    "backrest/repos/snyssen_be_autorestic/password".sopsFile = ./data/common.yaml;
    "backrest/repos/snyssen_be_autorestic/b2_account_id".sopsFile = ./data/common.yaml;
    "backrest/repos/snyssen_be_autorestic/b2_account_key".sopsFile = ./data/common.yaml;
    "backrest/users/snyssen/password_hash".sopsFile = ./data/common.yaml;
  };

  # Restart when the repository passwords change. The rendered config only references
  # the secret files (`${file:...}`), so it does not change with them; this watches the
  # sops file they come from, which only the host knows. Config changes themselves
  # reload Backrest instead (nix/modules/nixos/backrest/service.nix).
  systemd.services.backrest.restartTriggers = [ ./data/common.yaml ];

  backrest = {
    enable = true;
    # Direct access without going through Traefik/Authelia — safe to open now that
    # the UI has its own real login (see users below). Only reachable from the
    # tailnet/LAN anyway, never the open WAN (apps has no public-facing interface of
    # its own; see the migration plan).
    openFirewall = true;
    # On-site: the dedicated restic REST server, LAN-only, no auth. Every plan writes
    # here, and it is what `backrest-restore` reads.
    repos.backup_snyssen_be = {
      uri = "rest:http://backup.snyssen.be:8000/";
      passwordSecret = "backrest/repos/backup_snyssen_be/password"; # Uses sops templates behind the scene
      # Fixed/stable, not a secret — just needs to stay constant across redeploys.
      # Generated once with `openssl rand -hex 32`.
      guid = "6498b158e271405733d31947e066cf746e6a6a5b07206075cdb55763f09fb9db";
      # Weekly, over the LAN, so there is room to read real data: 10% of the packs each
      # time, a different 10% each run, which covers the whole repo in about ten weeks.
      checkPolicy = {
        schedule = cron "0 4 * * 1";
        readDataSubsetPercent = 10;
      };
      # Weekly too; repacks only once more than 10% of the repo is unreferenced.
      prunePolicy = {
        schedule = cron "0 4 * * 0";
        maxUnusedPercent = 10;
      };
      hooks = repoHeartbeats "onsite";
    };
    # Off-site: prod's B2 bucket, holding every plan except the on-site-only ones (see
    # mkPlan). Read by `backrest-restore-offsite` when the backup server is gone.
    repos.snyssen_be_autorestic = {
      uri = "b2:snyssen-be-autorestic";
      passwordSecret = "backrest/repos/snyssen_be_autorestic/password";
      env = {
        B2_ACCOUNT_ID = "backrest/repos/snyssen_be_autorestic/b2_account_id";
        B2_ACCOUNT_KEY = "backrest/repos/snyssen_be_autorestic/b2_account_key";
      };
      guid = "79b3aa552a571bba7942257150aa5f33da66a440a6af572129fc6f9216dd3afa";
      # Monthly and light: B2 bills downloads beyond three times the stored volume a
      # month, and prune rewrites packs, so both stay well inside that.
      checkPolicy = {
        schedule = cron "0 5 1 * *";
        readDataSubsetPercent = 2;
      };
      prunePolicy = {
        schedule = cron "0 5 15 * *";
        maxUnusedPercent = 10;
      };
      hooks = repoHeartbeats "offsite";
    };
    users.snyssen.passwordHashSecret = "backrest/users/snyssen/password_hash";

    # `stopUnits` only applies to *restores* (the generated restore commands stop and
    # restart them around writing a plan's paths). Backups copy everything live, as
    # prod's autorestic always has: no stack is stopped at backup time. Databases are
    # the exception that matters, and they are backed up as dumps, never as files.
    #
    # Plan boundaries mirror the legacy autorestic locations — roughly one per stack,
    # which is also the unit a restore is selected by (`backrest-restore monitoring
    # streaming-config`). Only stacks with state worth keeping appear here:
    #
    # - no `auth`: lldap lives in Postgres, Authelia's sessions in a disposable volume.
    # - no `ntfy`, despite prod having a location for it: every user, ACL and token is
    #   provisioned declaratively from sops (NTFY_AUTH_* in compose/ntfy/default.nix),
    #   so the auth DB is rebuilt from this repo on any rebuild. The rest is the
    #   notification cache, which is disposable. A backup would protect nothing that
    #   isn't already in git.
    #
    # Every plan also goes off-site, as `<plan>-offsite`, except the media marked
    # `offsite = false` at the end.
    plans = lib.mapAttrs withHeartbeat (withOffsite {
      # Dumps only, never the live Postgres data directory: a running cluster's files
      # aren't consistently snapshottable, and this matches what prod backs up. Also
      # the only reason `postgres-restore` has anything to read.
      databases = mkPlan {
        paths = [ "/mnt/bulk/backups/postgres" ];
        stopUnits = [ ];
      };
      monitoring = mkPlan {
        # Grafana's dashboards — the hand-made state. Prometheus/Loki/Gatus are
        # deliberately absent (as Prometheus/Loki were on prod): their stores are
        # observability history, continuously regenerated, not configuration. Gatus's
        # monitors are its config, which is in this repo.
        paths = [ "/var/lib/app-data/monitoring/grafana" ];
        stopUnits = [ "compose-monitoring.service" ];
      };
      streaming-config = mkPlan {
        # Mirrors prod's `streaming-config` location: app configuration and libraries,
        # never the media itself.
        paths = [
          "/var/lib/app-data/jellyfin"
          "/var/lib/app-data/audiobookshelf"
          "/var/lib/app-data/sonarr/config"
          "/var/lib/app-data/radarr/config"
          "/var/lib/app-data/lidarr/config"
          "/var/lib/app-data/prowlarr/config"
          "/var/lib/app-data/bazarr/config"
          "/var/lib/app-data/pinchflat/config"
          "/var/lib/app-data/lidatube/config"
          "/var/lib/app-data/lidify/config"
          "/var/lib/app-data/peertube/config"
        ];
        stopUnits = [ "compose-streaming.service" ];
      };
      # New relative to prod, which backs this up nowhere: holds the LAPI's machine and
      # bouncer registrations, so losing it means re-enrolling every bouncer by hand.
      crowdsec = mkPlan {
        paths = [
          "/var/lib/app-data/crowdsec/data"
          "/var/lib/app-data/crowdsec-web-ui"
        ];
        stopUnits = [ "compose-crowdsec.service" ];
      };
      # Also new, and tiny: acme.json. Without it a rebuild re-requests a certificate
      # for every hostname at once, and Let's Encrypt's weekly limits turn a second
      # failed attempt into days without TLS.
      reverse-proxy = mkPlan {
        paths = [ "/var/lib/app-data/reverse-proxy/certs" ];
        stopUnits = [ "compose-reverse-proxy.service" ];
      };
      # Immich's dumps, from its own Postgres rather than the central cluster. Separate
      # from the `databases` plan above so the two can be restored independently — they
      # belong to different clusters and nothing correlates them.
      immich = mkPlan {
        paths = [ "/mnt/bulk/backups/immich" ];
        stopUnits = [ ];
      };
      # Mirrors prod's `nextcloud` location exactly: the whole tree, application code
      # included. Prod has no excludes on it (the nextcloud entries in
      # snapraid_config_excludes are parity-array settings, not backup ones), and restic
      # dedupes the PHP tree across snapshots well enough that trimming it is an
      # optimisation, not a correctness matter — custom_apps/ in particular is real
      # state and must stay in.
      #
      # By far the largest plan here once imported (~353 GB on prod), and the one whose
      # first run will take hours.
      nextcloud = mkPlan {
        paths = [ "/mnt/bulk/nextcloud" ];
        stopUnits = [ "compose-nextcloud.service" ];
      };
      # Two plans, mirroring prod's two autorestic locations rather than collapsing
      # them. They hold the same documents in two different forms, and that is the
      # point: `paperless` is the live library (plus the thumbnails/index Paperless
      # rebuilds around it), while `paperless-export` is the portable
      # document_exporter output — restorable with neither this Postgres nor this
      # Paperless version, which is what makes it worth the duplicated bytes.
      #
      # Neither covers the database (the central `databases` plan does) nor
      # /mnt/bulk/paperless/consume, which is a transient inbox, nor the redis dir,
      # which is a disposable task queue — same exclusions as prod.
      paperless = mkPlan {
        paths = [
          "/var/lib/app-data/paperless/data"
          "/mnt/bulk/paperless/media"
        ];
        stopUnits = [ "compose-paperless.service" ];
      };
      paperless-export = mkPlan {
        # Nothing to stop: the export directory is only ever written by the
        # paperless-export timer, never read by the running stack.
        paths = [ "/mnt/bulk/paperless/export" ];
        stopUnits = [ ];
      };
      # The photo library itself — irreplaceable user data, and the one plan here whose
      # size is governed by how much is actually stored rather than by configuration
      # (~88 GB on prod today). Empty until the photos are imported, which costs nothing.
      photos = mkPlan {
        paths = [ "/mnt/bulk/photos" ];
        stopUnits = [ "compose-immich.service" ];
      };
      # Every budget file plus the server's account/user database, all SQLite — hence
      # stopping the stack while restoring over them.
      actual-budget = mkPlan {
        paths = [ "/var/lib/app-data/actual-budget" ];
        stopUnits = [ "compose-actual-budget.service" ];
      };
      # Repositories, LFS objects, SSH host keys and app.ini (its generated
      # INTERNAL_TOKEN and JWT secrets included). The database is in the `databases`
      # plan. Not forgejo-gickup's token directory: forgejo-bootstrap generates a new
      # token when it is missing.
      forgejo = mkPlan {
        paths = [ "/var/lib/app-data/forgejo" ];
        stopUnits = [ "compose-forgejo.service" ];
      };
      # Mirrors prod's `foundryvtt` location: the whole data directory. Worlds are
      # LevelDB databases since v11, so the stack is stopped while restoring them.
      foundryvtt = mkPlan {
        paths = [ "/var/lib/app-data/foundryvtt" ];
        stopUnits = [ "compose-foundryvtt.service" ];
      };
      # Mirrors prod's `minecraft` location: both worlds, dynmap tiles included. Stopped
      # while restoring, so a running server can't overwrite the restored region files.
      minecraft = mkPlan {
        paths = [
          "/mnt/bulk/minecraft/data"
          "/mnt/bulk/mc-usw/data"
        ];
        stopUnits = [ "compose-minecraft.service" ];
      };
      # Mirrors prod's `sharkey` location minus its config directory, which is generated
      # here: the job queues in Redis, and the drive's files. Stopped while restoring, so
      # a running Redis can't write its old dump over the restored one.
      sharkey = mkPlan {
        paths = [
          "/var/lib/app-data/sharkey/redis"
          "/mnt/bulk/sharkey/files"
        ];
        stopUnits = [ "compose-sharkey.service" ];
      };
      # Dawarich's dumps, from its own PostGIS rather than the central cluster, so a
      # plan of their own as for Immich. Plus the uploaded import files and exports in
      # `storage`, which prod backs up nowhere: the points are all in the database, but
      # some of those source files (Google Takeout, say) can't be downloaded again.
      # Nothing to stop: the dumps are written atomically by the sidecar and `storage`
      # holds plain files. Neither `watched` (an inbox) nor Photon's index (downloaded
      # again on demand) is included.
      dawarich = mkPlan {
        paths = [
          "/mnt/bulk/backups/dawarich"
          "/mnt/bulk/dawarich/storage"
        ];
        stopUnits = [ ];
      };
      # Prod's `matrix` location minus what is generated here (and minus maubot, which
      # isn't carried over): Synapse's media store. Everything else — homeserver state,
      # MAS, every bridge — is in the central Postgres, covered by `databases`. Stopped
      # while restoring, so Synapse doesn't serve a half-restored media store.
      matrix = mkPlan {
        paths = [ "/mnt/bulk/matrix/synapse/media_store" ];
        stopUnits = [ "compose-matrix.service" ];
      };
      # The synced folders, as prod's `syncthing` location. Not its config directory, the
      # other half of that location: the device identity now comes from sops (see
      # syncthing.nix), and the rest is Syncthing's index database, which it rebuilds by
      # rescanning. Stopped while restoring, so Syncthing doesn't sync a half-restored
      # folder out to every peer.
      syncthing = mkPlan {
        paths = [ "/mnt/bulk/syncthing" ];
        stopUnits = [ "syncthing.service" ];
      };
      # The controller's own autobackups (.unf), narrower than prod's `unifi` location,
      # which takes MongoDB's live files too. A .unf holds the whole controller (sites,
      # devices and their keys, settings, admins), and restoring one is how the
      # controller comes back, so the database itself is never needed. How often the
      # controller writes them is its own setting (Settings → System → Backups),
      # restored along with them. Nothing to stop: these are finished files, which the
      # controller only ever adds.
      unifi = mkPlan {
        paths = [ "/var/lib/app-data/unifi/config/data/backup" ];
        stopUnits = [ ];
      };
      # Uploaded recipe images only. Narrower than prod's location, which takes all of
      # /mnt/storage/recipes: staticfiles is no longer mounted (see
      # compose/recipes/docker-compose.yaml), and the recipes themselves live in the
      # central Postgres, covered by `databases`. Nothing to stop: plain image files,
      # no database, and prod doesn't stop the stack for them either.
      recipes = mkPlan {
        paths = [ "/mnt/bulk/recipes/mediafiles" ];
        stopUnits = [ ];
      };

      # The media library, as prod's locations of the same names. Audiobooks and music
      # go off-site too, as on prod; movies and tv (~10 TB) stay on-site only, also as
      # on prod. Restored with the stack stopped, so the *arr apps never scan a
      # half-restored library.
      audiobooks = mkPlan {
        paths = [
          "/mnt/bulk/streaming/media/audiobooks"
          "/mnt/bulk/streaming/media/audiobooks_vi"
        ];
        stopUnits = [ "compose-streaming.service" ];
      };
      music = mkPlan {
        paths = [
          "/mnt/bulk/streaming/media/music"
          "/mnt/bulk/streaming/media/music_vi"
        ];
        stopUnits = [ "compose-streaming.service" ];
      };
      movies = mkPlan {
        paths = [ "/mnt/bulk/streaming/media/movies" ];
        stopUnits = [ "compose-streaming.service" ];
        offsite = false;
      };
      tv = mkPlan {
        paths = [ "/mnt/bulk/streaming/media/tv" ];
        stopUnits = [ "compose-streaming.service" ];
        offsite = false;
      };
      # New relative to prod, which backed these up nowhere: podcasts, books and
      # PeerTube's videos. On-site only, like movies and tv.
      media-extra = mkPlan {
        paths = [
          "/mnt/bulk/streaming/media/podcasts"
          "/mnt/bulk/streaming/media/podcasts_vi"
          "/mnt/bulk/streaming/media/books"
        ];
        stopUnits = [ "compose-streaming.service" ];
        offsite = false;
      };
      peertube-data = mkPlan {
        paths = [ "/mnt/bulk/streaming/peertube/data" ];
        stopUnits = [ "compose-streaming.service" ];
        offsite = false;
      };
    });
  };

  # Disaster recovery in one command; see scripts/apps-restore.sh for the rationale.
  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "apps-restore";
      text = builtins.readFile ./scripts/apps-restore.sh;
    })
  ];

  # Defense in depth: Authelia gates this route same as every other admin UI here, on
  # top of Backrest's own login (declared above) — the latter alone is also what
  # protects the direct/firewall-opened path, which bypasses Authelia entirely.
  reverseProxy.dynamicConfig.backrest = ''
    http:
      routers:
        backrest:
          rule: "Host(`backrest.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: backrest
          middlewares:
            - authelia
          tls:
            certResolver: le_main
      services:
        backrest:
          loadBalancer:
            servers:
              - url: "http://host.docker.internal:9898"
  '';
}
