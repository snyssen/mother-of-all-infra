{ config, pkgs, ... }:
let
  composeFile = "${./.}/docker-compose.yaml";
  host = "social.${config.domains.main}";
  gatusPush = import ../monitoring/gatus-push.nix { inherit config pkgs; };
in
{
  # uid 999 is the redis image's own user. Same mode as the legacy role created it with.
  systemd.tmpfiles.rules = [
    "d /var/lib/app-data/sharkey/redis 0740 999 999 -"
  ];

  # Only the settings prod actually set; everything else is upstream's default. The
  # annotated original was the legacy role's templates/config/default.yml (in git history,
  # under ansible/roles/container_sharkey/).
  # Readable by uid 991, Sharkey's user inside its image, and nobody else.
  sops.templates."sharkey-default.yml" = {
    uid = 991;
    gid = 991;
    mode = "0400";
    content = ''
      # The instance's identity: every local actor, note and key is published under
      # this URL, and the rest of the fediverse knows them by it. Upstream's warning:
      # once the instance has started, never change it. It only ever runs here under
      # domains.main = snyssen.be, the instance's real name.
      url: https://${host}/
      port: 3000

      db:
        host: postgres
        port: 5432
        db: sharkey
        user: sharkey
        pass: "${config.sops.placeholder."compose-stacks/databases/postgres/passwords/sharkey"}"
      dbReplications: false

      redis:
        host: sharkey_redis
        port: 6379

      # Also fixed for the life of the instance, per upstream.
      id: aidx

      proxyBypassHosts:
        - api.deepl.com
        - api-free.deepl.com
        - www.recaptcha.net
        - hcaptcha.com
        - challenges.cloudflare.com
      proxyRemoteFiles: true
      signToActivityPubGet: true
      attachLdSignatureForRelays: true

      # Exceptions to upstream's refusal to fetch from private addresses. Prod's list
      # (internal_networks_cidr), translated to this host's ranges as in auth's
      # `internal` network: LAN, the whole Docker pool, and the tailnet.
      allowedPrivateNetworks:
        - "192.168.1.0/24"
        - "172.16.0.0/12"
        - "100.64.0.0/10"
    '';
  };

  sops.templates."compose-sharkey.env".content = ''
    SHARKEY_CONFIG_PATH=${config.sops.templates."sharkey-default.yml".path}
  '';

  # Public, no forwardAuth: other servers deliver to it, and accounts are Sharkey's own.
  reverseProxy.dynamicConfig.sharkey = ''
    http:
      routers:
        sharkey:
          rule: "Host(`${host}`)"
          entryPoints:
            - websecure
          service: sharkey
          tls:
            certResolver: le_main
      services:
        sharkey:
          loadBalancer:
            servers:
              - url: "http://sharkey:3000"
  '';

  compose-stacks.stacks.sharkey = {
    restartTriggers = [
      ../../data/databases.yaml
      config.sops.templates."sharkey-default.yml".content
    ];
    inherit composeFile;
    environmentFile = config.sops.templates."compose-sharkey.env".path;
    dockerNetworks = [
      "web"
      "db"
    ];
    # Must not start before its data is here, or it would initialise a new, empty
    # instance under the real name. During a restore the host-wide hold
    # (`restoreHold`, ../../restore-hold.nix) keeps it down until its data and database
    # are in (`backrest-restore sharkey`, then `postgres-restore ... sharkey`).
    extraAfter = [
      "mnt-bulk.mount"
      "reverse-proxy-dynamic-config.service"
      "sharkey-storage-dirs.service"
    ];
  };

  # Same shape as paperless-storage-dirs: /mnt/bulk subpaths can't go through ordinary
  # tmpfiles rules, which run before the NFS mount is up. Owner and mode as the legacy
  # role set them.
  systemd.services.sharkey-storage-dirs = {
    description = "Create /mnt/bulk directories the sharkey stack expects";
    after = [ "mnt-bulk.mount" ];
    requires = [ "mnt-bulk.mount" ];
    before = [ "compose-sharkey.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "sharkey-storage-dirs" ''
        set -euo pipefail
        install -d -m 0740 -o 991 -g 991 /mnt/bulk/sharkey/files
      '';
    };
  };

  sops.secrets."compose-stacks/sharkey/cache_clean_token".sopsFile = ../../data/sharkey.yaml;

  # Retention for remote media. Sharkey has no age-based cleanup, only the admin "clear
  # remote files cache" job, which turns every cached remote file (avatars included)
  # back into a link to its origin, served through the media proxy. Run monthly, the
  # cache never holds more than about a month of remote media; notes are untouched.
  #
  # Never delete from /mnt/bulk/sharkey/files by hand: the drive_file rows stay, and
  # every request for those files returns 500 (what happened in November 2026).
  #
  # The call only queues the job in Sharkey's Redis-backed queue, so a green heartbeat
  # means "queued", not "done"; the job resumes on its own if the stack restarts
  # mid-run. The token (an access token of the admin account, with only the admin
  # drive write permission) goes in on stdin, so it never shows in a process list.
  systemd.services.sharkey-clean-remote-files = {
    description = "Queue Sharkey's clean-remote-files job";
    after = [ "compose-sharkey.service" ];
    serviceConfig.Type = "oneshot";
    script = ''
      if printf 'Authorization: Bearer %s\n' \
           "$(cat ${config.sops.secrets."compose-stacks/sharkey/cache_clean_token".path})" \
         | ${pkgs.curl}/bin/curl -fsS -m 30 --retry 3 -o /dev/null -H @- \
             -H 'Content-Type: application/json' --data '{}' \
             https://${host}/api/admin/drive/clean-remote-files; then
        ${gatusPush} jobs_sharkey-remote-cache-clean true
      else
        ${gatusPush} jobs_sharkey-remote-cache-clean false
        exit 1
      fi
    '';
  };

  systemd.timers.sharkey-clean-remote-files = {
    description = "Monthly clean of Sharkey's remote files cache";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # The 1st at 04:00, clear of the 00:30 backups, which stop the stack.
      OnCalendar = "*-*-01 04:00:00";
      # A missed run should still happen: the call is cheap and the work is Sharkey's.
      Persistent = true;
    };
  };
}
