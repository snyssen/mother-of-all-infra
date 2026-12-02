# UniFi gateway, IoT VLAN and egress control — plan

Status: **Not started. Hardware not bought yet (2026-12-02).**

## Goal

Proximus fibre ("Internet Mega Fiber", 1 Gbps) is being installed. Take the occasion to:

1. **Replace the Proximus b-box with a UniFi Cloud Gateway** that terminates PPPoE itself.
2. **Retire the self-hosted UniFi Network Application** on apps-01. The gateway runs its
   own controller, so network management no longer depends on hypervisor-01 → apps-01 →
   Docker → Traefik being up. This is why a UniFi OS VM was left out of the hypervisor
   migration.
3. **Isolate IoT devices on their own VLAN**, reachable only from Home Assistant (`haos`).
4. **See and control egress**: which device talks to which cloud, and block it, even when
   the device hardcodes its own DNS resolver.
5. **Move DHCP to the gateway.** It only runs on Technitium because the b-box can't hand
   out custom DNS servers (see [DHCP](#dhcp)).
6. Keep what works: Technitium stays the only DNS server, `192.168.1.0/24` and its
   addressing are unchanged.

## Hardware

**Decided: UCG-Max**, about €100 cheaper than the UCG-Fiber.

| Option | Ports | Notes |
|---|---|---|
| **UCG-Max** (chosen) | 2.5 GbE WAN, 4 × 2.5 GbE LAN | Saturates the 1 Gbps line with IDS/IPS on; links to a QNAP 2.5G port |
| UCG-Fiber | 10G SFP+, 10GbE RJ45, 2.5 GbE | Only gains on traffic *between* VLANs |
| UCG-Ultra | 1 GbE | Ruled out: would cap the LAN side |

Why the Max is enough:

- **The fibre ends in the ONT**, which hands over Ethernet (to confirm with the technician,
  see [Phase 0](#phase-0-before-the-fibre-install)). The gateway never takes fibre, so
  the UCG-Fiber's SFP+ cage brings nothing for the WAN.
- **Traffic within a network never touches the gateway.** hypervisor-01 ↔ backup,
  desktop ↔ apps-01 and the planned 10G NIC upgrades all stay on the QNAP switches. The
  gateway only carries internet traffic (1 Gbps) and inter-VLAN traffic (IoT ↔ `haos`,
  tiny).
- The 2.5G cap, and roughly 1.5 Gbps with IDS/IPS inspecting, would only bite if heavy
  flows later cross VLANs (e.g. servers and clients split into separate networks).
  Avoid that by keeping heavy talkers on the same network, or revisit the gateway then.

### Where to buy

The UCG-Max comes in two versions: with a 512 GB NVMe drive, and **UCG-Max-NS** (no
storage). The drive only serves UniFi Protect (camera recordings) and the like; routing,
the controller and its backups don't need it. Without cameras planned, the NS is enough
and much cheaper (€179 vs €259–269 on the Ubiquiti EU store, 2026-12-02, NS sold out at
the time). An NVMe drive can be added to the NS later.

| Model | Shop | Link |
|---|---|---|
| UCG-Max-NS | Ubiquiti EU store (official) | <https://eu.store.ui.com/eu/en/products/ucg-max-ns> |
| UCG-Max (512 GB) | Ubiquiti EU store (official) | <https://eu.store.ui.com/eu/en/products/ucg-max> |
| UCG-Max (512 GB) | LDLC | <https://www.ldlc.com/fr-be/fiche/PB00669754.html> |
| UCG-Max (512 GB) | MediaMarkt | <https://www.mediamarkt.be/fr/product/_ubiquiti-unifi-cloud-gateway-max-512-gb-2232225.html> |
| UCG-Fiber | MediaMarkt | <https://www.mediamarkt.be/fr/product/_ubiquiti-poe-unifi-ucg-fiber-cloud-gateway-165419370.html> |

The official store ships to Belgium, gets new stock first and has the NS version that
retailers rarely carry. Retailers can win on price or delivery time.

If the UCG-Fiber is ever reconsidered, mind its port layout: the QNAP's 10G ports are
RJ45 (10GBASE-T), so the gateway's 10GbE RJ45 port should go to the QNAP and the WAN
elsewhere: on a 2.5GbE port if the firmware allows remapping WAN, or on the SFP+ cage
with a cheap 1G/2.5G copper SFP module.

Already owned: 3 UniFi APs, 3 × QNAP QSW-2104-2T (unmanaged, 4 × 2.5 GbE + 2 × 10 GbE),
Cat6 throughout. A managed switch is wanted later but not budgeted yet (see
[Phase 4](#phase-4-managed-switch-later)).

Note the UXG-Fiber (no built-in controller) is the wrong product here: it would have to be
adopted by the self-hosted controller this plan retires.

## Current state

- The b-box is the router at `192.168.1.1`, with no port forwarded. All inbound traffic
  arrives through the Gandi ingress host or Tailscale (see
  [Network](../architecture/network.md)).
- **DHCP for the LAN is served by `technitium-primary`**: the `Default` scope in
  `ansible/hosts/group_vars/technitium/vars.yml`, router `192.168.1.1`, domain `lan`, one
  reservation (the Dreame vacuum). Technitium publishes lease hostnames under `.lan`, which
  is in use (e.g. `snyssen-windows.lan` in the dashboard shortcuts).
- The UniFi controller runs on apps-01 (`nix/hosts/apps-01/compose/unifi/`), with
  Traefik entrypoints for inform (8080/tcp), STUN (3478/udp) and discovery (10001/udp).
  APs inform to it by the `unifi` DNS name.
- The network is flat: one `/24`, no VLANs, unmanaged switches.
- `haos` is a libvirt VM on hypervisor-01 with one NIC on `br0`
  (`nix/hosts/hypervisor-01/network.nix`, `ansible/hosts/host_vars/hypervisor-01/vars.yml`).

## Target layout

| Network | VLAN | Subnet | Gateway | DHCP | DNS handed out |
|---|---|---|---|---|---|
| Main (LAN) | untagged | `192.168.1.0/24` | `192.168.1.1` (UCG) | UCG, pool `.21`–`.254` | `192.168.1.2`, `192.168.1.3` |
| IoT | 30 | `192.168.30.0/24` | `192.168.30.1` (UCG) | UCG | `192.168.1.2`, `192.168.1.3` |

VLAN ID and subnet are placeholders until decided; picking the VLAN ID as the third
octet keeps them easy to match.

`haos` gets a second NIC on the IoT VLAN with a static address (e.g. `192.168.30.12`,
mirroring its `.12` on the LAN). It talks to IoT devices on their own L2 segment, so
mDNS, SSDP, Matter and other broadcast/multicast discovery work without an mDNS
reflector or firewall holes.

### Firewall (zone-based)

| From → To | Policy |
|---|---|
| IoT → Internet | **Block by default**; allow per device only what it needs to work |
| IoT → Main | Block, except DNS (53/udp+tcp) to `192.168.1.2` and `.3` |
| IoT → Gateway | Only DHCP and DNS (if served there) |
| Main → IoT | Allow (or restrict to `haos` and admin machines) |
| Any → Internet, port 53 and 853 | Block, except from `192.168.1.2` and `.3` |

Plus, on the IoT network, a **destination NAT rule redirecting port 53 to Technitium**,
so a device with a hardcoded `8.8.8.8` gets answered by Technitium instead of failing.
This only works across subnets: on the main LAN the reply would bypass the gateway and
be dropped, so there the plain block rule is used instead.

DNS-over-HTTPS (443) can't be blocked by port. The default-deny for IoT is what covers
it; for the main LAN, blocking known DoH resolvers by IP list is best-effort only.

### DHCP

**Decided: the gateway serves DHCP on every network.** Technitium only does it today
because the b-box can't set the DNS servers in its offers. On the gateway:

- the NUC stops being a single point of failure for leases (Technitium has no DHCP
  failover, see [Node failure](../architecture/network.md#3-dhcp));
- each VLAN gets DHCP natively, with no relay and no firewall exception for it;
- UniFi's client list, traffic identification and per-client firewall rules work best
  when it owns the leases.

What it costs, and how it is handled:

- **`.lan` names.** The gateway hands out domain `lan` and answers for its clients'
  hostnames; Technitium gets a **conditional forwarder zone `lan` → `192.168.1.1`**.
  The `technitium_dns_setup` role only creates primary zones today, so it needs a small
  extension for forwarder zones. Verify the gateway still answers those names with its
  DNS features (ad blocking, filtering) off.
- **Reservations leave `vars.yml`** for the UniFi config (or its Terraform, see
  [Configuration as code](#configuration-as-code)). There is one to move today.

### Split horizon

Nothing to change as long as IoT devices only talk to `haos`. If an IoT client ever needs
an app by name, add a `192.168.30.0/24` rule to the matching
`technitium_dns_setup_split_records` entries.

## Phases

### Phase 0: before the fibre install

- [ ] Confirm with the technician at install that the **ONT is a separate box** from the
      b-box, linked to it by Ethernet, and say a personal router will replace the
      b-box. If the ONT is integrated, the b-box must stay in bridge mode instead.
      The fibre itself is never touched by the swap: only the Ethernet cable moves.
- [ ] Get the PPPoE credentials from MyProximus.
- [ ] Decide about Proximus TV: the decoders depend on the b-box (IPTV on its own VLAN,
      VLAN 20). With TV, keep the b-box for the decoders or bridge that VLAN through;
      without TV, the b-box can go.
- [ ] Buy the gateway.
- [ ] Take a fresh `.unf` backup from the apps-01 controller.

### Phase 1: gateway in place, flat network

1. Set up the gateway offline: WAN = PPPoE on **VLAN 10** with the Proximus credentials.
   Check MTU (1492 for PPPoE unless baby jumbo frames are supported) and whether IPv6
   prefix delegation is offered.
2. Restore the controller backup onto the gateway, or use the old controller's site
   export / device migration so the APs re-inform to the gateway. Confirm all 3 APs show
   up as adopted.
3. Main network: `192.168.1.1/24`, no DNS features (ad blocking, content filtering)
   enabled. Prepare its DHCP server but **leave it off** for now: pool `.21`–`.254`,
   DNS `192.168.1.2` and `192.168.1.3`, domain `lan`, lease 24 h, the vacuum's
   reservation (`70:c9:32:b1:f0:d6` → `192.168.1.114`).
4. A day before the swap, lower the Technitium scope's lease time to 1 h
   (`leaseTimeHours` in `vars.yml`, then the `technitium-setup` playbook), so clients
   move over quickly.
5. Swap: ONT Ethernet → gateway WAN port, a gateway LAN port → a QNAP 2.5G port.
6. DHCP cutover, back to back so two servers never hand out the same pool:
   set the Technitium scope to `enabled: false` and run the playbook, then turn on the
   gateway's DHCP server. Clients move as their leases expire, or at once on reconnect.
   The role disables a scope set to `enabled: false` (`_dhcp_scope.yml`); dropping the
   scope from the list instead would leave it running on the server.
7. Add the `lan` forwarder zone to Technitium (role extension, see [DHCP](#dhcp)) and
   check `snyssen-windows.lan` resolves.
8. Check: clients get leases from the gateway, resolve through `.2`/`.3`, reach the
   internet; Tailscale direct connections still establish (`tailscale status`, no
   `relay`); speedtest-tracker shows ~1 Gbps.
9. Once the cutover has held, keep the scope declared but disabled (or delete it in the
   web UI before removing it from `vars.yml`), and update
   `docs/architecture/network.md` (LAN addressing, the DHCP section of node failure).
10. Set up [backups](#backups) before retiring anything on apps-01.

### Phase 2: IoT VLAN, Wi-Fi only

Unmanaged switches normally forward 802.1Q-tagged frames untouched, so the
gateway → QNAP → AP path can carry VLAN 30 without a managed switch. **Verify this on the
QSW-2104-2T** with a test SSID before moving any device.

1. Create the IoT network (VLAN 30) and an IoT SSID on the APs bound to it. 2.4 GHz
   enabled; WPA2 if older devices need it.
2. hypervisor-01: add a VLAN interface on `lan0` (`lan0.30`) and a bridge `br-iot` over
   it, no host IP on it, in `nix/hosts/hypervisor-01/network.nix`. (Alternative:
   make `br0` VLAN-aware and tag the VM's port. Two bridges is simpler with libvirt.)
3. Add a second NIC on `br-iot` to `haos` in `ansible/hosts/host_vars/hypervisor-01/vars.yml`
   and reprovision (`just hypervisor-provision-vms hypervisor-01`). Give it the static
   IoT address in HAOS.
4. Turn on the gateway's DHCP for the IoT network (DNS `192.168.1.2`, `.3`), outside
   `haos`'s static address.
5. Firewall rules as in [Firewall](#firewall-zone-based). Start IoT → Internet as
   **allow + log**, watch a week of flows, then switch to default-deny with the
   exceptions found.
6. Move devices to the IoT SSID one at a time, re-pointing their Home Assistant
   integrations to the new addresses.

Known limit until Phase 4: wired IoT devices stay on the main LAN, and any wired machine
could tag itself onto VLAN 30.

### Phase 3: visibility

- **UniFi itself**: per-client traffic identification, flow logs and per-client/per-app
  blocking cover "is this device talking to the cloud".
- **Metrics**: add [unpoller](https://github.com/unpoller/unpoller) to the monitoring
  stack (`nix/hosts/apps-01/compose/monitoring/`), scraped by Prometheus, with its
  Grafana dashboards. Use a read-only local account or an API key.
- **Logs**: ship the gateway's syslog (firewall and IDS events) into Loki. The monitoring
  stack has no syslog receiver today: add one (Grafana Alloy, or Vector) listening on a
  LAN port, forwarding to Loki.
- **Flow history** (optional): if the gateway firmware supports NetFlow/IPFIX export, feed
  it to a collector for per-connection history.
- Technitium's query logs already say which domains each client asks for; with port 53/853
  blocked, firewall logs show anything that tries to get around it.
- Gatus: add a check for the gateway (`192.168.1.1`), remove the `unifi` one.

### Phase 4: managed switch (later)

A managed switch puts wired IoT devices on VLAN 30 and stops untrusted ports from
tagging themselves. A UniFi multi-gig switch keeps VLAN and port profiles in the same
controller; it needs 2.5G ports and at least one 10GBASE-T (or SFP+) port to replace a
QNAP without losing the 10G links. Planned NIC upgrades on hypervisor-01 and backup make
the 10G ports worth keeping.

## Backups

Today the controller's own `.unf` autobackups land in
`/var/lib/app-data/unifi/config/data/backup`, which the `unifi` plan in
`nix/hosts/apps-01/backrest.nix` sends to restic. On the gateway, keep that path into
restic by pulling the files to apps-01:

1. **On the gateway**: enable the Network app's scheduled autobackups (e.g. weekly, keep
   several), and SSH with a dedicated password. Stored locally only, so useless if the
   gateway itself dies: hence the pull.
2. **On apps-01**: a systemd service + timer (e.g. daily, in a new
   `nix/hosts/apps-01/unifi-gateway-backup.nix`) that `rsync`s the autobackup directory
   (typically `/data/unifi/data/backup/autobackup/` on UniFi OS; confirm on the device)
   into `/var/lib/app-data/unifi-gateway/backups`.
   - The SSH password goes in SOPS (a new `nix/hosts/apps-01/data/unifi-gateway.yaml`),
     used through `sshpass`. Keys added by hand to UniFi OS have historically not
     survived firmware updates, so don't rely on them; pin the gateway's host key in
     the job (`known_hosts` file in the repo) rather than accepting it blindly.
   - The job ends with `gatus-push <key> true|false`, with a matching external endpoint
     in `gatus-config.nix`, so a stale or failing pull alerts like the other pushed jobs.
3. **Point the existing `unifi` backrest plan** at the new directory, keeping the plan
   name so restores stay `backrest-restore unifi`, and off-site copies keep going.

Notes:

- A `.unf` holds the Wi-Fi passphrases and the PPPoE credentials. Its own encryption
  uses a publicly known key: treat it as plaintext. It only ever sits in restic (encrypted)
  and on apps-01's encrypted disk.
- UniFi **cloud backups** (to the UI.com account) can stay on as a second copy. That puts
  the config with Ubiquiti; acceptable or not is a choice, it is not needed for this plan.
- If [Terraform](#configuration-as-code) is adopted, networks, Wi-Fi and firewall rules
  are in git too: a second record, not a substitute for the `.unf`.
- Restore drill once: restore a pulled `.unf` onto the gateway (or a throwaway
  self-hosted controller) to prove the chain works.

### Retire the self-hosted controller

Once every device is adopted by the gateway and has been stable for a while:

- [ ] Remove `nix/hosts/apps-01/compose/unifi/` and its import.
- [ ] Remove the `unifi-inform`, `unifi-stun`, `unifi-discovery` entrypoints from
      `compose/reverse-proxy`.
- [ ] Remove the `unifi` Gatus check and dashboard shortcut.
- [ ] Remove `nix/hosts/apps-01/data/unifi.yaml` and its `.sops.yaml` rule if any.
- [ ] Remove the `unifi` DNS record(s) from the Technitium vars.
- [ ] Check the `unifi` backrest plan points at the gateway pull (see [Backups](#backups))
      and has a recent snapshot, then delete `/var/lib/app-data/unifi` on apps-01. The
      old controller's backups stay in restic's history.
- [ ] Update `docs/services/index.md` and `docs/architecture/network.md`.

## Configuration as code

There is no official declarative tool for UniFi. Options:

- **Terraform**, with the community provider
  [`filipowm/unifi`](https://github.com/filipowm/terraform-provider-unifi) (an active fork
  of the abandoned `paultyng/unifi`). It covers networks, WLANs, port profiles, users
  (DHCP reservations) and, at least experimentally, zone-based firewall zones and
  policies. It would live in `terraform/unifi/` with the existing state backend and run
  through `just tf unifi …`.
  Caveats: it drives UniFi's undocumented internal API, so controller upgrades can break
  it; coverage is partial (IDS/IPS, traffic rules, some newer settings may be missing);
  it needs a local admin account. Verify zone policy support against the current
  release before relying on it.
- **Official UniFi API** (local API key, `X-API-Key`, `/integration/v1/`): documented and
  stable, but aimed at reading state and a few actions, not at owning the configuration.
  Fine for unpoller-style monitoring and scripts.
- **UI only**, with the gateway's scheduled backups as the record.

Suggested split: Terraform for the parts that matter and rarely change (networks,
VLANs, WLANs, firewall zones and policies, DHCP reservations),
the UI for everything else. Import the Phase 1/2 UI-made config into Terraform afterwards
(`terraform import` / `import` blocks) rather than building from Terraform on day one.

## Agent access (MCP)

Community MCP servers exist, none official. The most complete is
[`sirkirby/unifi-mcp`](https://github.com/sirkirby/unifi-mcp) (`unifi-network-mcp`
on PyPI); others are `enuno/unifi-mcp-server` and `philipvanlewis/unifi-mcp-server`.

If added, mirror the Grafana MCP setup:

- register it in `.mcp.json`, launched through `direnv exec`, with a **pinned version**
  (not `@latest`), so Renovate owns bumps;
- give it a **dedicated read-only** local account (or a read-only API key), stored in
  `.envrc.private` by a `just unifi-mcp-setup` recipe like `grafana-mcp-setup`;
- disable mutating tools if the server allows it. Any change to the network goes through
  Terraform or the UI, reviewed, as for the rest of the live infrastructure.

There is no official CLI. Besides the MCP and `curl` against the API, the gateway is
reachable over SSH for read-only diagnostics (`tcpdump`, `conntrack`), useful for egress
investigations. Changes made there are not persistent and are overwritten by the
controller.

## Open questions

- Proximus TV: kept or not? Decides whether the b-box stays.
- IoT VLAN ID and subnet.
- Terraform for UniFi: worth the maintenance, given the provider's partial coverage?
- Does Proximus deliver IPv6 by prefix delegation over PPPoE, and should the IoT VLAN get
  IPv6 (Matter/Thread needs link-local IPv6 only, which works regardless)?
