{ lib, config }:
# Gatus's config, as a sops template: the external endpoints carry the push token.
#
# Gatus replaces prod's Uptime Kuma. Kuma's monitors could only be created through its
# API (prod's Ansible collection does, and supports v1 only), while Gatus's config *is*
# the monitor list. It does no notifying: `alerting` is left out, Prometheus scrapes
# its /metrics and alerts on them (prometheus/rules/alerts.yml), as with every other
# metric.
#
# The checks are prod's, one for one (their Ansible `uptime_kuma.monitor` tasks), on this
# host's domains. Not carried over: `Semaphore UI` (retired).
let
  domain = config.domains.main;
  team = config.domains.team;

  # Kuma's http monitors pass on any 2xx after following redirects, and so do these.
  # `[CONNECTED]` is not redundant: a request that never got a response (DNS failure,
  # refused connection) still has its conditions evaluated, with [STATUS] = 0, which
  # `[STATUS] < 300` happily accepts. That kept the vpn-namespace checks green while
  # the whole streaming stack was down.
  connected = "[CONNECTED] == true";
  http = name: url: {
    inherit name url;
    group = "services";
    conditions = [
      connected
      "[STATUS] < 300"
    ];
  };
  # Kuma's `keyword` type: a 2xx whose body contains the word.
  keyword =
    name: url: word:
    http name url
    // {
      conditions = [
        connected
        "[STATUS] < 300"
        "[BODY] == pat(*${word}*)"
      ];
    };
  infra = monitor: monitor // { group = "infrastructure"; };

  # A host behind Authelia's forwardAuth, as two checks. Authelia answers a request with
  # no session and no browser headers with a 401, never reaching the app (prod's Kuma
  # only "passed" these by following the redirect to Authelia's own login page).
  #   - the app itself, on its internal address, under prod's monitor name;
  #   - `<name> route`, on the public URL, expecting exactly that 401: Traefik routes the
  #     host and Authelia still guards it. It also goes red if the gate ever goes away.
  # Giving Gatus its own way through Authelia was the alternative, but Authelia's only
  # machine credential (an OAuth2 client-credentials token) is one-factor, which would
  # mean opening two-factor admin tools to a single secret.
  # The internal checks tie Gatus to this host; move them along with it.
  gated = name: internalUrl: publicUrl: [
    (http name internalUrl)
    {
      name = "${name} route";
      url = publicUrl;
      group = "routes";
      conditions = [ "[STATUS] == 401" ];
    }
  ];

  endpoints = lib.flatten [
    (http "authelia" "https://auth.${domain}")
    (http "ldap" "https://ldap.${domain}")
    # Internal: its metrics port is not routed.
    (http "crowdsec" "http://crowdsec:6060/metrics")
    (http "matrix" "https://element.${domain}")
    # Native on the host, as Traefik reaches it.
    (gated "backrest" "http://host.docker.internal:9898" "https://backrest.${domain}")
    (http "dashboard" "https://dash.${domain}")
    (http "minecraft" "https://mc.${domain}")
    (http "minecraft USW" "https://mc-usw.${domain}")
    (http "immich" "https://photos.${domain}")
    (http "personal website" "https://${domain}")
    (http "ntfy" "https://ntfy.${domain}")
    (gated "prometheus" "http://prometheus:9090/-/healthy" "https://prometheus.${domain}")
    (http "grafana" "https://monitor.${domain}")
    # Internal: Loki's public route is tailnet-only, and this check isn't on the tailnet.
    (keyword "loki" "http://loki:3100/ready" "ready")
    (http "umami" "https://umami.${domain}/api/heartbeat")
    (
      http "nextcloud" "https://cloud.${domain}/status.php"
      // {
        conditions = [
          "[STATUS] == 200"
          "[BODY].installed == true"
          "[BODY].maintenance == false"
          "[BODY].needsDbUpgrade == false"
        ];
      }
    )
    (http "actual-budget" "https://actual.${domain}")
    (http "dawarich" "https://location.${domain}")
    (http "team wiki" "https://${team}")
    (
      http "sharkey" "https://social.${domain}"
      // {
        # Off while the stack is (it isn't started until the cutover): a check that is
        # down by design would only teach everyone to ignore red.
        enabled = config.compose-stacks.stacks.sharkey.autostart;
      }
    )
    (gated "foundryvtt" "http://foundryvtt:30000/api/status" "https://dnd.${domain}")
    (keyword "jellyfin" "https://streaming.${domain}/health" "Healthy")
    # These live in the vpn container's network namespace, so that is their address.
    # The *arr apps' /ping needs no API key.
    (gated "bazarr" "http://vpn:6767" "https://bazarr.${domain}")
    # Not gated from here: Authelia lets lidarr through from the internal networks, for
    # lidatube's calls, and this check comes from one of them.
    (http "lidarr" "https://lidarr.${domain}")
    (gated "prowlarr" "http://vpn:9696/ping" "https://prowlarr.${domain}")
    (gated "radarr" "http://vpn:7878/ping" "https://radarr.${domain}")
    (gated "sonarr" "http://vpn:8989/ping" "https://sonarr.${domain}")
    (gated "pinchflat" "http://vpn:8945" "https://yt.${domain}")
    (http "peertube" "https://peertube.${domain}")
    # Only /admin is behind Authelia here (the rest is the app's own OIDC login), so the
    # app keeps its public check and the gate is checked on /admin.
    (http "paperless" "https://paperless.${domain}")
    {
      name = "paperless admin route";
      url = "https://paperless.${domain}/admin/";
      group = "routes";
      conditions = [ "[STATUS] == 401" ];
    }
    (http "rallly" "https://events.${team}")
    # Forgejo's own OIDC login is the gate, so the public URL is checked like any app.
    # Its SSH port (2222) is deliberately not checked: Forgejo logs every connection
    # that never completes a handshake as a failed authentication, which is what
    # CrowdSec reads from the same logs.
    (http "forgejo" "https://git.${domain}/api/healthz")
    # Native on the host (nix/modules/nixos/argunix), routed without Authelia. `/`, not
    # `/healthz`: the failure seen so far (2026-12-01/02) was the daemon alive but
    # starved by its own eval's memory limit, every page and GitHub webhook taking 10 s
    # to minutes. `/` reads the database like the rest of the UI, so it trips Gatus's
    # 10 s timeout then; `/healthz` doesn't touch the database and may still answer.
    (http "argunix" "https://argunix.${domain}/")
    # Prod's s-pdf, now bentopdf on the same host name.
    (gated "s-pdf" "http://bentopdf:8080" "https://pdf.${domain}")
    (http "speedtest" "https://speedtest.${domain}")
    (gated "speedtest-tracker" "http://speedtest-tracker:80/api/healthcheck"
      "https://speedtest-tracker.${domain}"
    )
    (http "recipes" "https://recipes.${domain}")
    {
      name = "recipes admin route";
      url = "https://recipes.${domain}/admin/";
      group = "routes";
      conditions = [ "[STATUS] == 401" ];
    }
    # On the internal port, which has no login; 8971 is behind Frigate's own.
    (http "frigate" "http://frigate:5000/api/version")
    # Prod's json-query monitor on meta.up; /status answers without a login.
    (
      http "unifi" "https://unifi.${domain}/status"
      // {
        conditions = [
          "[STATUS] == 200"
          "[BODY].meta.up == true"
        ];
      }
    )
    # Native on the host, as Traefik reaches it.
    (gated "syncthing" "http://host.docker.internal:8384" "https://sync.${domain}")

    # What prod's monitoring__uptime_monitors lists: things that live off this host,
    # under their permanent names.
    (infra (http "restic rest server" "http://backup.snyssen.be:8000/metrics"))
    # The backup host itself, through its node exporter (not on NixOS/Alloy yet, so not
    # pushing metrics either): its REST server can be down while the host is fine, and
    # vice versa.
    (infra (http "backup server" "http://backup.snyssen.be:9100/metrics"))
    (infra (http "home assistant" "https://hass.snyssen.be"))
    (infra (http "technitium-primary" "http://192.168.1.2:5380/"))
    (infra (http "technitium-secondary" "http://192.168.1.3:5380/"))
    (infra (http "Ingress" "https://ingress.snyssen.be/ping"))
  ];

  token = config.sops.placeholder."compose-stacks/monitoring/gatus/push_token";

  # Kuma's push monitors. Gatus records a failure (metrics included) when nothing arrives
  # within `heartbeat.interval`, but only checks once per interval, so a missed push can
  # take up to twice that to show.
  externalEndpoints = [
    {
      # Pushed by nextcloud-cron every 5 minutes. Prod's monitor: 300s, 3 retries.
      name = "nextcloud background job";
      group = "jobs";
      inherit token;
      heartbeat.interval = "20m";
    }
    {
      # Pushed by forgejo-gickup (compose/forgejo) after each daily run, success or not.
      name = "forgejo github mirror";
      group = "jobs";
      inherit token;
      heartbeat.interval = "26h";
    }
    {
      # Pushed by sharkey-clean-remote-files (compose/sharkey) after each monthly run,
      # success or not. 32 days, in hours: Go durations have no "d".
      name = "sharkey remote cache clean";
      group = "jobs";
      inherit token;
      heartbeat.interval = "768h";
    }
    {
      # Pushed by matrix-bridge-media-cleanup (compose/matrix) after each weekly run,
      # success or not. 8 days, in hours.
      name = "matrix bridge media cleanup";
      group = "jobs";
      inherit token;
      heartbeat.interval = "192h";
    }
  ]
  # One per Backrest plan, pushed by its hooks (backrest.nix), as prod's autorestic
  # pushed one per location. Daily backups; 26h is prod's 24h + 2h of leeway.
  ++ map (plan: {
    name = plan;
    group = "backups";
    inherit token;
    heartbeat.interval = "26h";
  }) (lib.attrNames config.backrest.plans)
  # One per postgres-backup-local dump sidecar (databases, immich, dawarich), pushed by
  # their shared hook (compose/databases/hooks), as prod pushed to healthchecks.io. They
  # dump every 4 hours; 5h gives an hour of leeway.
  ++
    map
      (stack: {
        name = "postgres-${stack}";
        group = "backups";
        inherit token;
        heartbeat.interval = "5h";
      })
      [
        "databases"
        "immich"
        "dawarich"
      ]
  # The repos' check and prune runs (repoHeartbeats in backrest.nix), each a day past its
  # schedule there: weekly on-site, monthly off-site.
  ++
    map
      (
        { name, interval }:
        {
          inherit name;
          group = "backups";
          inherit token;
          heartbeat.interval = interval;
        }
      )
      [
        {
          name = "check-onsite";
          interval = "192h";
        }
        {
          name = "prune-onsite";
          interval = "192h";
        }
        {
          name = "check-offsite";
          interval = "768h";
        }
        {
          name = "prune-offsite";
          interval = "768h";
        }
      ]
  # blackfog's backups (nix/hosts/blackfog/backup.nix), pushed from that host with its
  # own token. A group of their own because they alert differently: only while the
  # workstation is up, and never at night or at the weekend (WorkstationBackupStale in
  # prometheus/rules/alerts.yml, its route in alertmanager.yml). Hourly backups get
  # 3h; the daily maintenance job a day past its schedule, as the repos' jobs above.
  ++
    map
      (
        { name, interval }:
        {
          inherit name;
          group = "workstations";
          token = config.sops.placeholder."compose-stacks/monitoring/gatus/push_token_blackfog";
          heartbeat.interval = interval;
        }
      )
      [
        {
          name = "blackfog";
          interval = "3h";
        }
        {
          name = "blackfog-maintenance";
          interval = "48h";
        }
      ];
in
# JSON is valid YAML. Note that Gatus expands `$VAR`s anywhere in its config: nothing
# here may contain a literal `$`.
builtins.toJSON {
  metrics = true;
  # Check history only, so the UI has something to show after a restart. Not backed up:
  # like Prometheus's TSDB, it is observability history, not configuration.
  storage = {
    type = "sqlite";
    path = "/data/data.db";
  };
  ui.title = "Uptime | ${domain}";
  endpoints = map (e: { interval = "60s"; } // e) endpoints;
  external-endpoints = externalEndpoints;
}
