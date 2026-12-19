# CrowdSec AppSec on ingress — plan

Status: **Phase 3a deployed 2026-12-04 07:46 UTC** (block in-band on the covered
routes, observe the federation paths; bans in 3b, federation review in 3c from
2026-12-18). Phase 4 (OWASP CRS) step 1, detection, deployed 2026-12-05 19:37 UTC; tuning
review (step 2) from 2026-12-19. 3b's `CancelEvent()` check passed 2026-12-10; the
alert history is capped at 5000, which CRS fills in hours, so alerts now go to Loki;
3b's bans and the first two CRS exclusions written the same day (Phase 4 step 1
findings and changes). Bans live since 2026-12-10 13:01 UTC. Step 2 started 2026-12-19
with a third exclusion (CalDAV/CardDAV on Nextcloud). 3c reviewed 2026-12-19: federation
clean; virtual patches block there and CRS detection starts (review from 2027-01-16).
Phase 1 ran from 2026-11-27 13:50;
Phase 2 was cut to one week (see its notes). Plugin v1.8.2 on ingress since
2026-12-04 07:17 UTC (connection reuse, see the latency note in Phase 2).

## Goal and decisions already made

Put CrowdSec's AppSec (the WAF: CVE virtual patches plus generic rules) in front of every
**public** route, at **ingress**, and not on apps-01.

- **Ingress, not apps-01.** Ingress terminates TLS, so its Traefik sees decrypted HTTP and
  the real client address (no `X-Forwarded-For` trust to get right). Its routers are
  exactly the public surface. LAN and tailnet clients reach apps-01 directly, so an
  AppSec failure can take the public site down but can never lock the maintainer out of
  Authelia, Grafana or anything else needed to fix it.
- **The engine stays on apps-01 ("option A").** Ingress is 1 vCPU / ~950 MiB, no swap. A
  second CrowdSec there costs 100 MB+ and runs the rules locally. Instead, ingress's
  Traefik runs only the bouncer plugin, and asks apps-01's AppSec engine over the
  tailnet. The cost moves to latency: one extra ingress → apps-01 round trip per request.
- **Plugin in `appsec` mode.** It then does AppSec checks only, no per-request decision
  lookups: ingress's `crowdsec-firewall-bouncer` already enforces bans at L3.
- **Observe before blocking.** A dedicated AppSec listener for ingress starts in
  allow-only mode, with the AppSec scenarios simulated, so nothing is blocked or banned
  until the data says it is safe.
- **apps-01's own `crowdsec-waf`** (on `crowdsec` and `crowdsec-ui`, listener 7422) was
  removed on 2026-11-27, once Phase 1 was running: neither route is public, and it put
  the remote firewall bouncers' LAPI polling behind a fail-closed AppSec check.

## Phase 0 — baseline (now, at least 14 days)

### Prerequisites

- [x] ingress's Traefik metrics deployed (`traefik.metrics` + `grafana-alloy.traefikMetrics`):
      `traefik_router_requests_total{instance="ingress"}` returns data.
- [x] Loki on Traefik's network deployed on apps-01, so ingress's logs (including
      the access log, via the journal since 2026-12-11) reach Loki:
      `{host="ingress"}` returns data.
- [x] Measure the tailnet path ingress → apps-01 once, on ingress:
      `tailscale ping --until-direct=false -c 20 apps-01` (without `--until-direct=false`
      it stops at the first direct pong; `-c` is only an upper bound). Record the median
      RTT and whether it says `via DERP(...)` or a direct `via <ip>:<port>`. **A DERP-relayed path is a blocker:**
      every public request would pay a relayed round trip. Fix the direct path first.
      2026-11-27: direct over IPv6 on all 20 pings, median 15 ms (15–16 ms).

### What to record

Run each in Grafana → Explore (datasource `Prometheus`), over the whole baseline window.
Write the numbers into the table at the end of this section — Phase 2 compares
against them.

| # | What | Query | Why |
|---|---|---|---|
| B1 | CPU busy, avg / p99 / max | `1 - avg(rate(node_cpu_seconds_total{instance="ingress",mode="idle"}[5m]))` (use `quantile_over_time`/`max_over_time` over `[14d:5m]` for p99/max) | Headroom for the plugin |
| B2 | Lowest available memory | `min_over_time(node_memory_MemAvailable_bytes{instance="ingress"}[14d])` | Body buffering is the OOM risk (no swap) |
| B3 | Traefik's own memory | `max_over_time(process_resident_memory_bytes{job="traefik",instance="ingress"}[14d])` | The plugin loads into this process |
| B4 | Request rate per router, avg and peak | `sum by (router) (rate(traefik_router_requests_total{instance="ingress"}[5m]))`; peak: `max_over_time(sum(rate(traefik_entrypoint_requests_total{instance="ingress",entrypoint="websecure"}[5m]))[14d:5m])` | Load AppSec will see; which routes dominate |
| B5 | Uploads per router | `sum by (router) (rate(traefik_router_requests_total{instance="ingress",method=~"POST\|PUT\|PATCH"}[5m]))` and `sum by (router) (rate(traefik_router_requests_bytes_total{instance="ingress"}[5m]))` | Which routes send bodies, and how much |
| B6 | Concurrent connections, peak | `max_over_time(sum(traefik_open_connections{instance="ingress",entrypoint="websecure"})[14d:1m])` | Upper bound on bodies buffered at once. Check the metric name in Explore first; Traefik has renamed it before |
| B7 | Latency p95 per router | `histogram_quantile(0.95, sum by (le, router) (rate(traefik_router_request_duration_seconds_bucket{instance="ingress"}[1h])))` | The before picture for the latency AppSec adds |
| B8 | Tailnet RTT | from the prerequisite above | Expected added latency per request ≈ this RTT + ~4 ms |

| | B1 avg / p99 / max | B2 | B3 | B4 avg / peak | B6 | B8 |
|---|---|---|---|---|---|---|
| Baseline | 11 % / 28 % / 91 % | 131 MiB (of 948) | 144 MiB | 1.44 / 11.2 req/s | 517 | 15 ms, direct |
| Phase 2 (week 1) | 12 % / 58 % / 100 % | 1,049 MiB (of 1,955) | 181 MiB | 1.36 / 20.8 req/s | 426 | — |

Phase 2, week 1 (2026-11-27 → 12-04), checked 2026-12-04:

- **Coverage:** AppSec inspected ~191k requests, in line with ingress's access log for
  the covered routers. `appsecQuery:unreachable` 1,653 times, 1,264 of them in the first
  hours (before the certificate fix), the rest in short bursts.
- **Rule hits:** 2,377 in-band matches from ~350 source IPs, all scanners (cloud and
  hosting ranges, Cloudflare relays, no user agent): `vpatch-env-access` 1,636,
  `vpatch-git-config` 420, `vpatch-CVE-2025-55182` 133 (React2Shell probes, `POST /`
  on every host), `vpatch-CVE-2025-29927` 96 (one IP), WordPress and Symfony probes.
  **No false positive found**: none from the home address, none on an authenticated
  flow. Out-of-band `experimental-no-user-agent` 4,077 (alerts only, never blocks).
  Rallly (Next.js 16.4.6, React 19.2.6) and umami (Next.js 14) are not vulnerable to
  CVE-2025-55182 anyway.
