{ config, pkgs, ... }:
let
  composeFile = "${./.}/docker-compose.yaml";
  host = "speedtest-tracker.${config.domains.main}";
in
{
  # PUID/PGID in docker-compose.yaml. Same mode as the legacy role created it with.
  systemd.tmpfiles.rules = [
    "d /var/lib/app-data/speedtest-tracker 0700 1000 1000 -"
  ];

  # Carried over unchanged from the legacy vault: it is Laravel's encryption key, and
  # keeping prod's means whatever the imported database holds encrypted with it stays
  # readable.
  sops.secrets."compose-stacks/speedtest-tracker/app_key" = {
    sopsFile = ../../data/speedtest-tracker.yaml;
  };

  sops.templates."compose-speedtest-tracker.env".content = ''
    APP_KEY=${config.sops.placeholder."compose-stacks/speedtest-tracker/app_key"}
    APP_URL=https://${host}
    DB_PASSWORD=${
      config.sops.placeholder."compose-stacks/databases/postgres/passwords/speedtest_tracker"
    }
    MAIL_HOST=${config.sops.placeholder."smtp/host"}
    MAIL_PORT=${config.sops.placeholder."smtp/port"}
    MAIL_USERNAME=${config.sops.placeholder."smtp/user"}
    MAIL_PASSWORD=${config.sops.placeholder."smtp/password"}
    MAIL_FROM_ADDRESS=${config.sops.placeholder."smtp/from"}
  '';

  # Sysadmins only, through the admin-tools rule in auth/authelia-configuration.nix,
  # as on prod. Port 80 is the image's bundled nginx.
  reverseProxy.dynamicConfig.speedtest-tracker = ''
    http:
      routers:
        speedtest-tracker:
          rule: "Host(`${host}`)"
          entryPoints:
            - websecure
          service: speedtest-tracker
          middlewares:
            - authelia
          tls:
            certResolver: le_main
      services:
        speedtest-tracker:
          loadBalancer:
            servers:
              - url: "http://speedtest-tracker:80"
  '';

  compose-stacks.stacks.speedtest-tracker = {
    restartTriggers = [
      ../../data/speedtest-tracker.yaml
      ../../data/databases.yaml
      ../../data/common.yaml
      config.sops.templates."compose-speedtest-tracker.env".content
    ];
    inherit composeFile;
    environmentFile = config.sops.templates."compose-speedtest-tracker.env".path;
    dockerNetworks = [
      "web"
      "db"
      "monitoring"
    ];
    extraAfter = [ "reverse-proxy-dynamic-config.service" ];
  };

  # Speedtest Tracker's Prometheus endpoint (/prometheus, scraped by the `speedtest`
  # job in monitoring/prometheus-config.nix) is off by default, and no env var turns
  # it on: it is a spatie/laravel-settings value, a row in the `settings` table
  # (group `dataintegration`, name `prometheus_enabled`, a JSON payload). This sets it
  # after the stack starts, so turning it off in the UI does not survive a restart of
  # the stack. `prometheus_allowed_ips` is left empty, which allows every client: the
  # app is only reachable on the docker networks and, from outside, through Authelia.
  #
  # The endpoint only ever shows the latest result, and only one completed after the
  # setting was on, so it stays empty ("# no data available") until the next scheduled
  # test. Results from before are not backfilled into Prometheus.
  #
  # Same shape as streaming/peertube.nix's peertube-plugins: wanted rather than
  # required by the stack, PartOf it, and wanted by multi-user.target too, so a deploy
  # that only reloads the stack still runs it.
  systemd.services.speedtest-tracker-settings = {
    description = "Turn on Speedtest Tracker's Prometheus endpoint";
    after = [
      "compose-speedtest-tracker.service"
      "compose-databases.service"
    ];
    wants = [ "compose-databases.service" ];
    wantedBy = [
      "compose-speedtest-tracker.service"
      "multi-user.target"
    ];
    partOf = [ "compose-speedtest-tracker.service" ];
    path = [ pkgs.docker ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # Waiting for a first start's migrations.
      TimeoutStartSec = "10min";
      ExecStart = pkgs.writeShellScript "speedtest-tracker-settings" ''
        set -euo pipefail

        container() {
          docker ps -q \
            --filter label=com.docker.compose.project="$1" \
            --filter label=com.docker.compose.service="$2"
        }

        # Through the postgres container's own socket, where the image trusts local
        # connections: no password to pass around.
        postgres="$(container databases postgres)"
        if [ -z "$postgres" ]; then
          echo "the databases stack's postgres container is not running" >&2
          exit 1
        fi
        psql() {
          docker exec -i "$postgres" psql -v ON_ERROR_STOP=1 -U postgres -d speedtest_tracker -tAq "$@"
        }

        # The row is created by the app's settings migrations, which its container runs
        # on start.
        row_exists() {
          [ "$(psql -c "SELECT count(*) FROM settings WHERE \"group\" = 'dataintegration' AND name = 'prometheus_enabled'" 2>/dev/null)" = 1 ]
        }
        for _ in $(seq 60); do
          row_exists && break
          sleep 5
        done
        if ! row_exists; then
          echo "dataintegration.prometheus_enabled still does not exist after 5 minutes" >&2
          exit 1
        fi

        changed="$(psql <<'SQL'
        WITH updated AS (
          UPDATE settings
          SET payload = 'true', updated_at = now()
          WHERE "group" = 'dataintegration'
            AND name = 'prometheus_enabled'
            AND payload::jsonb IS DISTINCT FROM 'true'::jsonb
          RETURNING 1
        )
        SELECT count(*) FROM updated;
        SQL
        )"

        # Settings are read once per process, and the queue worker that runs the tests
        # (and records the result the endpoint shows) is a long-lived one.
        app="$(container speedtest-tracker speedtest-tracker)"
        if [ "$changed" != 0 ] && [ -n "$app" ]; then
          echo "Turned the Prometheus endpoint on; restarting Speedtest Tracker"
          docker restart "$app" > /dev/null
        fi
      '';
    };
  };
}
