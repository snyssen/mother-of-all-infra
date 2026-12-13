# Recursive DNS on ingress — plan

Status: **Not started.** Deadline: Cloudflare stops answering Belgian clients on
**2027-01-02**. Aim to finish the cutover by **2026-12-30** at the latest, so there is
time to fix anything before then.

## Why

Technitium forwards every cache miss to Cloudflare (`1.1.1.1`) over DNS-over-TLS. On
2027-01-02 Cloudflare will start answering every client geolocated to Belgium with a DNS
error ([announcement](https://blog.cloudflare.com/1111-withdrawal-from-belgium/)). This is
how Cloudflare avoids a Brussels court order, won by DAZN and The 12th Player, that would
require public resolvers to block sites. The same order also names Google and Cisco
(OpenDNS). Quad9 left France on 2026-11-24 for the same kind of reason
([announcement](https://quad9.net/news/blog/au-revoir-france/)), and says around 20
similar cases are pending there. Any public resolver can disappear from a country with a
few weeks' notice.

Requirements:

1. **Never use the ISP's resolvers.**
2. **The ISP must not be able to read or tamper with lookups.** Full recursion from home
   meets requirement 1 but not this one. Root, TLD and authoritative servers only speak
   plain DNS on port 53, so every query would cross the ISP's network readable, and port
   53 can be redirected.
3. **No dependency on a public resolver** that a court order can take away.

## Design

Run a recursive resolver on **ingress**, the Gandi VPS in region FR-SD6 (France), and
make it Technitium's forwarder over the tailnet:

```text
LAN / tailnet clients
      │  plain DNS on the LAN, or over the tailnet
      ▼
technitium-primary / technitium-secondary    (cache, blocklists, split horizon, local zones; unchanged)
      │  DNS-over-TLS, inside the tailnet (WireGuard)
      ▼
ingress: Unbound, recursive, DNSSEC-validating, answers only the two Technitium nodes
      │  plain DNS from Gandi's network
      ▼
root → TLD → authoritative servers
```

- **What the ISP sees:** only WireGuard traffic to ingress, which already exists.
- **What moves to Gandi:** Gandi's network can see the plain recursion traffic leaving
  ingress. It sees only this household's queries, there is no third-party query log, and
  authoritative servers see Gandi's IP instead of the home IP. This is a conscious trust
  shift from the ISP and Cloudflare to the VPS host.
- **Legal exposure:** the blocking orders target *public* resolvers. This resolver only
  answers two tailnet addresses, so it is not a public service.

### Decisions

- **Unbound on ingress, not Technitium.** Ingress only needs a recursor. Unbound is
  small, its NixOS module is mature and configured entirely in Nix, and it needs no API
  calls or Ansible. Technitium would add a .NET runtime and an admin API to a box that
  already runs Traefik and the CrowdSec AppSec plugin. Memory is not a constraint either
  way: ingress's available memory never fell below 1.26 GiB over the last 7 days (V-R2,
  2 GiB).
- **DoT over the tailnet, not plain DNS over the tailnet.** Technitium has a single
  `forwarderProtocol` for *all* forwarders. Automatic fallback to a public resolver (see
  next point) therefore forces DoT for ingress too. DoT inside WireGuard costs one TLS
  session per connection, which Technitium keeps open and reuses.
- **Quad9 DoT as the second forwarder, as a fallback only.** Without it, ingress becomes a
  single point of failure for all home DNS: reboots, comin deploys, a Gandi incident or a
  tailnet problem. Quad9 still serves Belgium today, and DoT keeps the ISP out either
  way. Whether this works as intended depends on how Technitium picks between forwarders
  (see Phase 0). If it spreads queries across them, the fallback becomes a manual switch
  instead.
- **Unbound listens on 853 only.** It doesn't listen on port 53, so there is no clash
  with ingress's local stub resolver, and only one port is exposed on `tailscale0`.
- **Fix the Technitium hosts' own resolvers too.** `technitium-primary` and
  `technitium-secondary` resolve their own names (Nix cache, Tailscale control plane)
  through `9.9.9.9` and `1.1.1.1` in **plain DNS**
  (`nix/hosts/technitium-*/network.nix`). That leaks to the ISP today, and `1.1.1.1`
  stops on 2027-01-02. They move to Quad9 over DoT through `systemd-resolved`. They do
  not use ingress: tailscaled has to be able to resolve its control plane *before* the
  tailnet is up.
- **Forwarder settings become code.** Technitium's forwarder is currently set by hand in
  the UI, and the `technitium_dns_setup` role doesn't manage it. The role gets the
  settings, applied to **both** nodes (cluster replication covers zones, records, apps
  and blocklists, not server settings; Phase 0 confirms this).

### Expected latency

| Case | Today | After |
|---|---|---|
| In Technitium's cache | ~0–1 ms | Same |
| Technitium miss, in Unbound's cache | — | tailnet RTT (~15 ms, to measure) |
| Miss everywhere | Cloudflare: ~10–25 ms when Cloudflare has it cached | tailnet RTT + recursion from a French datacenter, typically ~20–60 ms, more for far-away servers |

Throughput is unaffected: DNS only delays the start of a connection. Unbound's cache is
shared by both Technitium nodes, so it partly makes up for their separate caches. CDNs
will place clients by Gandi's location (France) rather than Cloudflare's, which should be
close enough from Belgium.

## Phase 0 — checks (no changes)

- [ ] **Outbound port 53 from ingress works on IPv4 and IPv6.** On ingress:
      `dig +norec . NS @a.root-servers.net` and `dig -6 +norec . NS @a.root-servers.net`.
- [ ] **Direct tailnet path from both Technitium nodes to ingress.** On each:
      `tailscale ping --until-direct=false -c 20 ingress`. Record the median RTT and
      whether it goes `via DERP(...)`. A DERP-relayed path is a blocker; fix it first.
- [ ] **Tailscale ACL.** The policy isn't in the repo. Check that `technitium-primary`
      and `technitium-secondary` may reach `ingress:853/tcp`, and that nothing else
      needs to.
- [ ] **How Technitium uses several forwarders** with `concurrentForwarding: false`:
      strictly in order with failover, or spread across them? Check the docs or the
      source, or test on the secondary with two forwarders and a query log. This decides
      whether Quad9 can stay listed as an automatic fallback.
- [ ] **Which server settings the cluster replicates.** Does a forwarder change on the
      primary reach the secondary? The role applies the settings to both nodes anyway,
      but a replicated value would then be set twice, which is harmless.
- [ ] **Snapshot today's settings** on both nodes: Settings → Proxy & Forwarders,
      Recursion, Cache and DNSSEC, so a rollback has a reference. Note whether DNSSEC
      validation is already on.
- [ ] **Format of a DoT forwarder entry** in Technitium (expected
      `name (ip:853)`, e.g. `dns.quad9.net (9.9.9.9:853)`). Confirm against the UI's
      quick-select list.

## Phase 1 — Unbound on ingress (Nix)

Changes to `nix/hosts/ingress/` (live infrastructure: needs approval before deploying).

1. **Certificate.** Use the existing `tailscale.certificate` module for
   `ingress.taild023c5.ts.net`, with `restartUnits = [ "unbound.service" ]`. Check the
   output files' owner and mode: the `unbound` user must be able to read the key. Give
   it a group, or copy the files in a small unit if the module can't do that.
2. **Unbound**, a sketch to refine:

   ```nix
   services.unbound = {
     enable = true;
     resolveLocalQueries = false; # ingress keeps its current resolver (Technitium via the tailnet)
     enableRootTrustAnchor = true; # DNSSEC validation (the default, made explicit)
     localControlSocketPath = "/run/unbound/unbound.ctl"; # for the exporter
     settings.server = {
       interface = [ "0.0.0.0@853" "::0@853" ];
       tls-port = 853;
       tls-service-pem = "/var/lib/tailscale-certs/<name>.crt";
       tls-service-key = "/var/lib/tailscale-certs/<name>.key";
       access-control = [
         "0.0.0.0/0 refuse"
         "::0/0 refuse"
         "127.0.0.0/8 allow"
         "100.117.7.65/32 allow" # technitium-primary
         "100.64.88.28/32 allow" # technitium-secondary
       ];
       qname-minimisation = true;
       prefetch = true;
       prefetch-key = true;
       serve-expired = true;
       serve-expired-ttl = 86400;
       aggressive-nsec = true;
       hide-identity = true;
       hide-version = true;
       msg-cache-size = "64m";
       rrset-cache-size = "128m";
       verbosity = 1; # no query log
       extended-statistics = true;
     };
   };
   networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 853 ];
   ```

   Binding to all addresses avoids a start-order race with tailscaled. The firewall only
   opens 853 on `tailscale0`, and `access-control` refuses everyone except the two
   Technitium nodes. ECS stays off (Unbound's default), so no client subnet is sent to
   authoritative servers.
3. **Metrics.** Enable `services.prometheus.exporters.unbound` on loopback with
   `unbound.host = "unix:///run/unbound/unbound.ctl"`. Add an `unboundMetrics` option to
   `nix/modules/nixos/grafana-alloy.nix`, modelled on `traefikMetrics`, and enable it on
   ingress.
4. Build with `just nix-build ingress`, then deploy.
5. **Test from both Technitium nodes, before any Technitium change:**
   `kdig +tls-ca +tls-host=ingress.taild023c5.ts.net @<ingress tailnet IP> -p 853 example.be`.
   Then `kdig … dnssec-failed.org` should return SERVFAIL (validation works), and a
   query from any other tailnet node should be refused.

## Phase 2 — Technitium forwards to ingress (Ansible)

1. **Role.** New defaults in `ansible/roles/technitium_dns_setup/defaults/main.yml`,
   applied by a new `tasks/resolver.yml` through
   `effectivelywild.technitium_dns.technitium_dns_set_server_settings` on **every** node
   (not gated on `primary`):

   ```yaml
   technitium_dns_setup_manage_resolver: false # opt-in: the hand-set UI values stay until enabled
   technitium_dns_setup_forwarders: []
   technitium_dns_setup_forwarder_protocol: Tls
   technitium_dns_setup_concurrent_forwarding: false
   technitium_dns_setup_dnssec_validation: true
   technitium_dns_setup_serve_stale: true
   technitium_dns_setup_save_cache: true
   ```

   In `ansible/hosts/group_vars/technitium/vars.yml`:

   ```yaml
   technitium_dns_setup_manage_resolver: true
   technitium_dns_setup_forwarders:
     - "ingress.taild023c5.ts.net (<ingress tailnet IP>:853)"
     - "dns.quad9.net (9.9.9.9:853)" # fallback; drop if Phase 0 shows Technitium load-balances
   ```

   Using IPs in the entries means Technitium never has to resolve a forwarder's name
   before it can resolve anything.
2. **Dry run:** `just ansible-playbook technitium-setup --check --diff`. The module
   supports check mode.
3. **Apply to the secondary first** (`--limit technitium-secondary`), point one client at
   `192.168.1.3`, and run the verification below. Then run it for the primary.

### Verification

- **The world sees Gandi's IP, not home's:** from a LAN client,
  `dig +short TXT o-o.myaddr.l.google.com` returns ingress's public IPv4 (or IPv6).
- **No DNS leaves home except to ingress:** on each Technitium node,
  `tcpdump -ni <lan interface> '(port 53 or port 853) and not net 192.168.1.0/24'`
  stays empty during normal use. The only traffic should be on `tailscale0`.
- **Unbound is used:** query counters on ingress rise (`unbound-control stats_noreset`
  or the exporter).
- **Fallback:** stop Unbound for a minute. Resolution should keep working, through Quad9
  or stale answers, and recover when Unbound restarts.

## Phase 3 — the Technitium hosts' own resolvers (Nix)

In `nix/hosts/technitium-primary/network.nix` and `nix/hosts/technitium-secondary/network.nix`:

```nix
networkConfig = {
  DNS = [ "9.9.9.9#dns.quad9.net" "149.112.112.112#dns.quad9.net" ];
  DNSOverTLS = true;
};
```

Strict DoT: if port 853 is blocked, the hosts' own lookups fail instead of falling back
to plain DNS. Check `resolvectl status` and `resolvectl query nixos.org` after deploying.
These hosts keep a dependency on Quad9 for their own bootstrap lookups. If Quad9 ever
leaves Belgium, swap in another DoT provider: Technitium's answers to clients don't
depend on this setting.

## Phase 4 — monitoring

- **Alert** when the Unbound exporter's `unbound_up` is 0, or its scrape is missing, for
  5 minutes.
- **Gatus:** keep the existing HTTP checks. Add a DNS check that resolves a public name
  through `192.168.1.2` and `192.168.1.3`, so a resolution failure on the whole chain
  shows up even when the web UI is up.
- **Fallback alert:** if Phase 0 confirms in-order failover, alert when Quad9 starts
  receiving queries. The `tcpdump` check above becomes a metric, or Technitium's
  dashboard shows the forwarder in use.

## Rollback

- **Before 2027-01-02:** set `technitium_dns_setup_forwarders` back to Cloudflare DoT and
  rerun the playbook.
- **After 2027-01-02:** set it to Quad9 DoT only. One playbook run, and Unbound can stay
  deployed.

## After the cutover

- Update `docs/architecture/network.md` ("DNS servers"): the upstream chain, Unbound on
  ingress and the fallback.
- Delete this plan, or move it to the archive, and remove it from `plans/index.md` and
  `mkdocs.yaml`.

## Side notes

- `nix/modules/nixos/traefik.nix` defaults `letsencrypt.dnsChallenge.resolvers` to
  `9.9.9.9`. No host uses the DNS challenge, but on ingress (in France) that resolver no
  longer answers. Change the default if the DNS challenge is ever turned on.
- Devices with a hard-coded `1.1.1.1` (Cloudflare warns some routers and sensors will
  never recover) will break on 2027-01-02, whatever Technitium does. If any turn up, the
  fix is a NAT redirect of port 53 to Technitium on the router. That fits the
  [UniFi gateway plan](unifi-gateway.md).