- **Resources:** fine. Traefik's own CPU is unchanged (1.9 % avg, 3.5 % p99, vs 1.8 / 3.4
  before); the B1 p99 rise comes from inbound packet bursts (~5× the usual packet rate,
  irq/softirq time), not from the WAF. Traefik RSS +37 MiB. No OOM kills.
- **Latency: fails the exit criterion.** Median on every covered router went from
  20–40 ms (fine buckets, the hours before Phase 1) to ~190 ms on the day Phase 1 went
  live, and stayed there; exempt routers stay at 20–44 ms. The engine itself takes
  0.4 ms p50 / 1.9 ms p99, so ~150 ms is spent between ingress's plugin and apps-01
  (suspects: a fresh TCP+TLS connection per check, DNS per check, the plugin running
  in Traefik's Yaegi interpreter). Needs a breakdown before Phase 3.

Baseline taken 2026-11-27 over 13 days (2026-11-14 → 11-27), not 14; about 6 h of data
are missing around 2026-11-23. Notes:

- **B2 fails the go/no-go** (< 300 MiB). The typical daily low is 390–450 MiB; the two
  lows (2026-11-15 19:10 and 11-20 18:05 UTC, each a single 5-minute sample) have no
  visible cause in ingress's journal. Decision: resize ingress to V-R2 (2 GiB) first.
- **B4/B5:** `matrix` (0.66 req/s, 46 %) and `social` (0.47 req/s, 33 %) are nearly all
  the traffic, and nearly all the bodies: POST/PUT 0.63/s on `matrix` (federation) and
  0.34/s on `social` (ActivityPub inbox, ~2.7 KiB each). Every other router is under
  0.01 req/s. Request bodies over the window: `social` 1.0 GiB, `immich` 274 MiB,
  `matrix` 155 MiB.
- **B7 is not usable as recorded.** Traefik's default histogram buckets (0.1, 0.3, 1.2,
  5 s) cannot show a ~20 ms change; finer buckets are needed before a latency baseline
  means anything. `matrix`'s p95 is ≥ 5 s because of client `/sync` long-polls.

Decided 2026-11-27: resize to V-R2 and add finer buckets (`metrics.prometheus.buckets` in
`nix/modules/nixos/traefik.nix`), then go straight to Phase 1 **without a second
baseline** — getting the WAF in front of the public routes outweighs clean before/after
numbers. Consequences:

- B2 after the resize is only seen in Phase 2, with the plugin already loaded. Watch it
  closely the first days.
- B7 has no real "before". The fine-bucket data from between the bucket deploy and the
  Phase 1 deploy is all there is (so leave a few hours between them if convenient). In
  Phase 2, the exempted federation routes, which never go through AppSec, give a rough
  comparison for the covered ones.

### Decisions the baseline feeds

- **Body limit.** Start at 1 MiB (`crowdsecAppsecBodyLimit: 1048576`). Worst case buffered
  ≈ B6 × 1 MiB; keep that well under B2 − 150 MiB. If B6 is in the hundreds, lower it.
- **Which routes to exempt.** Any router whose B4 is dominated by many small requests
  (Jellyfin segments, dynmap tiles) is a candidate: multiply its request count by B8 to
  see the latency it would add. Decide per route in Phase 1, not up front.
- **Go/no-go for Phase 1.** Proceed only if B8 is a direct path and ingress has
  comfortable headroom (B1 p99 < 50 %, B2 > 300 MiB).

## Phase 1 — install in observe mode

### apps-01: the CrowdSec stack (`nix/hosts/apps-01/compose/crowdsec/`)

1. **Bouncer key for ingress.** In `default.nix`, add
   `compose-stacks/crowdsec/ingress_waf_bouncer/api_key` (sops, `../../data/crowdsec.yaml`)
   and register it like the others in `compose-crowdsec.env`:
   `BOUNCER_KEY_ingress_waf=${config.sops.placeholder."compose-stacks/crowdsec/ingress_waf_bouncer/api_key"}`.
   Generate it with `just sops-gen-secret` (see `--help`). Add the variable to the
   `crowdsec` service's `environment` list in `docker-compose.yaml`.
2. **A separate AppSec listener for ingress**, so its mode can change without touching
   the one apps-01's `crowdsec-waf` uses. New `crowdsec/acquis.d/appsec-ingress.yaml`:

   ```yaml
   # Ingress's AppSec listener. Observe-only while the trial runs: the last config
   # listed decides default_remediation, and `allow` means a matching rule is logged
   # but the request goes through.
   source: appsec
   listen_addr: 0.0.0.0:7423
   appsec_configs:
     - crowdsecurity/appsec-default
     - snyssen/appsec-observe
   labels:
     type: appsec
   ```

   and `crowdsec/appsec-configs/appsec-observe.yaml`, mounted read-only at
   `/etc/crowdsec/appsec-configs/appsec-observe.yaml`:

   ```yaml
   name: snyssen/appsec-observe
   default_remediation: allow
   ```

   Check after deploy that CrowdSec's log shows the listener on 7423 loading the same
   rules as 7422 ("Loaded 207 inband rules"). If combining configs does not behave as
   documented, the fallback is a full copy of `appsec-default` with
   `default_remediation: allow`.
3. **No bans from AppSec during the trial.** In-band matches can still produce alerts
   that the AppSec scenarios turn into bans. Mount `crowdsec/simulation.yaml` at
   `/etc/crowdsec/simulation.yaml`:

   ```yaml
   simulation: off
   exclusions:
     - crowdsecurity/appsec-vpatch
     - crowdsecurity/appsec-native
     - crowdsecurity/appsec-generic-test
   ```

   This is global: during the trial, AppSec matches on apps-01's own two CrowdSec
   routes are still blocked in-band but no longer lead to bans. Acceptable for a few
   weeks; it ends in Phase 3.
4. **Never ban ingress itself.** Already covered: `crowdsec/self-whitelist.yaml`
   whitelists the whole tailnet (`100.64.0.0/10`), ingress's `100.120.249.84` included.
   Every AppSec call from ingress reaches apps-01's
   Traefik from that address, at the full public request rate, which is exactly what
   `http-crawl-non_statics` bans. Public visitors are unaffected: apps-01 trusts
   ingress's forwarded headers, so they are logged and banned under their own address.

### apps-01: a route to the new listener (`compose/crowdsec/default.nix`)

Added to `reverseProxy.dynamicConfig.crowdsec`:

