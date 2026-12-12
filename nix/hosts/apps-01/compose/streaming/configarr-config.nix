{ config }:
# Configarr's config: the *arr apps' settings that are declared here instead of being
# clicked together in their UIs (docs/plans/streaming-overhaul.md). JSON, which Configarr
# reads as the YAML it is, so the sops placeholders can't break the syntax. Rendered by
# sops (default.nix): it holds the apps' API keys and SABnzbd's.
#
# Only what is listed is managed. An app's other settings (quality profiles, indexers,
# metadata, ...) are left as they are, so this grows one section at a time, each first
# checked with a dry run. Field names are the apps' own API names; Configarr matches a
# download client by name and type.
let
  secret = name: config.sops.placeholder."compose-stacks/streaming/${name}";

  # The apps share the vpn container's network namespace; Configarr reaches them through
  # it, on the `web` network.
  app = port: name: {
    base_url = "http://vpn:${toString port}";
    api_key = secret "${name}/api_key";
  };

  # The download clients every app gets, `category` being the app's own field for it
  # (tvCategory, movieCategory, musicCategory), the same name as the category in both
  # clients. Clients that aren't listed are deleted: that's how Transmission went.
  downloadClients =
    {
      category,
      categoryValue,
      prioritySuffix,
      sabnzbdPriority ? -100,
      removeCompletedUsenet ? true,
      extraConfig ? { },
    }:
    {
      data = [
        {
          name = "qBittorrent";
          type = "qbittorrent";
          enable = true;
          priority = 1;
          # Off: the torrent's life after import is qbit_manage's call (phase 2), from
          # the hardlinks, not the app's.
          remove_completed_downloads = false;
          remove_failed_downloads = true;
          fields = {
            # Same network namespace. No login: see qBittorrent.conf in default.nix.
            host = "localhost";
            port = 8090;
            ${category} = categoryValue;
          };
        }
        {
          name = "SABnzbd";
          type = "sabnzbd";
          enable = true;
          priority = 1;
          remove_completed_downloads = removeCompletedUsenet;
          remove_failed_downloads = true;
          fields = {
            host = "localhost";
            port = 8080;
            # Only written when the client is created: Configarr never rewrites a stored
            # secret unless update_password is set.
            apiKey = secret "usenet/api_key";
            ${category} = categoryValue;
            "recent${prioritySuffix}Priority" = sabnzbdPriority;
            "older${prioritySuffix}Priority" = sabnzbdPriority;
          };
        }
      ];
      delete_unmanaged.enabled = true;
      # As the apps had them.
      config = {
        download_client_working_folders = "_UNPACK_|_FAILED_";
        enable_completed_download_handling = true;
        auto_redownload_failed = true;
        auto_redownload_failed_from_interactive_search = true;
      }
      // extraConfig;
    };
in
builtins.toJSON {
  # The TRaSH Guides aren't used yet (no quality profiles here), but Configarr clones them
  # on every run anyway, into the repos cache mounted in docker-compose.yaml.
  telemetry = false;

  sonarr.sonarr = app 8989 "sonarr" // {
    media_management.copyUsingHardlinks = true;
    download_clients = downloadClients {
      category = "tvCategory";
      categoryValue = "tv";
      prioritySuffix = "Tv";
    };
  };

  radarr.radarr = app 7878 "radarr" // {
    media_management.copyUsingHardlinks = true;
    download_clients = downloadClients {
      category = "movieCategory";
      categoryValue = "movies";
      prioritySuffix = "Movie";
      extraConfig.check_for_finished_download_interval = 1;
    };
  };

  lidarr.lidarr = app 8686 "lidarr" // {
    # Off since 2026-12-11: Lidarr writes tags into the files it imports, and on a
    # hardlink it would rewrite the seeding torrent's data too (phase 0 of the plan:
    # that is how tracks got truncated). Music is copied instead.
    media_management.copyUsingHardlinks = false;
    download_clients = downloadClients {
      category = "musicCategory";
      categoryValue = "music";
      prioritySuffix = "Music";
      # Lidarr had it off for SABnzbd, unlike the other two.
      removeCompletedUsenet = false;
    };
  };
}
