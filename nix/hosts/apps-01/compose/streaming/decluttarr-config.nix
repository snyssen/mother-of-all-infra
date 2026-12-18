{ config, testRun }:
# decluttarr's config: the jobs that clean stuck downloads out of the *arr queues
# (docs/archive/streaming-overhaul.md, phase 2). JSON, which decluttarr reads as the YAML it
# is. Rendered by sops (default.nix): it holds the apps' API keys.
#
# Options are those of v2.2.0, the pinned image. `main` has more (min_days_stalled, for
# one) that the release doesn't read.
#
# When a job removes a download, decluttarr also deletes what was downloaded of it and
# has the app search again; most jobs also blocklist the release.
let
  secret = name: config.sops.placeholder."compose-stacks/streaming/${name}";

  # decluttarr runs in the vpn container's network namespace, like the apps and the
  # download clients, so all of them are on localhost.
  app = port: name: [
    {
      base_url = "http://localhost:${toString port}";
      api_key = secret "${name}/api_key";
    }
  ];
in
builtins.toJSON {
  general = {
    log_level = "INFO";
    # true: only log what it would do (Configarr's DRY_RUN, under another name).
    test_run = testRun;
    # Minutes between runs. A strike is counted once per run, so with max_strikes at 3 a
    # download is removed after about half an hour of being stalled or without metadata. Strikes are held in memory: a restart starts them over.
    timer = 10;
    # No private trackers here; every torrent comes from a public one.
    public_tracker_handling = "remove";
  };

  job_defaults.max_strikes = 3;

  jobs = {
    # What the plan wants: the queue jobs.
    remove_failed_downloads = true;
    remove_metadata_missing = true;
    remove_stalled = true;
    # Off: slow is what most 4K WEB torrents from public trackers look like here. In
    # test mode it would have removed one (below 100 KB/s for a day, done in four) after
    # 30 minutes. Dead downloads are remove_stalled's.
    remove_slow = false;
    # Only these failures. Not every failed import is a dead end: Lidarr's "album match
    # is not close enough" ones, for instance, often only need a manual import (phase 0
    # found one still wanted), and removing them would delete the download.
    remove_failed_imports.message_patterns = [
      "Not a Custom Format upgrade for existing*"
      "Not an upgrade for existing*"
      "*Found potentially dangerous file with extension*"
      "Invalid video file*"
    ];

    # Off on purpose. The torrent's life after import is qbit_manage's: from its
    # hardlinks, not from seeding limits (remove_done_seeding), library deletions
    # (detect_deletions) or the queue (remove_orphans).
    remove_done_seeding = false;
    detect_deletions = false;
    remove_orphans = false;
    # No automatic searches across the library: re-downloads are chosen by hand (phase 0).
    search_missing = false;
    search_unmet_cutoff = false;
    # Not needed so far.
    remove_bad_files = false;
    remove_missing_files = false;
    remove_unmonitored = false;
  };

  instances = {
    sonarr = app 8989 "sonarr";
    radarr = app 7878 "radarr";
    lidarr = app 8686 "lidarr";
  };

  # Named as in the apps (configarr-config.nix), which is how decluttarr matches them.
  # SABnzbd isn't here: decluttarr would only use it to measure Usenet speeds for
  # remove_slow (off anyway), and it logs a failed request's
  # URL, SABnzbd's API key included, which it did on its first start, before SABnzbd
  # was up.
  download_clients = {
    # No login: qBittorrent lets localhost in (qBittorrent.conf in default.nix).
    qbittorrent = [ { base_url = "http://localhost:8090"; } ];
  };
}