```yaml
http:
  routers:
    crowdsec-appsec-ingress:
      rule: "Host(`appsec.${config.domains.main}`)"
      entryPoints:
        - websecure
      service: crowdsec-appsec-ingress
      middlewares:
        - ingress-only
      tls:
        certResolver: le_main
      # One log line per public request otherwise; the WAF calls are not traffic.
      observability:
        accessLogs: false
  services:
    crowdsec-appsec-ingress:
      loadBalancer:
        servers:
          - url: "http://crowdsec:7423"
  middlewares:
    ingress-only:
      ipAllowList:
        sourceRange:
          - "100.120.249.84/32"
```

- **Not** `crowdsec-waf` on this router — that would loop.
- Requests also need a valid bouncer key, so the allowlist is defence in depth.
- Check: Traefik's version on apps-01 supports per-router `observability` (v3.1+). If
  not, drop that block; the whitelist in step 4 above is what actually matters.
- Check: from ingress, `getent hosts appsec.snyssen.be` must resolve to apps-01
  (`100.114.242.89`). Ingress resolves its backends through split-horizon or tailnet DNS
  (see the comment on `proxiedWebServices`); public DNS would point at ingress itself.

### ingress (`nix/hosts/ingress/`, `nix/modules/nixos/traefik.nix`)

1. **Secret.** The same key value as step 1, in `nix/hosts/ingress/data/secrets.yaml` as
   `crowdsec/appsec_key`, owner `traefik`, mode `0400`. Copy it across without printing
   it, e.g. `sops decrypt --extract '["compose-stacks"]["crowdsec"]["ingress_waf_bouncer"]["api_key"]' nix/hosts/apps-01/data/crowdsec.yaml | just sops-set-stdin nix/hosts/ingress/data/secrets.yaml crowdsec/appsec_key`.
2. **Plugin source, pinned and offline** — same reasoning as apps-01 (see the
   `localPlugins` comment in `compose/reverse-proxy/docker-compose.yaml`: a failed
   download at startup disables every plugin for the life of the process). Traefik's
   working directory on ingress is `/var/lib/traefik`, so:

   ```nix
   systemd.tmpfiles.rules = [
     "L+ /var/lib/traefik/plugins-local/src/github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin - - - - ${inputs.crowdsec-bouncer-traefik-plugin}"
   ];
   services.traefik.staticConfigOptions.experimental.localPlugins.crowdsec-bouncer.moduleName =
     "github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin";
   ```

   Check: that Traefik follows the symlink into the store (it should — Yaegi only reads).
   If it doesn't, copy the source with `C+` instead of linking it.
3. **Middleware**, in `traefik-configuration.nix`:

   ```nix
   http.middlewares.crowdsec-waf.plugin.crowdsec-bouncer = {
     enabled = true;
     crowdsecMode = "appsec";
     crowdsecAppsecEnabled = true;
     crowdsecAppsecScheme = "https";
     crowdsecAppsecHost = "appsec.snyssen.be";
     crowdsecAppsecPath = "/";
     # Given as a file so it stays out of the store.
     crowdsecAppsecKeyFile = config.sops.secrets."crowdsec/appsec_key".path;
     crowdsecAppsecBodyLimit = 1048576; # see Phase 0
     crowdsecAppsecUnreadableBodyBlock = false;
     # Fail open during the trial; decided in Phase 3.
     crowdsecAppsecFailureBlock = false;
     crowdsecAppsecUnreachableBlock = false;
   };
   ```

   Checked against the pinned plugin (v1.7.1): `appsec` mode skips the LAPI key
   requirement, and `crowdsecAppsecKeyFile` exists.
4. **Attach it to the public routers.** In the `lib.mapAttrs` that builds routers from
   `proxiedWebServices`, add `middlewares = [ "crowdsec-waf" ]`, except for a small
   `wafExempt` list. Start with:
   - **Matrix federation**: give `matrix` a second, higher-priority router for
     ``PathPrefix(`/_matrix/federation`) || PathPrefix(`/_matrix/key`)`` without the
     middleware. Server-to-server traffic from many sources; a false positive there
     silently breaks federation. The client API stays covered.
   - **ActivityPub inbox** (decided 2026-11-27): same treatment for `social` (Sharkey),
     a second router for ``Path(`/inbox`) || PathRegexp(`^/users/[^/]+/inbox$`)``
     without the middleware. Same reasoning as Matrix: server-to-server, and a false
     positive silently breaks federation. It is also a third of all ingress traffic and
     most of its request bodies (see B4/B5), so this roughly halves AppSec's load. Cost:
     the inbox is not inspected. The rest of `social` (web UI, API, media) stays covered.
   - Nothing else exempt yet. Jellyfin, dynmap (`mc-dynmap`) and `argunix` (GitHub
     webhooks carry commit messages and diffs) are watched in Phase 2, not exempted
     blind.

### Deploy order

1. apps-01 first (key, listener, simulation, whitelist, route), then confirm
   `curl -s -o /dev/null -w '%{http_code}\n' https://appsec.snyssen.be/` **from ingress**
   returns 401 (no key) and from anywhere else 403 (allowlist).
2. Then ingress. Confirm in Traefik's log (`journalctl -u traefik`) that the
   plugin loaded, and that `cs_appsec_reqs_total{appsec_engine="0.0.0.0:7423/"}` starts
   counting at roughly ingress's request rate.

### Rollback

Remove `crowdsec-waf` from the router list on ingress and switch — every route is back to
plain proxying. Leaving the rest in place is harmless.

## Phase 2 — observe (2–4 weeks)

### Is it working, and what does it cost?

Re-run B1–B7 and fill in the Phase 2 row. Plus:

- AppSec load: `sum(rate(cs_appsec_reqs_total{appsec_engine="0.0.0.0:7423/"}[5m]))` — should
  track ingress's request rate minus exempted routes. A gap means requests are not
  being inspected.
- Plugin errors on ingress: Loki, `{host="ingress"} |= "appsecQuery"` — `unreachable`
  lines mean the route or the engine is failing (with fail-open, silently letting
  traffic through).

### What would have been blocked?

On apps-01 (read-only commands):

```sh
docker exec crowdsec-crowdsec-1 cscli metrics show appsec          # hits per rule, per listener
docker exec crowdsec-crowdsec-1 cscli alerts list --since 168h -s crowdsecurity/appsec-vpatch
docker exec crowdsec-crowdsec-1 cscli alerts list --since 168h -s crowdsecurity/appsec-native
docker exec crowdsec-crowdsec-1 cscli alerts inspect <id> -d       # the matched request
```

The CrowdSec web UI (`crowdsec-ui.snyssen.be`) shows the same alerts with filters.

For each alert, classify it:

