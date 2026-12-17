{
  lib,
  config,
  pkgs,
  ...
}:
let
  composeFile = "${./.}/docker-compose.yaml";

  # The Servarr apps whose API key is pinned from sops rather than generated into their
  # config.xml. Each reads <APP>__AUTH__APIKEY over config.xml (checked on the pinned
  # images, 2026-12-11), so the key is the same on every start and known to Nix, for
  # anything templated from it (Configarr, decluttarr, qbit_manage, exporters). The
  # values are the keys the apps had generated themselves, so the apps that hold them
  # in their own settings (Prowlarr, Bazarr, Lidify, Lidatube) keep working.
  # Bazarr isn't here: it has no such variable, and nothing needs its key.
  # Configarr's mode: true makes it only report what it would change. Set while a new
  # section of configarr-config.nix is being checked, then back to false.
  configarrDryRun = false;

  # The same for decluttarr: true makes it only log what it would remove.
  decluttarrTestRun = false;

  # qbit_manage's switch for everything that deletes (removing torrents past their share
  # limit, clearing orphaned files). Off, it still tags and groups torrents, which shows
  # what it would do. See qbit-manage-config.nix.
  qbitManageDeletes = true;
  qbitManageConfig = pkgs.writeText "qbit_manage.yml" (
    builtins.toJSON (import ./qbit-manage-config.nix { deletes = qbitManageDeletes; })
  );

  arrApps = [
    "sonarr"
    "radarr"
    "lidarr"
    "prowlarr"
  ];

  # qBittorrent's settings, installed like sabnzbd.ini (see
  # streaming-download-clients-config below): only what differs from its defaults. Key names as qBittorrent 5.3.1 writes them, checked by setting each
  # through its API and reading the file back (2026-12-11). Its listening port is left
  # out: gluetun sets it, with the interface, through qbittorrent-port.sh.
  qbittorrentConf = pkgs.writeText "qBittorrent.conf" ''
    [LegalNotice]
    Accepted=true

    [BitTorrent]
    # TRaSH Guides layout (https://trash-guides.info/File-and-Folder-Structure/): the
    # *arr apps mount the same /data, and each category has its directory below this.
    Session\DefaultSavePath=/data/torrent
    # Automatic torrent management for every new torrent: without it, qBittorrent saves
    # to the default path above and ignores the category's (categories.json), which is
    # how the first downloads after the switch landed in /data/torrent itself.
    Session\DisableAutoTMMByDefault=false
    # libtorrent 2 maps files into memory by default, which has a history of trouble
    # on network filesystems, and /data/torrent is NFS.
    Session\DiskIOType=Posix
    # Files deselected in a torrent go to an .unwanted folder. decluttarr turns this on
    # by itself on every start (for its remove_bad_files job), so it's set here too
    # rather than drifting.
    Session\UseUnwantedFolder=true
    # The tunnel only, from the start: until gluetun's up command runs, qBittorrent
    # has no interface to talk on rather than falling back to another one.
    Session\Interface=tun0
    Session\InterfaceName=tun0

    [Network]
    # No UPnP/NAT-PMP inside the tunnel: the port comes from ProtonVPN.
    PortForwardingEnabled=false

    [WebUI]
    Port=8090
    # No login, as Transmission had none: the UI is reached only through Traefik,
    # behind Authelia, and the clients that skip it share this network namespace.
    # Localhost covers those (the *arr apps, gluetun's port script); the whitelist
    # covers Traefik, from Docker's whole address pool, like the other trusted-proxy
    # lists in this repo, since the `web` network's subnet isn't pinned (checked: no
    # login from inside it, 403 from outside). qBittorrent still prints a temporary
    # admin password to its log on every start, as it does whenever none is set. It
    # opens nothing: every client that can reach the UI is already let in.
    LocalHostAuth=false
    AuthSubnetWhitelistEnabled=true
    AuthSubnetWhitelist=172.16.0.0/12
  '';

  # One category per *arr app, as the TRaSH Guides name them.
  qbittorrentCategories = pkgs.writeText "categories.json" (
    builtins.toJSON (
      lib.genAttrs [ "tv" "movies" "music" ] (category: {
        save_path = "/data/torrent/${category}";
      })
    )
  );
