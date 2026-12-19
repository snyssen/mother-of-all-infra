{ config, pkgs, ... }:
let
  # Copy the whole directory so the compose file's ./gickup.yml mount resolves.
  composeFile = "${./.}/docker-compose.yaml";
  compose = "${pkgs.docker}/bin/docker compose --project-name forgejo -f ${composeFile}";
  domain = "git.${config.domains.main}";

  # The local admin, and the namespace the GitHub mirrors are created in (gickup.yml's
  # destination `user`). Named like the Authelia account so the first OIDC login links
  # to it (ACCOUNT_LINKING=auto in docker-compose.yaml).
  adminUser = "snyssen";

  # Pinned per the uid policy in docs/plans/rootless-containers.md: one uid per container
  # that owns data, never 0 or 1000, outside NixOS's auto-allocated range. They must
  # match the `user:` lines in docker-compose.yaml.
  forgejoId = 2000;
  gickupId = 2001;

  gatusPush = import ../monitoring/gatus-push.nix { inherit config pkgs; };
in
{
  users.users.forgejo = {
    uid = forgejoId;
    group = "forgejo";
    isSystemUser = true;
  };
  users.groups.forgejo.gid = forgejoId;
  users.users.forgejo-gickup = {
    uid = gickupId;
    group = "forgejo-gickup";
    isSystemUser = true;
  };
  users.groups.forgejo-gickup.gid = gickupId;

  # Local (fast SSD) app-data: repositories are small next to the media on /mnt/bulk,
  # and keeping them here spares the stack a dependency on the NFS mount.
  systemd.tmpfiles.rules = [
    "d /var/lib/app-data/forgejo 0750 forgejo forgejo -"
    # Holds the Forgejo API token forgejo-bootstrap generates for gickup.
    "d /var/lib/app-data/forgejo-gickup 0700 forgejo-gickup forgejo-gickup -"
  ];

  sops.secrets = {
    "compose-stacks/forgejo/secret_key" = {
      sopsFile = ../../data/forgejo.yaml;
    };
    # The break-glass login for when Authelia is down. Same account as the OIDC one.
    "compose-stacks/forgejo/admin/password" = {
      sopsFile = ../../data/forgejo.yaml;
    };
    "compose-stacks/forgejo/oidc/client_id" = {
      sopsFile = ../../data/forgejo.yaml;
    };
    "compose-stacks/forgejo/oidc/client_secret" = {
      sopsFile = ../../data/forgejo.yaml;
    };
    # Hashed, for Authelia's own client config — same plaintext/hash split as every
    # other OIDC client on this host.
    "compose-stacks/forgejo/oidc/client_secret_hash" = {
      sopsFile = ../../data/forgejo.yaml;
    };
    # A fine-grained GitHub token (resource owner snyssen, all repositories, contents
    # and metadata read-only). Bind-mounted into the gickup container, which runs as
    # forgejo-gickup.
    "compose-stacks/forgejo/github_token" = {
      sopsFile = ../../data/forgejo.yaml;
      owner = "forgejo-gickup";
      mode = "0400";
    };
  };

  sops.templates."compose-forgejo.env".content = ''
    FORGEJO_DOMAIN=${domain}
    FORGEJO_ROOT_URL=https://${domain}/
    FORGEJO_SECRET_KEY=${config.sops.placeholder."compose-stacks/forgejo/secret_key"}
    FORGEJO_DB_PASSWORD=${config.sops.placeholder."compose-stacks/databases/postgres/passwords/forgejo"}
    SMTP_HOST=${config.sops.placeholder."smtp/host"}
    SMTP_PORT=${config.sops.placeholder."smtp/port"}
    SMTP_USER=${config.sops.placeholder."smtp/user"}
    SMTP_PASSWORD=${config.sops.placeholder."smtp/password"}
    SMTP_FROM=${config.sops.placeholder."smtp/from"}
    GICKUP_GITHUB_TOKEN_FILE=${config.sops.secrets."compose-stacks/forgejo/github_token".path}
  '';

  # LAN and tailnet only: `git.` is not in ingress's proxiedWebServices, and nothing
  # forwards port 2222 from outside.
  #
  # No forwardAuth: Forgejo is the OIDC relying party itself, like pgAdmin, and git
  # clients over HTTPS (tokens, basic auth) could not get through Authelia anyway.
  #
  # SSH goes through Traefik's `forgejo-ssh` entrypoint (reverse-proxy stack), which
  # keeps that stack's compose file the one list of open ports. The serversTransport
  # adds a PROXY protocol v2 header, so Forgejo sees the client's address rather than
  # Traefik's; it pairs with SSH_SERVER_USE_PROXY_PROTOCOL in docker-compose.yaml.
  reverseProxy.dynamicConfig.forgejo = ''
    http:
      routers:
        forgejo:
          rule: "Host(`${domain}`)"
          entryPoints:
            - websecure
          service: forgejo
          tls:
            certResolver: le_main
      services:
        forgejo:
          loadBalancer:
            servers:
              - url: "http://forgejo:3000"
    tcp:
      routers:
        forgejo-ssh:
          rule: "HostSNI(`*`)"
          entryPoints:
            - forgejo-ssh
          service: forgejo-ssh
      services:
        forgejo-ssh:
          loadBalancer:
            serversTransport: forgejo-ssh
            servers:
              - address: "forgejo:2222"
      serversTransports:
        forgejo-ssh:
          proxyProtocol:
            version: 2
  '';

  compose-stacks.stacks.forgejo = {
    restartTriggers = [
      ../../data/forgejo.yaml
      ../../data/databases.yaml
      # The smtp/* secrets.
      ../../data/common.yaml
      config.sops.templates."compose-forgejo.env".content
    ];
    inherit composeFile;
    environmentFile = config.sops.templates."compose-forgejo.env".path;
    dockerNetworks = [
      "web"
      "db"
    ];
    extraAfter = [ "reverse-proxy-dynamic-config.service" ];
  };

  # What Forgejo can only be told through its CLI, reconciled on every boot and whenever
  # forgejo.yaml changes. Same shape as auth-lldap-bootstrap. Each step is idempotent:
  #
  # 1. the local admin, created once from sops (the password is not reset afterwards,
  #    so a change made in the UI sticks);
  # 2. the `authelia` OIDC auth source, added or updated to match the sops client. Group
  #    `sysadmin` gets Forgejo admin; Authelia's sysadmin_policy already keeps everyone
  #    else out;
  # 3. gickup's API token, generated once into /var/lib/app-data/forgejo-gickup (Forgejo
  #    cannot import a token made elsewhere). Delete the file to get a fresh one; the
  #    timestamped name keeps it from clashing with the previous token, which can then
  #    be revoked in the admin's Settings -> Applications.
  #
  # Secrets go to the container through `exec -e NAME` (the value comes from this
  # script's environment) rather than on the host's command line. Inside the container
  # they still reach the forgejo CLI's arguments, for the few seconds it runs.
  systemd.services.forgejo-bootstrap = {
    description = "Reconcile Forgejo's admin user, Authelia auth source and gickup token";
    restartTriggers = [ ../../data/forgejo.yaml ];
    after = [ "compose-forgejo.service" ];
    requires = [ "compose-forgejo.service" ];
    wantedBy = [ "multi-user.target" ];
    # Retried, because a deploy that restarts Authelia along with Forgejo races it:
    # setting up the auth source fetches Authelia's discovery URL, which returns 502
    # until Authelia is back (seen on the NixOS 26.11 switch, where it was ~10 s).
    # Every step above is idempotent, so running the script again is harmless.
    # 6 attempts, 20 s apart, fit well inside the 10-minute window, so the start
    # limit never cuts the retries short.
    unitConfig = {
      StartLimitIntervalSec = 600;
      StartLimitBurst = 6;
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = 20;
      # Compose interpolates the whole file on every command, so without the stack's
      # variables it warns about each one (see forgejo-gickup, where it is fatal).
      EnvironmentFile = config.sops.templates."compose-forgejo.env".path;
      ExecStart = pkgs.writeShellScript "forgejo-bootstrap" ''
        set -euo pipefail
        fj() { ${compose} exec -T "$@"; }

        ready=0
        for _ in $(seq 1 60); do
          if fj forgejo forgejo admin user list >/dev/null 2>&1; then
            ready=1
            break
          fi
          sleep 2
        done
        if [ "$ready" != 1 ]; then
          echo "forgejo did not become ready" >&2
          exit 1
        fi

        # Captured first: `grep -q` exiting early would SIGPIPE awk and, under
        # pipefail, read as "no such admin".
        admins="$(fj forgejo forgejo admin user list --admin | ${pkgs.gawk}/bin/awk 'NR > 1 { print $2 }')"
        if ! printf '%s\n' "$admins" | ${pkgs.gnugrep}/bin/grep -qx ${adminUser}; then
          echo "creating admin user ${adminUser}"
          FJ_PASSWORD="$(cat ${config.sops.secrets."compose-stacks/forgejo/admin/password".path})"
          FJ_EMAIL="$(cat ${config.sops.secrets."smtp/to".path})"
          export FJ_PASSWORD FJ_EMAIL
          fj -e FJ_PASSWORD -e FJ_EMAIL forgejo sh -c \
            'forgejo admin user create --admin --username ${adminUser} --email "$FJ_EMAIL" --password "$FJ_PASSWORD" --must-change-password=false'
        fi

        FJ_OIDC_KEY="$(cat ${config.sops.secrets."compose-stacks/forgejo/oidc/client_id".path})"
        FJ_OIDC_SECRET="$(cat ${config.sops.secrets."compose-stacks/forgejo/oidc/client_secret".path})"
        export FJ_OIDC_KEY FJ_OIDC_SECRET
        oauth_args='--name authelia --provider openidConnect --key "$FJ_OIDC_KEY" --secret "$FJ_OIDC_SECRET"'
        oauth_args="$oauth_args --auto-discover-url https://auth.${config.domains.main}/.well-known/openid-configuration"
        oauth_args="$oauth_args --scopes email --scopes profile --scopes groups"
        oauth_args="$oauth_args --group-claim-name groups --admin-group sysadmin"
        source_id="$(fj forgejo forgejo admin auth list | ${pkgs.gawk}/bin/awk '$2 == "authelia" { print $1 }')"
        if [ -z "$source_id" ]; then
          echo "adding the authelia auth source"
          fj -e FJ_OIDC_KEY -e FJ_OIDC_SECRET forgejo sh -c "forgejo admin auth add-oauth $oauth_args"
        else
          fj -e FJ_OIDC_KEY -e FJ_OIDC_SECRET forgejo sh -c "forgejo admin auth update-oauth --id $source_id $oauth_args"
        fi

        token_file=/var/lib/app-data/forgejo-gickup/token
        if [ ! -s "$token_file" ]; then
          echo "generating gickup's API token"
          token="$(fj forgejo forgejo admin user generate-access-token \
            --username ${adminUser} --token-name "gickup-$(date +%Y%m%d%H%M%S)" \
            --scopes write:repository,read:user --raw)"
          umask 077
          printf '%s\n' "$token" > "$token_file.tmp"
          chown ${toString gickupId}:${toString gickupId} "$token_file.tmp"
          chmod 0400 "$token_file.tmp"
          mv "$token_file.tmp" "$token_file"
        fi
      '';
    };
  };

  # Daily gickup run: creates mirrors for new GitHub repos and syncs the others (see
  # gickup.yml). The mirrors also sync themselves every 8 hours, so a failed run only
  # delays new repos; Gatus's `jobs_forgejo-github-mirror` heartbeat is what notices.
  #
  # ExecCondition, as nextcloud-cron: an exit status of 1-254 there leaves the unit
  # inactive instead of failed while the stack is down, and does not start it.
  # --no-deps for the same reason.
  systemd.services.forgejo-gickup = {
    description = "Mirror snyssen's GitHub repositories into Forgejo with gickup";
    after = [
      "compose-forgejo.service"
      "forgejo-bootstrap.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      # The stack's variables, as compose-forgejo.service gets them through the
      # module's environmentFile. gickup's token mount is `${GICKUP_GITHUB_TOKEN_FILE}`:
      # without this file it interpolates to nothing, and `run` fails on an empty mount
      # source before gickup even starts.
      EnvironmentFile = config.sops.templates."compose-forgejo.env".path;
      ExecCondition = pkgs.writeShellScript "forgejo-gickup-condition" ''
        ${compose} ps --status running --services | ${pkgs.gnugrep}/bin/grep -qx forgejo
      '';
      ExecStart = pkgs.writeShellScript "forgejo-gickup" ''
        if ${compose} run --rm --no-deps -T gickup; then
          ${gatusPush} jobs_forgejo-github-mirror true
        else
          status=$?
          ${gatusPush} jobs_forgejo-github-mirror false || true
          exit "$status"
        fi
      '';
    };
  };

  systemd.timers.forgejo-gickup = {
    description = "Daily GitHub mirror sync";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 04:15:00";
      # A missed run is worth catching up: it is cheap, and it is the only thing that
      # picks up new repos.
      Persistent = true;
    };
  };
}