1. Find the request in ingress's access log, to see the route and status:
   `{host="ingress", unit="traefik.service"} |= "<source ip>" |= "<path>"` (Loki; the
   access log is JSON in Traefik's journal, so `| json` gives its fields).
2. **Attack** — a scanner, a known exploit path, an IP with other CrowdSec alerts.
   Nothing to do; that is the point.
3. **False positive** — a real user or client (the matrix client, Nextcloud sync,
   Immich upload, a GitHub webhook, a wiki edit…). Note the rule name and route.

### Exit criteria

- [ ] Every false positive has either an exception (an `on_match` hook in a
      `snyssen/` appsec-config that sets `allow` for that rule on that host/path), or
      its route moved to `wafExempt`, with the reason written next to it.
- [ ] No false positive left on Authelia, Nextcloud, Immich, Matrix client API.
- [ ] ingress: B2 still > 250 MiB at its lowest, B1 p99 < 60 %, no OOM kills
      (`{host="ingress"} |= "Out of memory"`).
- [ ] Latency: B7 p95 for interactive routes up by no more than ~B8 + 20 ms. Routes
      worse than that go to `wafExempt` (likely candidates: `jellyfin`, `mc-dynmap`).

## Phase 3 — enforce

Decided 2026-12-04, after one week of Phase 2: enforce on the covered routes now rather
than after 2–4 weeks. The week showed only scanners (see the Phase 2 notes) and the
latency criterion is waived: added latency is an accepted price for blocking. At the
same time, the federation paths, exempt so far, move to observe-only for at least two
weeks. Split in three steps, so that nothing relies on a behaviour not yet checked.

### 3a — block in-band, observe federation (written 2026-12-04)

apps-01 (`compose/crowdsec/`):

1. `acquis.d/appsec-ingress.yaml` (7423): `crowdsecurity/appsec-default` alone, so a
   matching request gets a 403.
2. New `acquis.d/appsec-federation.yaml`: a third listener, `0.0.0.0:7424`, `path:
   /observe`, with `appsec-default` + `snyssen/appsec-observe`. A listener has one
   remediation, hence its own.
3. `appsec-configs/appsec-observe.yaml`: `default_remediation: allow`, plus an
   `on_match` hook calling `CancelEvent()` on every match, so that its matches never
   reach the AppSec scenarios (the ones that ban).
4. `default.nix`: a `crowdsec-appsec-observe` router, ``Host(`appsec…`) &&
   Path(`/observe`)`` → `crowdsec:7424`, same `ingress-only` allowlist, access log off.
   Same name as before, so no new certificate.
5. `simulation.yaml` **stays**: the AppSec scenarios are still simulated, so in-band
   matches are blocked per request but nobody is banned yet (3b).

ingress (`traefik-configuration.nix`):

6. `crowdsec-waf` fails closed: `crowdsecAppsecUnreachableBlock` and
   `crowdsecAppsecFailureBlock` set to `true`. Since plugin v1.8, `FailureBlock` also
   covers a 401, so a bouncer key out of sync between the hosts refuses every public
   request: rotate `crowdsec/appsec_key` on both hosts in one go.
7. New `crowdsec-waf-observe` middleware, same settings with path `/observe`, failing
   **open**: federation never depends on AppSec being up.
8. `wafExemptPaths` → `wafObservePaths`: the Matrix federation, Sharkey and PeerTube
   inbox routers (`*-waf-observe`) get `crowdsec-waf-observe` instead of nothing.

Monitoring:

9. `AppsecNotInspecting` (Prometheus, critical): ingress serves enforced traffic while
   7423 counts nothing, which with fail-closed means the public sites refuse traffic.
10. `AppsecPluginErrors` (Loki, error): more than 5 plugin errors in 5 minutes for
    10 minutes (an apps-01 deploy causes a handful).
11. Dashboard: rule hits per listener (`7423/` enforced, `7424/observe` federation).

Deploy apps-01 first (the new listener and route must exist before ingress calls them),
then ingress with `test`, then `switch`. Check after deploy:

- [x] CrowdSec's log shows `Appsec listening on 0.0.0.0:7424` (218 in-band and 2
      out-of-band rules, as on 7423). Deployed 2026-12-04 07:46 UTC; the first apps-01
      deploy, at 07:36, was built before `appsec-federation.yaml` was committed (an
      untracked file never reaches the flake), so ingress got 502s on `/observe` for
      ten minutes, failing open.
- [x] `cs_appsec_reqs_total{appsec_engine="0.0.0.0:7424/observe"}` counts the
      federation requests; `{host="ingress"} |= "appsecQuery"` quiet since 07:46.
- [x] A scanner probe on a covered route now gets a 403. 2026-12-05, last 24 h:
      `cs_appsec_block_total` on 7423 is 953, exactly the sum of the in-band rule hits
      (`vpatch-env-access` 786, `vpatch-git-config` 134, `vpatch-symfony-profiler` 28,
      CVE-2025-55182 4, `generic-wordpress-uploads-listing` 1), all scanner probes.
      The out-of-band `experimental-no-user-agent` (136) blocks nothing, as expected.
- [x] Federation still flows: `matrix-waf-observe` 200s, `social-waf-observe` 202s,
      `peertube-waf-observe` 204s, as before the switch.

Rollback: set the two `Block` options back to `false` on ingress (sites pass again
whatever AppSec does), or add `snyssen/appsec-observe` back last on 7423 (no blocking).

### 3b — bans (once 3a is checked)

AppSec matches lead to firewall bans of the source IP only once these hold:

