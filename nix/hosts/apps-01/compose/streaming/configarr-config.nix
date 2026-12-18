{ config }:
# Configarr's config: the *arr apps' settings that are declared here instead of being
# clicked together in their UIs (docs/archive/streaming-overhaul.md, phase 3). JSON, which
# Configarr reads as the YAML it is, so the sops placeholders can't break the syntax.
# Rendered by sops (default.nix): it holds the apps' API keys, SABnzbd's, ntfy's token and
# the indexers' keys.
#
# As much as Configarr can manage is managed, and the TRaSH Guides are the reference:
# what departs from them says why. Each section with a delete_unmanaged removes what the
# UI adds; the rest only sets what is listed. Field names are the apps' own API names
# unless the section says otherwise.
#
# Not here, so still set in the UIs:
# - Lidarr's tag writing (its metadata provider settings), which Configarr doesn't cover;
# - Lidarr's quality profiles: no TRaSH guide for music, Configarr's support is
#   experimental, and upgrades there would also go after albums imported by hand;
# - Bazarr, which Configarr doesn't support.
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

  # ntfy, reached on the `web` network: its public URL goes out through the VPN, which
  # doesn't come back in. The `streaming` user may only write to the `streaming` topic
  # (compose/ntfy). Every other notification, the old Email ones included, is deleted.
  # The events are those the Email notifications had.
  notifications = events: {
    data = [
      {
        name = "ntfy";
        type = "Ntfy";
        inherit events;
        fields = {
          serverUrl = "http://ntfy";
          # Written when the notification is created; masked afterwards, and so kept.
          accessToken = config.sops.placeholder."compose-stacks/ntfy/users/streaming/token";
          topics = [ "streaming" ];
          priority = 3;
        };
      }
    ];
    delete_unmanaged.enabled = true;
  };

  # The backup policy the apps already have (their defaults), now declared.
  hostConfig = {
    backup_folder = "Backups";
    backup_interval = 7;
    backup_retention = 28;
  };

  # The look of the UIs, as they are.
  uiConfig = {
    firstDayOfWeek = 0;
    calendarWeekColumnHeader = "ddd M/D";
    shortDateFormat = "MMM D YYYY";
    longDateFormat = "dddd, MMMM D YYYY";
    timeFormat = "h(:mm)a";
    showRelativeDates = true;
    enableColorImpairedMode = false;
    theme = "auto";
  };

  # Media management, shared by the three apps except where noted.
  mediaManagement = {
    recycleBin = "";
    recycleBinCleanupDays = 7;
    # TRaSH: "Do Not Prefer", since the Repack/Proper custom formats of the profiles
    # below do the preferring. With "prefer and upgrade", the apps would rank a repack
    # above a better release, whatever its score.
    downloadPropersAndRepacks = "doNotPrefer";
    deleteEmptyFolders = false;
    fileDate = "none";
    rescanAfterRefresh = "always";
    setPermissionsLinux = false;
    chmodFolder = "755";
    chownGroup = "";
    skipFreeSpaceCheckWhenImporting = false;
    minimumFreeSpaceWhenImporting = 100;
    useScriptImport = false;
    scriptImportPath = "";
    # Subtitles are Bazarr's.
    importExtraFiles = false;
    extraFileExtensions = "srt";
    enableMediaInfo = true;
  };

  # The TRaSH French guide's MULTi profiles, for Radarr and Sonarr alike:
  # - VO (version originale): the original audio is required, whatever the language:
  #   a release without it scores -10000 ("Language: Not Original"). Most of the library.
  # - VF (version française): French audio required instead ("Language: Not French"),
  #   for the titles some of the family watch dubbed. Assigned by hand.
  # In both, a MULTi release with the original and French tracks scores +500
  # ("Language: Original + French"), so it wins whenever there's one: it suits everyone.
  # Both upgrade, up to a custom format score of 10000.
  #
  # Departing from TRaSH: WEB only, 2160p first with 1080p as the fallback. The guide's
  # profiles take Bluray encodes too (20 to 40 GB a movie, which the free space can't
  # take for the whole library), and its Radarr one has no 1080p fallback but remuxes.
  # Its group names come from the template; listing them here replaces its qualities
  # and disables every other one.
  profiles =
    {
      vo,
      vf,
    }:
    let
      web = {
        qualities = [
          {
            name = "WEB 2160p";
            qualities = [
              "WEBDL-2160p"
              "WEBRip-2160p"
            ];
          }
          {
            name = "WEB 1080p";
            qualities = [
              "WEBDL-1080p"
              "WEBRip-1080p"
            ];
          }
        ];
        upgrade = {
          allowed = true;
          until_quality = "WEB 2160p";
          until_score = 10000;
        };
      };
    in
    {
      include = [
        {
          template = vo.trashId;
          source = "TRASH";
        }
        {
          template = vf.trashId;
          source = "TRASH";
        }
      ];
      # The guide's names say "Bluray", which these aren't.
      renameQualityProfiles = [
        {
          from = vo.trashName;
          to = "VO (WEB 2160p)";
        }
        {
          from = vf.trashName;
          to = "VF (WEB 2160p)";
        }
      ];
      quality_profiles = [
        ({ name = "VO (WEB 2160p)"; } // web)
        ({ name = "VF (WEB 2160p)"; } // web)
      ];
      # The apps' own default profiles go (none is in use once the server's "Any" is
      # renamed, see the plan), and so do custom formats nothing scores.
      delete_unmanaged_quality_profiles.enabled = true;
      delete_unmanaged_custom_formats.enabled = true;
    };

  # How the apps read a MULTi release: the original audio plus French, which is what
  # "Language: Original + French" checks. TRaSH's French guide sets every indexer so.
  # The indexers are Prowlarr's (fullSync), which leaves this setting alone.
  multiLanguages =
    names:
    map (name: {
      name = "${name} (Prowlarr)";
      multi_languages = [
        "Original"
        "French"
      ];
    }) names;

  # Indexer settings, as they are.
  indexerConfig = rssSyncInterval: {
    rss_sync_interval = rssSyncInterval;
    retention = 0;
    minimum_age = 0;
    maximum_size = 0;
  };

  # Usenet first, with no delay, as they are.
  delayProfile = {
    enableUsenet = true;
    enableTorrent = true;
    preferredProtocol = "usenet";
    usenetDelay = 0;
    torrentDelay = 0;
    bypassIfHighestQuality = true;
    bypassIfAboveCustomFormatScore = false;
    minimumCustomFormatScore = 0;
  };

  # The apps' metadata files (.nfo and images next to the media): all off, as they are.
  # Jellyfin fetches its own.
  metadataOff = types: {
    data = map (type: {
      inherit type;
      enable = false;
    }) types;
  };
in
builtins.toJSON {
  # The TRaSH Guides and Recyclarr's templates are cloned on every run, into the repos
  # cache mounted in docker-compose.yaml.
  telemetry = false;

  sonarr.sonarr =
    app 8989 "sonarr"
    // profiles {
      vo = {
        trashId = "6fa7364373e8f06206871d9c20a4fb3e";
        trashName = "[French MULTi.VO] UHD Bluray + WEB (2160p)";
      };
      vf = {
        trashId = "68c8b82ad2b7ea1941fce71eb56421c3";
        trashName = "[French MULTi.VF] UHD Bluray + WEB (2160p)";
      };
    }
    // {
      quality_definition.type = "series";
      # TRaSH's naming, for Jellyfin: the TVDB id in the series folder. Only new series
      # folders and newly imported files take it; nothing existing is renamed until
      # asked to in the UI. The season folders keep their current format: a new one
      # would split a season already on disk ("Season 1" and "Season 01").
      media_naming = {
        series = "jellyfin-tvdb";
        episodes = {
          rename = true;
          standard = "default";
          daily = "default";
          anime = "default";
        };
      };
      media_naming_api.seasonFolderFormat = "Season {season}";
      media_management = mediaManagement // {
        autoUnmonitorPreviouslyDownloadedEpisodes = false;
        createEmptySeriesFolders = false;
        episodeTitleRequired = "always";
        copyUsingHardlinks = true;
      };
      ui_config = uiConfig;
      host_config = hostConfig;
      root_folders = [ "/data/media/tv" ];
      delay_profiles.default = delayProfile;
      indexer_config = indexerConfig 15;
      indexer_settings.data = multiLanguages [
        "1337x"
        "Internet Archive"
        "NZBFinder"
        "The Pirate Bay"
      ];
      metadata = metadataOff [
        "XbmcMetadata"
        "KometaMetadata"
        "PlexMetadata"
        "RoksboxMetadata"
        "WdtvMetadata"
      ];
      notifications = notifications {
        on_upgrade = true;
        on_series_delete = true;
        on_episode_file_delete_for_upgrade = true;
        on_manual_interaction_required = true;
      };
      download_clients = downloadClients {
        category = "tvCategory";
        categoryValue = "tv";
        prioritySuffix = "Tv";
      };
    };

  radarr.radarr =
    app 7878 "radarr"
    // profiles {
      vo = {
        trashId = "92ead7022d13a7858d54e328e6a2f8f9";
        trashName = "[French MULTi.VO] UHD Bluray + WEB";
      };
      vf = {
        trashId = "e64b266178c7f70e208f493f00e0e50a";
        trashName = "[French MULTi.VF] UHD Bluray + WEB";
      };
    }
    // {
      quality_definition.type = "movie";
      # TRaSH's naming, for Jellyfin: the TMDB id in the folder and file names. Only new
      # movie folders and newly imported files take it (autoRenameFolders stays off).
      media_naming = {
        folder = "jellyfin-tmdb";
        movie = {
          rename = true;
          standard = "jellyfin-tmdb";
        };
      };
      media_management = mediaManagement // {
        autoUnmonitorPreviouslyDownloadedMovies = false;
        createEmptyMovieFolders = false;
        autoRenameFolders = false;
        pathsDefaultStatic = false;
        copyUsingHardlinks = true;
      };
      ui_config = uiConfig // {
        movieRuntimeFormat = "hoursMinutes";
      };
      host_config = hostConfig;
      root_folders = [ "/data/media/movies" ];
      delay_profiles.default = delayProfile;
      indexer_config = indexerConfig 30;
      indexer_settings.data = multiLanguages [
        "1337x"
        "Internet Archive"
        "NZBFinder"
        "The Pirate Bay"
        "YTS"
      ];
      metadata = metadataOff [
        "MediaBrowserMetadata"
        "XbmcMetadata"
        "RoksboxMetadata"
        "WdtvMetadata"
      ];
      notifications = notifications {
        on_download = true;
        on_upgrade = true;
        on_movie_delete = true;
        on_movie_file_delete = true;
        on_movie_file_delete_for_upgrade = true;
        on_application_update = true;
      };
      download_clients = downloadClients {
        category = "movieCategory";
        categoryValue = "movies";
        prioritySuffix = "Movie";
        extraConfig.check_for_finished_download_interval = 1;
      };
    };

  lidarr.lidarr = app 8686 "lidarr" // {
    media_management = mediaManagement // {
      autoUnmonitorPreviouslyDownloadedTracks = false;
      createEmptyArtistFolders = false;
      watchLibraryForChanges = true;
      allowFingerprinting = "newFiles";
      # As it was: Lidarr has no custom formats here to rank repacks, so it keeps
      # preferring them itself.
      downloadPropersAndRepacks = "preferAndUpgrade";
      # Off since 2026-12-11: Lidarr writes tags into the files it imports, and on a
      # hardlink it would rewrite the seeding torrent's data too (phase 0 of the plan:
      # that is how tracks got truncated). Music is copied instead.
      copyUsingHardlinks = false;
    };
    # Lidarr's naming isn't in the TRaSH Guides: as it is, through the raw API fields.
    media_naming_api = {
      renameTracks = true;
      replaceIllegalCharacters = true;
      colonReplacementFormat = 4;
      standardTrackFormat = "{Album Title} ({Release Year})/{Artist Name} - {Album Title} - {track:00} - {Track Title}";
      multiDiscTrackFormat = "{Album Title} ({Release Year})/{Medium Format} {medium:00}/{Artist Name} - {Album Title} - {track:00} - {Track Title}";
      artistFolderFormat = "{Artist Name}";
    };
    ui_config = uiConfig // {
      expandAlbumByDefault = false;
      expandSingleByDefault = false;
      expandEPByDefault = false;
      expandBroadcastByDefault = false;
      expandOtherByDefault = false;
    };
    host_config = hostConfig;
    # The artists' metadata profiles, as they are. Lidarr's own "None" (artists followed
    # without their albums) can't be declared, since Configarr wants at least one type in
    # each list: it stays as Lidarr has it.
    metadata_profiles = [
      {
        name = "Standard";
        primary_types = [
          "Album"
          "EP"
        ];
        secondary_types = [ "Studio" ];
        release_statuses = [ "Official" ];
      }
      {
        name = "compilations included";
        primary_types = [ "Album" ];
        secondary_types = [
          "Studio"
          "Soundtrack"
          "Compilation"
        ];
        release_statuses = [ "Official" ];
      }
      {
        name = "Everything";
        primary_types = [
          "Album"
          "EP"
          "Single"
          "Broadcast"
          "Other"
        ];
        secondary_types = [
          "Studio"
          "Live"
          "Soundtrack"
          "Compilation"
        ];
        release_statuses = [ "Official" ];
      }
    ];
    delete_unmanaged_metadata_profiles = {
      enabled = true;
      ignore = [ "None" ];
    };
    root_folders = [
      {
        name = "music";
        path = "/data/media/music";
        metadata_profile = "Standard";
        quality_profile = "Any";
        monitor = "all";
        monitor_new_album = "all";
      }
    ];
    # Lidarr 3 lists protocols instead of the usenet/torrent flags.
    delay_profiles.default = {
      items = [
        {
          name = "Usenet";
          protocol = "UsenetDownloadProtocol";
          allowed = true;
          delay = 0;
        }
        {
          name = "Torrent";
          protocol = "TorrentDownloadProtocol";
          allowed = true;
          delay = 0;
        }
      ];
      bypassIfHighestQuality = true;
      bypassIfAboveCustomFormatScore = false;
      minimumCustomFormatScore = 0;
    };
    indexer_config = indexerConfig 15;
    notifications = notifications {
      on_upgrade = true;
      on_download_failure = true;
      on_import_failure = true;
      on_application_update = true;
    };
    download_clients = downloadClients {
      category = "musicCategory";
      categoryValue = "music";
      prioritySuffix = "Music";
      # Lidarr had it off for SABnzbd, unlike the other two.
      removeCompletedUsenet = false;
    };
  };

  # Prowlarr holds the indexers and pushes them to the apps (fullSync), so they are
  # declared here once. Everything not listed is deleted.
  prowlarr.prowlarr = app 9696 "prowlarr" // {
    sync_profiles = {
      data = [
        {
          name = "Standard";
          enable_rss = true;
          enable_automatic_search = true;
          enable_interactive_search = true;
          minimum_seeders = 0;
        }
      ];
      delete_unmanaged.enabled = true;
    };
    indexers = {
      data =
        map
          (
            indexer:
            {
              enable = true;
              priority = 25;
              sync_profile = "Standard";
            }
            // indexer
          )
          [
            {
              name = "1337x";
              definition = "1337x";
              fields.baseUrl = "https://1337x.to/";
            }
            {
              name = "Internet Archive";
              definition = "internetarchive";
              fields = {
                baseUrl = "https://archive.org/";
                "torrentBaseSettings.seedRatio" = 10;
                titleOnly = true;
                noMagnet = false;
                sort = 2;
                type = 1;
              };
            }
            {
              name = "NZBFinder";
              definition = "Newznab";
              fields = {
                baseUrl = "https://nzbfinder.ws";
                apiPath = "/api";
                # Written when the indexer is created; masked afterwards, and so kept.
                apiKey = secret "prowlarr/nzbfinder_api_key";
              };
            }
            {
              name = "The Pirate Bay";
              definition = "thepiratebay";
              fields = {
                baseUrl = "https://thehiddenbay.com/";
                apiurl = "apibay.org";
                top100 = 6;
              };
            }
            {
              name = "YTS";
              definition = "yts";
              fields = {
                baseUrl = "https://yts.mx/";
                apiurl = "movies-api.accel.li";
              };
            }
          ];
      delete_unmanaged.enabled = true;
    };
    # The apps Prowlarr syncs to, all in the same namespace.
    applications = {
      data =
        map
          (
            a:
            {
              name = a.type;
              inherit (a) type;
              sync_level = "fullSync";
            }
            // {
              fields = {
                prowlarrUrl = "http://localhost:9696";
                baseUrl = "http://localhost:${toString a.port}";
                apiKey = secret "${a.key}/api_key";
              }
              // a.fields;
            }
          )
          [
            {
              type = "Sonarr";
              key = "sonarr";
              port = 8989;
              fields = {
                syncCategories = [
                  5000
                  5010
                  5020
                  5030
                  5040
                  5045
                  5050
                ];
                animeSyncCategories = [ 5070 ];
              };
            }
            {
              type = "Radarr";
              key = "radarr";
              port = 7878;
              fields.syncCategories = [
                2000
                2010
                2020
                2030
                2040
                2045
                2050
                2060
                2070
                2080
              ];
            }
            {
              type = "Lidarr";
              key = "lidarr";
              port = 8686;
              fields.syncCategories = [
                3000
                3010
                3030
                3040
                3050
                3060
              ];
            }
          ];
      delete_unmanaged.enabled = true;
    };
    indexer_proxies.delete_unmanaged.enabled = true;
    host_config = hostConfig;
    notifications = notifications {
      on_health_issue = true;
      on_application_update = true;
    };
  };
}
