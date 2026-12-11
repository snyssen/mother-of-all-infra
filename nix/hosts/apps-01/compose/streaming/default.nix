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
  arrApps = [
    "sonarr"
    "radarr"
    "lidarr"
    "prowlarr"
  ];

  # Transmission's settings.json, installed like sabnzbd.ini (see
  # streaming-download-clients-config below). Only what differs from Transmission's
  # defaults: it fills in the rest, and writes the full file back on shutdown.
  transmissionSettings = pkgs.writeText "transmission-settings.json" (
    builtins.toJSON {
      # TRaSH Guides layout (https://trash-guides.info/File-and-Folder-Structure/): the *arr
      # apps mount the same /data, and add their category (movies, tv, music) below it.
      download-dir = "/data/torrent";
      incomplete-dir-enabled = false;
      # Group-writable, so anything in group 100 can manage the files too.
      umask = "002";
      # Reached only through Traefik, behind Authelia, or by the *arr apps sharing the
      # vpn container's network: no RPC login, as on prod.
      rpc-authentication-required = false;
      rpc-whitelist-enabled = false;
      rpc-host-whitelist-enabled = true;
      rpc-host-whitelist = "torrent.${config.domains.main}";
      # No UPnP/NAT-PMP to speak to from inside the VPN tunnel. The peer port comes
      # from ProtonVPN through gluetun instead, set at runtime by transmission-peer-port.
      port-forwarding-enabled = false;
    }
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
  '';

  sops.templates."sabnzbd.ini".content = import ./sabnzbd-config.nix { inherit config; };

  # Both download clients keep their settings in a file they rewrite on shutdown, in a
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
    restartTriggers = [ config.sops.templates."sabnzbd.ini".content ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "streaming-download-clients-config" ''
        set -euo pipefail
        install -m 0600 -o 33 -g 100 ${
          config.sops.templates."sabnzbd.ini".path
        } /mnt/bulk/usenet/sabnzbd.ini
        install -m 0600 -o 33 -g 100 ${transmissionSettings} /mnt/bulk/torrent/settings.json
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
          /mnt/bulk/torrent \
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
  # torrent/usenet/sonarr/radarr/lidarr/prowlarr/bazarr/pinchflat all share the `vpn`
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
              - url: "http://vpn:9091"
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

  # ProtonVPN forwards one port to the vpn container (VPN_PORT_FORWARDING), chosen by
  # the provider and liable to change whenever gluetun reconnects. Transmission has to
  # listen on, and announce, that exact port for peers to reach it. gluetun writes the
  # port to a file; this copies it into Transmission through transmission-remote, which
  # the image ships. Setting it is idempotent, so a timer keeps the two in step without
  # tracking changes. Done from the host because gluetun's own up-command can't do
  # Transmission's RPC session handshake with the tools in its image.
  systemd.services.transmission-peer-port = {
    description = "Point Transmission's peer port at the port ProtonVPN forwards";
    after = [ "compose-streaming.service" ];
    serviceConfig = {
      Type = "oneshot";
      # Covers the wait for gluetun's port below, with some margin.
      TimeoutStartSec = "4min";
      ExecCondition = pkgs.writeShellScript "transmission-peer-port-condition" ''
        ${pkgs.docker}/bin/docker compose --project-name streaming -f ${composeFile} \
          ps --status running --services | ${pkgs.gnugrep}/bin/grep -qx torrent
      '';
      ExecStart = pkgs.writeShellScript "transmission-peer-port" ''
        set -euo pipefail
        compose() {
          ${pkgs.docker}/bin/docker compose --project-name streaming -f ${composeFile} "$@"
        }
        # gluetun clears the file when it stops and rewrites it only once ProtonVPN has
        # forwarded a port, so it is missing for a while after the vpn container is
        # recreated. That is exactly when this tends to run on a deploy: the start
        # job queues behind compose-streaming's reload (After=) and fires as soon as
        # the reload ends. Wait for the port instead of failing the switch.
        port=""
        for _ in {1..36}; do
          port="$(compose exec -T vpn cat /tmp/gluetun/forwarded_port 2>/dev/null || true)"
          [[ "$port" =~ ^[0-9]+$ ]] && break
          ${pkgs.coreutils}/bin/sleep 5
        done
        if ! [[ "$port" =~ ^[0-9]+$ ]]; then
          echo "gluetun has no forwarded port after 3 minutes" >&2
          exit 1
        fi
        compose exec -T torrent transmission-remote localhost:9091 --port "$port"
        echo "Transmission peer port set to $port"
      '';
    };
  };

  systemd.timers.transmission-peer-port = {
    description = "Keep Transmission's peer port on the forwarded port";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "3min";
      OnUnitActiveSec = "5min";
    };
  };

  compose-stacks.stacks.streaming = {
    restartTriggers = [
      ../../data/streaming.yaml
      ../../data/databases.yaml
      ../../data/common.yaml
      config.sops.templates."compose-streaming.env".content
      config.sops.templates."sabnzbd.ini".content
      transmissionSettings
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