- [x] `CancelEvent()` keeps the federation listener's matches away from the scenarios.
      Tested 2026-12-10 12:17 UTC: from a public address, through ingress
      (`curl --resolve matrix.snyssen.be:443:<ingress>`),
      `/_matrix/federation/.env` and `/_matrix/federation/.git/config`, two distinct
      virtual patches within a minute (what `appsec-vpatch` needs: `distinct:
      rule_name`, capacity 1). Both went through `matrix-waf-observe` and got Synapse's
      404, both matched on `7424/observe` (`vpatch-env-access`, `vpatch-git-config`: the
      listener's first virtual-patch hits), and neither produced an alert of any kind,
      nor a decision, for that IP. `CancelEvent()` drops the per-request alert as well.
- [x] Who the simulated bans would have hit is only scanners:
      `cscli alerts list -s crowdsecurity/appsec-vpatch --since 168h -l 0` (and
      `appsec-native`, `appsec-generic-test`) on apps-01, IPs checked like in Phase 2.
      74 `appsec-vpatch` alerts were recorded in week 1. On 2026-12-05 the latest 50
      were all hosting providers (Google Cloud mostly, DigitalOcean, Hivelocity, …),
      plus Cloudflare addresses (104.28.x): Cloudflare WARP egress, and the same range
      shows up among the CRS alerts probing `/.env.bak` on `photos`, so scanners using
      WARP rather than visitors. The 168 h review is no longer possible as written:
      the LAPI keeps only the latest ~5000 alerts and CRS floods them (Phase 4, step 1
      findings). `appsec-native` and `appsec-generic-test`: no alert.

Decided 2026-12-10, without the full 168 h review: two weeks of data (Phase 2, 3a and
the samples above) show only scanners, and these scenarios see virtual-patch matches
only, none of the CRS false positives. Accepted risk: a ban on a shared egress
(Cloudflare WARP, iCloud Private Relay) shuts out whoever else is behind it for 4 h, as
CrowdSec's log-based scenarios already can. The three are out of `simulation.yaml` with
the Phase 4 alert export below; from then on their alerts are in Loki.

Then drop these three from `simulation.yaml`'s exclusions. Since Phase 4 it also holds
`crowdsec-appsec-outofband` (CRS), so the file and its mount go only once that one is
dropped too (Phase 4, step 3).

### 3c — federation (after ≥ 2 weeks of 3a)

Review the federation listener like Phase 2: rule hits on `7424/observe`, the matched
requests, attack vs false positive. ActivityPub notes carry user-written HTML, so
expect generic XSS rules to need exceptions. Per path, either move it to the enforced
`crowdsec-waf` (with any `on_match` exceptions in a `snyssen/` config on 7423), or
keep it observed with the reason next to it.

#### Review (2026-12-19, 15 days of 3a: 2026-12-04 07:46 → 12-19)

- **Volume:** ~1.18 M requests inspected on `7424/observe`. Per router on ingress:
  `matrix-waf-observe` ~807 k (200s, plus 499/504 from slow remote servers),
  `social-waf-observe` ~290 k (202s; ~8 k 401s from Sharkey rejecting signatures),
  `peertube-waf-observe` ~91 k (204s). All backend statuses, none from the WAF.
- **In-band (virtual patches): no match in 15 days**, beyond the two probes of 3b's
  `CancelEvent()` test (2026-12-10 12:17: one `vpatch-env-access`, one
  `vpatch-git-config`). `cs_appsec_rule_hits` series exist for those two only, and only
  until the 13:01 restart that day. So no false positive, and no attack either:
  scanners do not probe the federation paths (they hit `/`, `/.env`, … which the
  enforced routers catch).
- **Out-of-band:** `experimental-no-user-agent` only, 595 matches (~40 a day). It never
  blocks. Who sends them is not visible: `CancelEvent()` drops their alerts and
  ingress's access log keeps no headers. Likely federation software that sends no
  `User-Agent`.
- The XSS false positives expected on ActivityPub bodies did not come: `appsec-default`
  has no generic XSS rule. They are a CRS concern, which 7424 does not run.

What enforcing has to keep in mind:

- **Not onto `crowdsec-waf` / 7423 as is.** 7423 runs CRS (Phase 4), out-of-band now
  and in-band after step 3: ActivityPub and Matrix bodies would land in exactly the
  CRS review this phase avoided. Enforcing means 7424 blocks for itself, still
  without CRS.
- **No-user-agent matches must stay away from the scenarios.** Without
  `CancelEvent()` they would feed `crowdsec-appsec-outofband`, which bans after 5
  matches in a burst once Phase 4 step 3 takes it out of simulation: a remote server
  with no `User-Agent` delivering a batch would be banned at the firewall.
- **Fail-open stays.** A fail-closed `crowdsec-waf-observe` would refuse federation for
  every AppSec hiccup (the few seconds of each CrowdSec restart, at least). Remote
  servers retry, but nothing gained justifies it: the virtual patches see no traffic
  here.

#### Decided 2026-12-19: block virtual patches, detect with CRS

Virtual patches block on the federation paths now. CRS is not ruled out there, only
unobserved: it starts in detection on 7424 at the same time, for a longer review than
the main routes had (federation false positives are silent, and its traffic swings
with what the fediverse and Matrix rooms are doing), then a decision per path.

apps-01 (`compose/crowdsec/`):

1. `appsec-configs/appsec-observe.yaml` → `appsec-federation.yaml`
   (`snyssen/appsec-federation`, mount renamed in `docker-compose.yaml`):
   `default_remediation: ban`, and `CancelEvent()` only under `filter: IsOutBand ==
   true`. Checked in CrowdSec v1.8.2's source: `SendEvent` and `SendAlert` are separate
   flags; an out-of-band match starts with no alert and an event, CRS's `on_match` turns
   the alert on, `CancelEvent()` turns the event off. So CRS alerts reach the LAPI and
   Loki, and no out-of-band match (CRS, `experimental-no-user-agent`) reaches a
   scenario. In-band matches keep both and feed `appsec-vpatch`.
2. `acquis.d/appsec-federation.yaml`: `appsec-default`, `crowdsecurity/crs-4.31`,
   `snyssen/appsec-federation`. Under `acquis.d/`, so Renovate's CRS bumps cover it.
3. `crs-plugins/snyssen/snyssen-before.conf`, two exclusions for false positives
   certain on federation, found by replaying federation-shaped requests (Mastodon,
   Misskey and PeerTube activities, Synapse transactions, key and profile queries,
   backfill) through the real CRS 4.31 in Coraza v3.3, loaded like `crs-4.31` does:
   - 9900060: `PUT` and `DELETE` allowed on `/_matrix/` on `matrix` (CRS allows GET,
     HEAD, POST, OPTIONS: `911100` on every federation transaction, most of the ~54 k
     federation requests a day). Through CRS's plugin list variable
     (`tx.plugin_allowed_methods_<id>`).
   - 9900050: `920470` off for `application/ld+json;
     profile="https://www.w3.org/ns/activitystreams"` on `social` and `peertube`. CRS
     already accepts and JSON-parses every `application/*+json` (901370); only the
     `profile` parameter was refused.
   After both, the sample deliveries score 0 except where the content itself matches
   (below), Synapse's requests score 0, `PUT` elsewhere and other `profile` values
   still match, and XSS and SQLi payloads in an inbox body still score 15-30.
4. Dashboard: the rule-hits panel's description no longer says "observe-only".

ingress: comments only (`traefik-configuration.nix`); `crowdsec-waf-observe` keeps
failing open. Checked in the pinned plugin: a 403 carrying a decision blocks whatever
`crowdsecAppsecFailureBlock` says, which only covers other statuses. The `observe`
names (routers, `/observe`, `7424/observe` in metrics) stay, so the dashboard, alert
rules and their tests are unchanged.

Expected from the replay, to confirm in the alerts: Misskey and Sharkey posts carry MFM
markup (`$[x2 …]`), which `932130` (Unix shell expression) reads as a shell expression,
in `content`, `_misskey_content` and `source.content`. Code, paths and shell commands
quoted in posts and messages will match RCE and LFI rules too.

Check after deploy:

Deployed 2026-12-19 10:51:50 UTC.

- [x] CrowdSec's log: `Appsec listening on 0.0.0.0:7424` with CRS's out-of-band rules
      loaded (`Loaded 3 outofband rules`, as on 7423), no hook or config error.
      `snyssen/appsec-federation` loaded as a local item; 7424 inspects ~51 requests
      a minute, the federation rate. The first start (10:51:25) died on "loki is not
      ready" (its Loki acquisition sources, Loki busy with the same deploy) and the
      container's restart brought it up 25 s later: seen before on 2026-12-11 and
      12-12, unrelated to this change, but each time the fail-closed `crowdsec-waf`
      refuses public requests until CrowdSec is back. Here Loki was recreated (new
      image) at 10:51:14 and still not ready 21 s later. Fixed the same day:
      `wait_for_ready: 5m` on every Loki source in `acquis.d/` (default 10 s); each
      source waits in its own goroutine, so AppSec and the LAPI start regardless.
- [x] Virtual patches block on federation: one probe, `GET /_matrix/federation/.env`
      through ingress from a public address (10:57:02), got a 403. Two alerts, neither
      with a decision: `vpatch-env-access` (in-band) and a CRS out-of-band one (`lfi:
      5`), so CRS alerts from 7424 reach Loki. The ban half (two distinct patches in a
      minute) was not run: from the home address it would ban it for 4 h.
- [ ] Federation flows: `matrix-waf-observe` 200s, `social-waf-observe` 202s,
      `peertube-waf-observe` 204s, at the usual rates; no 403 from the WAF on them.
- [ ] CRS alerts with `target_fqdn` `matrix`, `social` or `peertube` on federation paths
      appear in Loki, and none carries a decision; `cs_active_decisions` gains nothing
      from them.
- [ ] No `911100` on `/_matrix/federation/`, no `920470` on inbox deliveries.
- [ ] CrowdSec's CPU and memory, the LAPI's response time and Loki's ingestion with
      CRS on ~80 k more requests a day.
- [ ] A virtual-patch probe on a federation path from a public address gets a 403
      (`curl --resolve matrix.snyssen.be:443:<ingress> …/_matrix/federation/.env`), and
      two distinct ones within a minute get that address banned.

Review from 2027-01-16 (4 weeks), per path like Phase 4 step 2: Matrix federation,
Sharkey inboxes, PeerTube inboxes. Exclusions on fixed JSON keys work in Coraza
(`json.object.content`); Matrix's events sit under indexed keys
(`json.pdus.0.content.formatted_body`), so a path that would need too many exclusions
keeps CRS out-of-band for good, with the reason written here.

## Phase 4 — OWASP CRS (written 2026-12-05)

`appsec-default` covers known CVEs (`vpatch-*`) and a few generic probes. The OWASP Core
Rule Set adds generic detection: SQL injection, XSS, path traversal, RCE, protocol
abuse. That is the layer for apps with no virtual patch yet. Goal: CRS **blocking**
in-band on the enforced routes (7423), reached through detection and tuning, because
CRS is far noisier than virtual patching. It scores each request across many rules and
acts above an anomaly threshold (5 by default, paranoia level 1). Expected false
positives on our routes:

- **Forgejo**: git over HTTPS posts `application/x-git-upload-pack-request` and
  `…-receive-pack-request` bodies, outside CRS's allowed content types (920420), and
  issue bodies and diffs full of shell and SQL.
- **Matrix, Sharkey, PeerTube clients**: user-written text and HTML in JSON bodies (XSS
  and injection rules), media uploads with unusual content types.
- **Immich, Paperless, Nextcloud**: binary or multipart uploads; WebDAV methods
  (`PROPFIND` and others, 911100). CrowdSec ships a Nextcloud exclusion plugin
  (`crowdsecurity/appsec-crs-exclusion-plugin-nextcloud`).

Bodies over 1 MiB are not inspected (`crowdsecAppsecBodyLimit`, unreadable bodies pass),
so large uploads are out of scope whatever CRS does. Kept as is: raising it costs
memory and latency on uploads.

Which hub items: `crowdsecurity/crs-4.31` (rules, the out-of-band config, the
`crowdsec-appsec-outofband` scenario) and later `crowdsecurity/crs-4.31-inband`. Not the
older `crowdsecurity/appsec-crs` / `-inband` collections the CrowdSec blog uses: they ship
a very old CRS (`appsec-crs` still loads CRS 4.0.0-rc1). Only one CRS version installed at
a time. The version is in the collection name, so Renovate tracks it through a custom
datasource reading the hub index (`crowdsec-crs` in `renovate.json5`): one PR bumping
`COLLECTIONS` and the acquisition files together, outside the non-major group and never
automerged. Before merging one, re-check the exclusions: rule IDs and variables can
change between CRS versions. The hub listed only `crs-4.31` on 2026-12-05, so an old
version may be pulled once a new one ships, and a stale pin could then fail to install.

The federation listener (7424) got no CRS at first: 3c reviewed it with
`appsec-default` alone, and ActivityPub bodies are user-written HTML, the worst case for
CRS. Since 2026-12-19 it runs CRS out-of-band too, reviewed separately (see 3c); step 3
below does not touch it.

### Step 1 — detection (written 2026-12-05)

apps-01 (`compose/crowdsec/`):

1. `docker-compose.yaml`: `crowdsecurity/crs-4.31` added to `COLLECTIONS`.
2. `acquis.d/appsec-ingress.yaml` (7423): `crowdsecurity/crs-4.31` listed after
   `appsec-default`. That config runs CRS **out-of-band** only: evaluated after the
   bouncer has its answer, so it neither blocks nor delays a request. Its
   `default_remediation` is `ban`, like `appsec-default`'s (last declared wins), so
   in-band blocking is unchanged. Its `on_match` calls `SendAlert()` for each
   out-of-band match: an alert naming the CRS rules and the anomaly score, which is
   what tuning needs.
3. `simulation.yaml`: `crowdsecurity/crowdsec-appsec-outofband` added. Live, it bans an
   IP after more than 5 CRS-matching requests (leaky bucket, capacity 5, 30 s leak), and a
   false positive would ban your own client at the firewall. It also counts
   `appsec-default`'s out-of-band matches (`experimental-no-user-agent`, ~136/day on
   7423), which until now fed no scenario.