in
{
  imports = [ ./peertube.nix ];

  # Local (fast SSD) app-data dirs only — everything under /mnt/bulk is handled by
  # streaming-storage-dirs below instead, since ordinary tmpfiles rules run early in
  # boot (systemd-tmpfiles-setup.service), before the NFS mount backing /mnt/bulk is
  # necessarily up. Owners/modes carried over from the legacy Ansible role's file task
  # (33 = www-data-equivalent PUID used by these images; group 100 = this host's real
  # "users" gid, standing in for the legacy role's `ansible_user_gid`).
  systemd.tmpfiles.rules = [
    "d /var/lib/app-data/jellyfin/data 0750 33 100 -"
    "d /var/lib/app-data/jellyfin/config 0750 33 100 -"
    "d /var/lib/app-data/jellyfin/cache 0750 33 100 -"
    "d /var/lib/app-data/jellyfin/logs 0750 33 100 -"
    "d /var/lib/app-data/audiobookshelf/config 0750 33 100 -"
    "d /var/lib/app-data/audiobookshelf/metadata 0750 33 100 -"
    "d /var/lib/app-data/sonarr/config 0774 33 100 -"
    "d /var/lib/app-data/radarr/config 0774 33 100 -"
    "d /var/lib/app-data/lidarr/config 0774 33 100 -"
    "d /var/lib/app-data/prowlarr/config 0774 33 100 -"
    "d /var/lib/app-data/bazarr/config 0774 33 100 -"
    "d /var/lib/app-data/pinchflat/config 0774 33 100 -"
    "d /var/lib/app-data/lidatube/config 0774 33 100 -"
    "d /var/lib/app-data/lidify/config 0774 33 100 -"
    "d /var/lib/app-data/peertube/config 0750 999 999 -"
    "d /var/lib/app-data/peertube/redis 0750 999 999 -"
    "d /var/lib/app-data/gluetun 0700 0 0 -"
    "d /var/lib/app-data/qbittorrent/config 0750 33 100 -"
    "d /var/lib/app-data/qbittorrent/config/qBittorrent 0750 33 100 -"
    "d /var/lib/app-data/configarr/repos 0750 0 0 -"
    "d /var/lib/app-data/qbit_manage 0750 33 100 -"
  ];

  sops.secrets = {
    "compose-stacks/streaming/vpn/wireguard_private_key" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/vpn/control_server_api_key" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/peertube/secret" = {
      sopsFile = ../../data/streaming.yaml;
    };
    # root's password, the local fallback login for when Authelia is down. PeerTube uses
    # it only when it creates root, on its first start; without it, it generates one
    # and prints it to its log, which ends up in Loki.
    "compose-stacks/streaming/peertube/root_password" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/peertube/oidc/client_id" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/peertube/oidc/client_secret" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/peertube/oidc/client_secret_hash" = {
      sopsFile = ../../data/streaming.yaml;
    };
    # Authelia's side of Audiobookshelf's OIDC client only. Audiobookshelf itself keeps
    # its OIDC settings in its own database (Settings → Authentication; nothing reads
    # them from the environment), restored with streaming-config — so the plaintext
    # `.../audiobookshelf/oidc/client_secret` sits in the sops file undeclared, kept
    # only so it can be re-entered there if that database is ever lost.
    "compose-stacks/streaming/audiobookshelf/oidc/client_id" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/audiobookshelf/oidc/client_secret_hash" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/usenet/server/host" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/usenet/server/port" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/usenet/server/user" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/usenet/server/password" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/usenet/api_key" = {
      sopsFile = ../../data/streaming.yaml;
    };
    "compose-stacks/streaming/usenet/nzb_key" = {
      sopsFile = ../../data/streaming.yaml;
    };
    # Prowlarr's Usenet indexer, for Configarr (configarr-config.nix).
    "compose-stacks/streaming/prowlarr/nzbfinder_api_key" = {
      sopsFile = ../../data/streaming.yaml;
    };
  }
  // lib.genAttrs (map (app: "compose-stacks/streaming/${app}/api_key") arrApps) (_: {
    sopsFile = ../../data/streaming.yaml;
  });

  # All six values (plus the Postgres passwords and smtp/* referenced below) are
  # carried over unchanged from the legacy Ansible Vault rather than rotated — same
  # rationale as ntfy: reusing the WireGuard key keeps the same VPN identity/forwarded
  # port with the provider, and reusing the OIDC client secret means Authelia's client
  # entry (see auth/authelia-configuration.nix) and PeerTube's plugin config agree
  # without needing to regenerate/re-hash anything here.
  #
  # PEERTUBE_ADMIN_EMAIL is the email PeerTube gives `root` when it creates it, on its
  # first start, and where its contact form sends mail. It must not be the email of
  # anyone who logs in through Authelia: PeerTube matches an SSO login to an existing
  # account by username or email, and when that account is a local one, such as root,
  # it checks a password instead, so the login fails with "Incorrect username or
  # password". Changing it later does not change root's email, which is edited in the
  # admin UI.
  #
  # PeerTube's plugins are not configured here: no env var reaches them. See
  # peertube.nix.
  sops.templates."compose-streaming.env".content = ''
    JELLYFIN_PublishedServerUrl=https://streaming.${config.domains.main}
    JELLYFIN_RENDER_GID=${toString config.users.groups.render.gid}

    WIREGUARD_PRIVATE_KEY=${
      config.sops.placeholder."compose-stacks/streaming/vpn/wireguard_private_key"
    }
    HTTP_CONTROL_SERVER_AUTH_DEFAULT_ROLE={"auth":"apikey","apikey":"${
      config.sops.placeholder."compose-stacks/streaming/vpn/control_server_api_key"
    }"}

    PEERTUBE_DB_PASSWORD=${
      config.sops.placeholder."compose-stacks/databases/postgres/passwords/peertube"
    }
    PEERTUBE_WEBSERVER_HOSTNAME=peertube.${config.domains.main}
    PEERTUBE_SECRET=${config.sops.placeholder."compose-stacks/streaming/peertube/secret"}
    PEERTUBE_SMTP_HOSTNAME=${config.sops.placeholder."smtp/host"}
    PEERTUBE_SMTP_PORT=${config.sops.placeholder."smtp/port"}
    PEERTUBE_SMTP_USERNAME=${config.sops.placeholder."smtp/user"}
    PEERTUBE_SMTP_PASSWORD=${config.sops.placeholder."smtp/password"}
    PEERTUBE_SMTP_FROM=${config.sops.placeholder."smtp/from"}
    PEERTUBE_ADMIN_EMAIL=peertube-root@${config.domains.main}
    PT_INITIAL_ROOT_PASSWORD=${
      config.sops.placeholder."compose-stacks/streaming/peertube/root_password"
    }

    POSTGRES_PASSWORD=${config.sops.placeholder."compose-stacks/databases/postgres/passwords/audiomuse"}

    ${lib.concatMapStrings (app: ''
      ${lib.toUpper app}__AUTH__APIKEY=${
        config.sops.placeholder."compose-stacks/streaming/${app}/api_key"
      }
    '') arrApps}

    CONFIGARR_CONFIG_PATH=${config.sops.templates."configarr.yml".path}
    DECLUTTARR_CONFIG_PATH=${config.sops.templates."decluttarr.yaml".path}
  '';

  sops.templates."sabnzbd.ini".content = import ./sabnzbd-config.nix { inherit config; };
  sops.templates."configarr.yml".content = import ./configarr-config.nix { inherit config; };
  sops.templates."decluttarr.yaml".content = import ./decluttarr-config.nix {
    inherit config;
    testRun = decluttarrTestRun;
  };

  # The download clients keep their settings in a file they rewrite on shutdown, in a
  # /config that also holds their state (queue, resume files), so the files can't be
  # mounted read-only. They are copied in instead, before every start of the stack, as
  # the legacy role's template task did for sabnzbd.ini. PartOf ties this to the stack:
  # restarting compose-streaming stops the clients (which save their files) before this
  # runs again, so the repo's version always wins over edits made in the web UIs.
  systemd.services.streaming-download-clients-config = {
    description = "Install the streaming download clients' configuration";
    after = [ "streaming-storage-dirs.service" ];
    # Wants, not Requires: storage-dirs Requires mnt-bulk.mount, so through the
    # requiredBy below, Requires= here turns any unmount of /mnt/bulk (an automount
    # idle timeout, as once set in modules/nixos/nfs-mounts.nix, a manual umount, a
    # remount for new options) into a stop of the whole stack that nothing restarts.
    # Starting the stack still pulls storage-dirs (and with it the mount) in.
    wants = [ "streaming-storage-dirs.service" ];
    before = [ "compose-streaming.service" ];
    requiredBy = [ "compose-streaming.service" ];
    partOf = [ "compose-streaming.service" ];
    restartTriggers = [
      config.sops.templates."sabnzbd.ini".content
      qbittorrentConf
      qbittorrentCategories
      qbitManageConfig
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "streaming-download-clients-config" ''
        set -euo pipefail
        install -m 0600 -o 33 -g 100 ${
          config.sops.templates."sabnzbd.ini".path
        } /mnt/bulk/usenet/sabnzbd.ini
        install -m 0600 -o 33 -g 100 ${qbittorrentConf} \
          /var/lib/app-data/qbittorrent/config/qBittorrent/qBittorrent.conf
        install -m 0600 -o 33 -g 100 ${qbittorrentCategories} \
          /var/lib/app-data/qbittorrent/config/qBittorrent/categories.json
        install -m 0600 -o 33 -g 100 ${qbitManageConfig} /var/lib/app-data/qbit_manage/config.yml
      '';
    };
  };

  # /mnt/bulk subpaths can't go through ordinary tmpfiles rules (see the comment
  # above) — this unit creates them after the NFS mount is actually up, mirroring the
  # same "prep, then let the stack start" shape as reverse-proxy-dynamic-config and
  # crowdsec-machine-bootstrap elsewhere in this migration. Owners/modes match the
  # legacy Ansible file task exactly (peertube's media dir alone uses uid/gid 999, its
  # own container's user).
  systemd.services.streaming-storage-dirs = {
    description = "Create /mnt/bulk directories the streaming stack expects";
    after = [ "mnt-bulk.mount" ];
    requires = [ "mnt-bulk.mount" ];
    before = [ "compose-streaming.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "streaming-storage-dirs" ''
        set -euo pipefail
        install -d -m 0774 -o 33 -g 100 \
          /mnt/bulk/streaming/media/movies \
          /mnt/bulk/streaming/media/tv \
          /mnt/bulk/streaming/media/music \
          /mnt/bulk/streaming/media/music_vi \
          /mnt/bulk/streaming/media/audiobooks \
          /mnt/bulk/streaming/media/audiobooks_vi \
          /mnt/bulk/streaming/media/podcasts \
          /mnt/bulk/streaming/media/podcasts_vi \
          /mnt/bulk/streaming/media/books
        install -d -m 0750 -o 33 -g 100 \
          /mnt/bulk/streaming/torrent \
          /mnt/bulk/usenet \
          /mnt/bulk/streaming/usenet
        install -d -m 0750 -o 999 -g 999 \
          /mnt/bulk/streaming/peertube/data
      '';
    };
  };

  # Authelia-gated: the download clients and *arr apps (matching the legacy
  # `authelia@docker` middleware). Jellyfin/audiobookshelf/peertube/audiomuse have
  # their own auth and stay ungated, matching the legacy setup. lidatube/lidify were
  # also authelia-gated in the legacy setup (no auth of their own).
  #
  # qbittorrent/usenet/sonarr/radarr/lidarr/prowlarr/bazarr/pinchflat all share the `vpn`
  # container's network namespace (network_mode: service:vpn in docker-compose.yaml),
  # so their services all route to the `vpn` hostname on their respective ports —
  # matching how the legacy Traefik labels were literally attached to the `vpn`
  # container.
  #
  # No jellyfin-discovery UDP entrypoint (legacy had one for LAN auto-discovery,
  # port 7359) — this migration already deliberately dropped the `lan` network and
  # LAN-broadcast discovery for other stacks (see the Architecture Decisions table in
  # the migration plan doc); a VM behind Traefik/NAT can't usefully answer LAN
  # broadcast discovery anyway. Clients need the server URL entered manually.
  reverseProxy.dynamicConfig.streaming = ''
    http:
      routers:
        jellyfin:
          rule: "Host(`streaming.${config.domains.main}`) && !Path(`/metrics`)"
          entryPoints:
            - websecure
          service: jellyfin
          middlewares:
            - jellyfin-headers
          tls:
            certResolver: le_main
        audiobookshelf:
          rule: "Host(`audiobooks.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: audiobookshelf
          tls:
            certResolver: le_main
        lidatube:
          rule: "Host(`lidatube.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: lidatube
          middlewares:
            - authelia
          tls:
            certResolver: le_main
        lidify:
          rule: "Host(`lidify.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: lidify
          middlewares:
            - authelia
          tls:
            certResolver: le_main
        peertube:
          rule: "Host(`peertube.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: peertube
          tls:
            certResolver: le_main
        audiomuse:
          rule: "Host(`audiomuse.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: audiomuse
          tls:
            certResolver: le_main
        torrent:
          rule: "Host(`torrent.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: torrent
          middlewares:
            - authelia
          tls:
            certResolver: le_main
        usenet:
          rule: "Host(`usenet.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: usenet
          middlewares:
            - authelia
          tls:
            certResolver: le_main
        pinchflat:
          rule: "Host(`yt.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: pinchflat
          middlewares:
            - authelia
          tls:
            certResolver: le_main
        sonarr:
          rule: "Host(`sonarr.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: sonarr
          middlewares:
            - authelia
          tls:
            certResolver: le_main
        radarr:
          rule: "Host(`radarr.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: radarr
          middlewares:
            - authelia
          tls:
            certResolver: le_main
        lidarr:
          rule: "Host(`lidarr.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: lidarr
          middlewares:
            - authelia
          tls:
            certResolver: le_main
        prowlarr:
          rule: "Host(`prowlarr.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: prowlarr
          middlewares:
            - authelia
          tls:
            certResolver: le_main
        bazarr:
          rule: "Host(`bazarr.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: bazarr
          middlewares:
            - authelia
          tls:
            certResolver: le_main
      services:
        jellyfin:
          loadBalancer:
            servers:
              - url: "http://jellyfin:8096"
        audiobookshelf:
          loadBalancer:
            servers:
              - url: "http://audiobookshelf:80"
        lidatube:
          loadBalancer:
            servers:
              - url: "http://lidatube:5000"
        lidify:
          loadBalancer:
            servers:
              - url: "http://lidify:5000"
        peertube:
          loadBalancer:
            servers:
              - url: "http://peertube:9000"
        audiomuse:
          loadBalancer:
            servers:
              - url: "http://audiomuse_web:8000"
        torrent:
          loadBalancer:
            servers:
              - url: "http://vpn:8090"
        usenet:
          loadBalancer:
            servers:
              - url: "http://vpn:8080"
        pinchflat:
          loadBalancer:
            servers:
              - url: "http://vpn:8945"
        sonarr:
          loadBalancer:
            servers:
              - url: "http://vpn:8989"
        radarr:
          loadBalancer:
            servers:
              - url: "http://vpn:7878"
        lidarr:
          loadBalancer:
            servers:
              - url: "http://vpn:8686"
        prowlarr:
          loadBalancer:
            servers:
              - url: "http://vpn:9696"
        bazarr:
          loadBalancer:
            servers:
              - url: "http://vpn:6767"
      middlewares:
        # Trimmed from the legacy label set: sslRedirect/sslHost/sslForceHost dropped
        # as both deprecated-then-removed in Traefik v3 and redundant (the `web`
        # entrypoint already redirects to `websecure` globally — see reverse-proxy's
        # own docker-compose.yaml). The rest (STS + basic hardening headers, plus the
        # noindex robots tag from Jellyfin's own Traefik docs) are still valid v3
        # headers middleware fields.
        jellyfin-headers:
          headers:
            customResponseHeaders:
              X-Robots-Tag: noindex,nofollow,nosnippet,noarchive,notranslate,noimageindex
            stsSeconds: 315360000
            stsIncludeSubdomains: true
            stsPreload: true
            forceSTSHeader: true
            frameDeny: true
            contentTypeNosniff: true
            browserXssFilter: true
            customFrameOptionsValue: "allow-from https://streaming.${config.domains.main}"
  '';

  # Applies configarr-config.nix to the *arr apps, through the profile-only `configarr`
  # service in docker-compose.yaml. Part of the stack: it runs on every start or restart
  # of compose-streaming, once the apps answer, and again whenever its config or mode
  # changes. A run that fails fails the unit, and with it the deploy, which is the point:
  # a setting that didn't apply shouldn't go unnoticed. Its diff report goes to the
  # journal, with secrets redacted.
  systemd.services.configarr = {
    description = "Apply the *arr apps' declared settings (Configarr)";
    after = [ "compose-streaming.service" ];
    wantedBy = [ "compose-streaming.service" ];
    partOf = [ "compose-streaming.service" ];
    restartTriggers = [
      config.sops.templates."configarr.yml".content
      (lib.boolToString configarrDryRun)
    ];
    environment.DRY_RUN = lib.boolToString configarrDryRun;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # For the compose file's own interpolation (CONFIGARR_CONFIG_PATH and the rest).
      EnvironmentFile = config.sops.templates."compose-streaming.env".path;
      TimeoutStartSec = "10min";
      ExecStart = pkgs.writeShellScript "configarr" ''
        set -euo pipefail
        compose() {
          ${pkgs.docker}/bin/docker compose --project-name streaming -f ${composeFile} "$@"
        }
        # compose-streaming is up as soon as the containers are started; the apps take
        # a while longer to answer. Ask each one through the vpn container, whose
        # namespace they share, for up to 5 minutes.
        # The *arr apps' /ping needs no key; qBittorrent's version needs no login from
        # localhost.
        for url in 8989/ping 7878/ping 8686/ping 9696/ping 8090/api/v2/app/version; do
          for i in {1..60}; do
            compose exec -T vpn wget -q -O /dev/null "http://localhost:$url" && break
            if [ "$i" -eq 60 ]; then
              echo "nothing answers at localhost:$url after 5 minutes" >&2
              exit 1
            fi
            ${pkgs.coreutils}/bin/sleep 5
          done
        done
        compose run --rm configarr
      '';
    };
  };

  compose-stacks.stacks.streaming = {
    restartTriggers = [
      ../../data/streaming.yaml
      ../../data/databases.yaml
      ../../data/common.yaml
      config.sops.templates."compose-streaming.env".content
      config.sops.templates."sabnzbd.ini".content
      # decluttarr reads its config only at start.
      config.sops.templates."decluttarr.yaml".content
      qbittorrentConf
      qbittorrentCategories
      qbitManageConfig
      ./qbittorrent-port.sh
    ];
    inherit composeFile;
    environmentFile = config.sops.templates."compose-streaming.env".path;
    dockerNetworks = [
      "web"
      "monitoring"
      "ldap"
      "db"
    ];
    extraAfter = [
      "reverse-proxy-dynamic-config.service"
      "mnt-bulk.mount"
      "streaming-storage-dirs.service"
      "streaming-download-clients-config.service"
    ];
    # Must not start before the media is here: the *arr apps would treat an empty
    # library as "everything was deleted". During a restore the host-wide hold
    # (`restoreHold`, ../../restore-hold.nix) keeps it down until the media is back.
  };
}
