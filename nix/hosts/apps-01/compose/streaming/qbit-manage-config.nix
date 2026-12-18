{ deletes }:
# qbit_manage's config: the torrent's life after import (docs/archive/streaming-overhaul.md,
# phase 2). The policy, from the retention plan: seed while the media is in the library,
# remove the torrent, with its data, once it isn't. JSON, which qbit_manage reads as the
# YAML it is. No secret: qBittorrent lets localhost in without a login.
#
# qbit_manage writes any option left out back into this file with its default, so the
# file is installed into its /config before every start (default.nix) instead of being
# mounted read-only.
#
# `deletes` is the switch for everything that deletes. Off, qbit_manage still tags
# torrents `noHL` and sorts them into share limit groups, which shows what it would do
# (its dry run can't: it doesn't apply the tags the groups match on).
{
  commands = {
    dry_run = false;
    # Tags each torrent of the *arr categories whose files have no hardlink left
    # outside the download directory: its media has left the library, or was never
    # imported. Lidarr copies instead of hardlinking (phase 0), so music torrents are
    # `noHL` from the start.
    tag_nohardlinks = true;
    # Sorts torrents into the groups below, and applies each group's limits.
    share_limits = true;
    # Moves files under /data/torrent that no torrent holds to the orphaned folder.
    rem_orphaned = deletes;
    # Empties the recycle bin and the orphaned folder past their retention.
    skip_cleanup = false;
    # Not used.
    recheck = false;
    cat_update = false;
    tag_update = false;
    rem_unregistered = false;
    tag_tracker_error = false;
    skip_qb_version_check = false;
  };

  # The vpn container's namespace, shared with qBittorrent.
  qbt = {
    host = "localhost:8090";
    user = "";
    pass = "";
  };

  settings = {
    nohardlinks_tag = "noHL";
    tag_nohardlinks_filter_completed = true;
    share_limits_filter_completed = true;
    # qBittorrent's own global limits stay off: the groups below are the only ones.
    disable_qbt_default_share_limits = true;
  };

  # The paths as qBittorrent sees them, mounted the same way in qbit_manage.
  directory = {
    root_dir = "/data/torrent";
    # Both inside the download directory, on the same filesystem, so moving files there
    # is a rename, not a copy.
    recycle_bin = "/data/torrent/.RecycleBin";
    orphaned_dir = "/data/torrent/.orphaned";
  };

  # As in qBittorrent's categories.json (default.nix).
  cat = {
    tv = "/data/torrent/tv";
    movies = "/data/torrent/movies";
    music = "/data/torrent/music";
  };

  # Only the *arr categories: a torrent added by hand, outside them, is never tagged,
  # so never removed. ignore_root_dir: a link elsewhere under /data/torrent (a
  # cross-seed) doesn't count as "still in the library".
  nohardlinks = {
    tv.ignore_root_dir = true;
    movies.ignore_root_dir = true;
    music.ignore_root_dir = true;
  };

  share_limits = {
    # A torrent whose media is gone from the library (or never got there), once it has
    # seeded for 14 days in all. One whose media was deleted after a long time in the
    # library has long passed that, so it goes at the next run. The 14 days are also the
    # time to notice a failed import (which is `noHL` too) and import it by hand.
    noHL = {
      priority = 1;
      include_all_tags = [ "noHL" ];
      categories = [
        "tv"
        "movies"
        "music"
      ];
      max_seeding_time = "14d";
      # Removes the torrent and its files, through the recycle bin. Off, it only stops
      # seeding at the limit.
      cleanup = deletes;
    };
    # Everything else, including torrents still in the library: no limit, seed on.
    default = {
      priority = 999;
      max_ratio = -1;
      max_seeding_time = -1;
      cleanup = false;
    };
  };

  # Deleted torrent data waits here for a week before it's really gone.
  recyclebin = {
    enabled = true;
    empty_after_x_days = 7;
    save_torrents = false;
    split_by_category = false;
  };

  orphaned = {
    empty_after_x_days = 7;
    # Leaves alone what is still being written.
    min_file_age_minutes = 60;
    exclude_patterns = [
      # qBittorrent's incomplete pieces.
      "**/*.!qB"
      # Files deselected in a torrent (Session\UseUnwantedFolder): still the torrent's.
      "**/.unwanted/**"
    ];
    # Stops a run that would move more than this, in case something is wrong.
    max_orphaned_files_to_delete = 50;
  };
}