Nothing changes on ingress. Deploy apps-01 only. Check after deploy:

Deployed 2026-12-05 19:37 UTC.

- [x] CRS loaded: CrowdSec downloaded `crs/4.31.0/*`, and 7423 now reports `Loaded 3
      outofband rules` (all of CRS counts as one) where the federation listener still
      reports 2. Loading CRS also logs ~530 `conflicting id <n> for rule  !` warnings on
      7423 at each start, and three "no file matched pattern …crs-plugins…" warnings
      (no plugins yet). Both look harmless; ignore them when reading start-up logs.
- [x] `cscli simulation status` lists `crowdsecurity/crowdsec-appsec-outofband`
      (2026-12-05, with the three AppSec scenarios of 3b). The CRS alerts carry no
      decision in `cscli alerts list`. The first CRS alerts with a source in view were
      all one scanner (93.123.109.55, `lfi: 5`, alongside `vpatch-git-config` probes):
      CRS catches what virtual patching already blocks, plus the probes it misses.
      Each out-of-band match is its own alert, so `cscli alerts list` needs `-l 0` (the
      default shows the latest 50) and a filter to see past a scanner's burst.
- [x] CRS matches arrive as alerts with no decision: `cs_alerts{kind="waf"}` gained
      `anomaly score out-of-band: anomaly: 5` (3) and `…: 10` (2) within minutes, and
      `cs_active_decisions{origin="crowdsec"}` has none from CRS.
- [x] CRS hits appear per CRS rule ID in `cs_appsec_rule_hits` (`type="outofband"`),
      with the bookkeeping rules alongside the real ones: `901340` (initialisation),
      `949110` (inbound anomaly score exceeded), `980170` (correlation). The first real
      one was `920600` (illegal `Accept` header charset parameter), at score 5, exactly
      the threshold. The dashboard's rule-hits panel works as is.
- [x] Cost: enforced-route p50 latency on ingress unchanged (~80 ms, 15 min windows);
      CrowdSec CPU unchanged (~2 % of a core). Memory up from ~110 MB to ~330 MB working
      set; apps-01 still has 47 % available.

Restarting CrowdSec (as every apps-01 deploy touching the stack does) still costs a few
seconds of refused public requests: at 19:37:29 one request failed the bouncer key
check because the LAPI was still busy starting, and the fail-closed `crowdsec-waf`
refuses it. Known since 3a, unchanged by CRS.

Rollback: remove `crowdsecurity/crs-4.31` from the acquisition file (the collection can
stay installed; unused, it does nothing).

Added to step 1 on 2026-12-05, so that tuning starts without Nextcloud's known noise:

- `crowdsecurity/appsec-crs-exclusion-plugin-nextcloud` in `COLLECTIONS`: CRS's own
  Nextcloud exclusions plugin (WebDAV methods and content types, uploads, …), dropped
  into `crs-plugins/nextcloud/`.
- `crowdsec/crs-plugins/snyssen/snyssen-config.conf` (rule 9900010): that plugin is on
  for every host by default; this turns it off unless the `Host` is `cloud.snyssen.be`.
- Left off: the plugin's iOS upload workaround (a bypass risk, per the plugin; enable it
  only if the Nextcloud iOS app's uploads show up among the alerts) and the server
  crawler exclusions (Collabora and the like, keyed on the server's IP).

Check after deploy:

- [x] Deployed 2026-12-10 11:32 UTC. The `*-config.conf` and `*-before.conf` "no file
      matched" warnings are gone (`*-after.conf` remains: no plugin has one), and no
      parse error mentions `snyssen-config.conf` or `nextcloud`.
- [x] ~~Nextcloud desktop or mobile sync over the public route raises no CRS alert.~~
      Dropped 2026-12-19: nobody uses Nextcloud's file sync. Nine days of alerts show
      no WebDAV file request (`/remote.php/dav/files/…`) at all; the only Nextcloud
      false positive was CalDAV, which the plugin does not cover (step 2).

#### Step 1 findings (2026-12-10)

Read from `cscli alerts list -o json` (`just apps-cscli …`): each CRS alert carries one
event per matched rule, with the rule ID, message, matched zone and data, the URI and
the host (`target_fqdn`), which is all tuning needs.

- **The LAPI keeps only the latest ~5000 alerts** (`db_config.flush.max_items`, the
  image's default 5000, alongside `max_age: 7d`), and CRS sends one alert per
  matching request: ~3900 of the 5000 on 2026-12-10, so the alert history covered
  only 5 hours. That throws away the data step 2 and 3b need. To fix before step 2.
- In those 5 hours, 167 sources. Almost all scanners from hosting providers (Google
  Cloud above all, AWS, …): file probes (`930130` restricted file 2959, `920440`
  restricted extension 623, `920500` backup file 34), and `POST /` with injection
  payloads on every host (`942550`, `934100`, `934130`, `932*`, …).
- **False positive: ActivityPub actor fetches** (`920600` "Illegal Accept header:
  charset parameter", 603, score 5 = threshold). `GET /users/<id>` (and `/outbox`,
  `/followers`, …) on `social` with `Accept: application/ld+json;
  profile="https://www.w3.org/ns/activitystreams"`, the media type ActivityPub
  mandates; CRS reads the `profile` parameter as illegal. 597 from Meta's AS (Threads)
  alone, the rest other instances. Federation fetches the actor to verify every
  signature, and these paths are not in `wafObservePaths`: in-band CRS would break
  federation with half the fediverse. Same for PeerTube's actors.
- **False positive: GitHub webhooks to argunix** (`POST /webhook/github` from GitHub's
  AS, score up to 70): Renovate's PR descriptions (markdown tables, HTML comments,
  "if …" sentences) match RCE, XSS, SQLi and response-splitting rules in
  `ARGS:json.pull_request.body` and `ARGS:json.changes.body.from`. In-band CRS would
  cut CI off from GitHub.
- Nothing from a residential address beyond scanners and one fediverse user's
  instance (TalkTalk, the `920600` case above).
- CrowdSec's memory rose from ~285 MB to ~370 MB over the five days.

#### Changes from the findings (written 2026-12-10)

apps-01 (`compose/crowdsec/`):

1. **Alert history in Loki, not in the LAPI.** `crowdsec/profiles.yaml` (mounted over
   the image's): the two default profiles, with `on_success: continue`, then
   `export_to_loki`, matching every alert and notifying `loki`
   (`crowdsec/notifications/loki.yaml`, the image's http plugin pushing to
   `http://loki:3100/loki/api/v1/push`). One line per alert, the alert as JSON with
   its events and decisions: `{job="crowdsec-alerts"} | json`. Loki has no retention
   limit. The template was rendered against real alerts before deploy (valid push body,
   lines parse back). The LAPI's own flush stays at the default (5000 alerts, 7 d).
2. `config.yaml.local`: `db_config.use_wal: true`, as CrowdSec warns at every start.
   The LAPI writes thousands of alerts a day now, and the firewall bouncers and
   ingress's fail-closed WAF depend on it answering.
3. `crowdsec/crs-plugins/snyssen/snyssen-before.conf`, the two false positives:
   - 9900020: `920600` off for requests to `social` and `peertube` whose `Accept`
     contains `https://www.w3.org/ns/activitystreams`.
   - 9900030: all of CRS off for `POST /webhook/github` on `argunix` with a
     `GitHub-Hookshot/` user agent. Coraza removes a rule's target only by exact key
     (`ARGS:json.pull_request.body` works, `ARGS` and `ARGS:/regex/` do not), and
     GitHub's text also sits under indexed keys (`json.commits.0.message`), so
     narrowing to the body was not workable.
   Both tested against Coraza v3.3 with stand-ins for the CRS rules: excluded where
   intended, still matched on other hosts, paths, `Accept` values and user agents.
4. `simulation.yaml`: 3b's three scenarios out; `crowdsec-appsec-outofband` stays.

Check after deploy:

Deployed 2026-12-10 13:01:18 UTC.

- [x] `{job="crowdsec-alerts"}` receives lines from the first seconds, `| json` exposes
      `scenario`, `source_value`, `simulated`; the events and decisions stay JSON arrays
      in the line (regexp or `json x="decisions"` to reach them). No plugin errors.
- [x] Bans happen and are exported: at 13:01:21 52.205.20.183 (AWS) tripped
      `appsec-vpatch` (two virtual patches in 0.5 s) and `http-sensitive-files`, and
      both exported lines carry a 4 h `ban`, not simulated: the first enforced AppSec
      ban.
- [x] `920600` on ActivityPub: Meta fetched `/users/<id>` at 13:01:33-34 (200) with no
      CRS alert, where it raised ~2 a minute before.
- [x] argunix's webhook: 281 `/webhook/github` lines in ingress's log from 2026-12-10
      to 12-19, no CRS alert on that path. argunix's 1,892 CRS alerts are all scanners
      (credential and config file probes, injection on `POST /`).
- [x] The "sqlite is not using WAL mode" warning is gone from the new container's start.
- [x] First `appsec-vpatch` bans: scanners only. 187 from 2026-12-10 to 12-19, all from
      hosting and cloud ASes (Google Cloud 98, AWS 27, Cloudflare 12, DigitalOcean 9,
      Tencent 9, …); 8 carried no AS name and were not looked up. About 1,600
      enforced bans across all scenarios in the same period.

The CrowdSec dashboard has an "Alert history (Loki)" row: alerts per scenario (CRS
grouped as one family), enforced bans per scenario, top sources, CRS alerts per host,
and the alert log, one line per alert (scenario · source (AS, country) · host and URI
· BAN), with the full JSON in the line details.

### Step 2 — tune (≥ 2 weeks of step 1)

For every CRS alert: route (host), path, rule IDs, source. Sort each into attack vs
false positive, like Phase 2. Source: Loki, `{job="crowdsec-alerts"} | json |
scenario=~"anomaly score.*"` (the LAPI only keeps hours of them). Then, per false positive, the narrowest exclusion that
removes it:

- a hub exclusion plugin where one exists, added to `COLLECTIONS` and scoped to its
  host. Nextcloud's is in since step 1 (below);
- otherwise our own CRS plugin, `crowdsec/crs-plugins/snyssen/` (mounted read-only at
  `/var/lib/crowdsec/data/crs-plugins/snyssen/`, inside the data volume): a
  `snyssen-before.conf` with `SecRule … ctl:RemoveTargetById=<id>;<target>` rules
  scoped to a host or path (`SecRuleRemoveById` only for rules worthless on all
  routes). Plugins apply to every route, so scoping is in the rule itself.
- for a route that would need too many exclusions to be worth it (Forgejo is the
  likely one): keep CRS out-of-band there. Write the decision down here with the reason.
  How to exempt one host from in-band CRS (a `pre_eval` hook, or a separate listener)
  is left to that point.

Exit: a full week with only attacks among the CRS alerts on the routes that will block,
and a reviewed list of the out-of-band alerts from `experimental-no-user-agent`.

#### First review (2026-12-19, alerts from 2026-12-10 13:01)

About 40,000 CRS alerts in nine days, from Loki. By host: `snyssen.be` 3,404,
`bigdouf.team` 2,308, `element` 2,202, `dnd` 2,137, `argunix` 1,892, `pdf` 1,749,
`location` 1,742, … down to `matrix` 26. Sampled per host, they are scanners:
file probes (`.env*`, `.git/config`, cloud and IDE credential files, `phpinfo.php`)
and injection payloads on `POST /`. `social` fell to 341 after 9900020.

- **False positive: CalDAV writes on Nextcloud** (12 alerts, all `PUT
  /remote.php/dav/calendars/…/*.ics`): 11 from iOS's calendar (`dataaccessd`), 1 from
  DAVx5 on Android, from residential addresses (the home one included). CRS parses
  the iCalendar body as form arguments and flags its CRLF line endings: `921120`
  (response splitting) and `921150` (header injection), score 5-10. Blocking in-band
  would refuse calendar edits from phones. Exclusion 9900040 (`snyssen-before.conf`):
  those two rules off for `PUT` under `/remote.php/dav/calendars/` and
  `addressbooks/` on `cloud` (CardDAV has the same body format, no alert yet). Tested
  against Coraza v3.3 with stand-ins: excluded there, still matched for `POST`, for
  `/remote.php/dav/files/` and on other hosts, and other rules still apply to the
  calendar body.

Check after deploy:

- [ ] No `921120`/`921150` alert on `/remote.php/dav/` after the next calendar edit
      from a phone.

Still to review before the exit week starts: `experimental-no-user-agent`, and the
hosts with the fewest alerts (`recipes`, `peertube`, `matrix`), where a real client
stands out more easily than among the scanners.

### Step 3 — block

1. `COLLECTIONS`: `crowdsecurity/crs-4.31` → `crowdsecurity/crs-4.31-inband` (its own
   collection: the in-band config, the same rules, and the `appsec-native` scenario
   instead of `crowdsec-appsec-outofband`). Keep both if a route stays out-of-band.
2. `acquis.d/appsec-ingress.yaml`: `crowdsecurity/crs-4.31` → `crowdsecurity/crs-4.31-inband`.
   A request over the anomaly threshold then gets a 403 like a virtual-patch match, with
   CRS evaluated in-band: some added latency on apps-01, to measure.
3. Bans: CRS blocks then feed `appsec-native`, which 3b handles. If it is already out
   of simulation by then, put it back in for the first week of CRS blocking, and only
   drop it again once its simulated alerts show attackers only. Drop
   `crowdsec-appsec-outofband` from `simulation.yaml` too, or keep it if a route stays
   out-of-band and its alerts are not clean.

Rollback: back to `crowdsecurity/crs-4.31` (detection) in the acquisition file.

## Open checks (resolve during Phase 1)

- [x] Combining `appsec-default` with an `allow`-only config on one listener behaves as
      documented ("the last declared one takes precedence"). Confirmed 2026-11-27 13:12:
      six `/.git/*` probes on `umami` matched `crowdsecurity/vpatch-git-config` in-band
      and still reached umami (404 from the backend, not 403).
- [x] In `appsec` mode the plugin needs nothing beyond the AppSec settings (plugin
      source, v1.7.1).
- [x] Traefik on apps-01 supports per-router `observability.accessLogs` (v3.7.19).
- [x] Traefik on ingress loads a local plugin through a symlink into the store
      ("Plugins loaded.", 2026-11-27 13:06). First deploy (2026-11-27 12:20) failed: tmpfiles created
      the link's parents owned by root inside traefik's data dir, refused the "unsafe
      path transition", and never created the link. Traefik disabled the plugin and
      dropped every router using `crowdsec-waf`, so all public sites 404ed until the
      rollback. Fixed by declaring the parents owned by traefik. Lesson: a plugin that
      fails to load takes down every router that uses it, not just the WAF. Deploy
      plugin changes on ingress with `test` first.
- [x] `appsec.snyssen.be` resolves to apps-01 from ingress: the split-horizon wildcard
      `*.snyssen.be` answers `100.114.242.89` to tailnet clients
      (`ansible/hosts/group_vars/technitium/vars.yml`).
