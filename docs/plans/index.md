# Plans

Designs and runbooks for work that has **not been carried out yet**. Nothing in this
section describes the infrastructure as it is: check the code before relying on any of it.

Once a plan is carried out, it leaves this section. Either it is deleted, with what still
matters folded into the regular pages (architecture, operations, services), or, when the
record of decisions is worth keeping, it moves to the [Archive](../archive/index.md) with
an obsolete banner.

- **[CrowdSec AppSec on ingress](crowdsec-appsec.md)** — putting CrowdSec's WAF in front
  of every public route, at the ingress host, with apps-01's engine doing the inspection.
  Not started.
- **[Rootless containers](rootless-containers.md)** — getting apps-01's containers off
  root (issue #322): first non-root under today's Docker, then a choice of rootless
  runtime. Inventory drafted.
- **[Backup server on NixOS](backup-server-nixos.md)** — moving the backup server off
  Ansible onto NixOS with btrfs, a monthly scrub and REST server auth (issue #52); starts
  the on-site backups from scratch unless a new disk is bought. Not started.
- **[NixOS 26.11 and Backrest 1.15](nixos-26.11-backrest-1.15.md)** — moving the flake
  from NixOS 26.05 to 26.11, and with it apps-01's Backrest to 1.15's read-only external
  config, with secrets referenced by file and reloads instead of restarts. Waiting for
  Backrest 1.15 to reach `nixos-26.11`.
- **[UniFi gateway and IoT VLAN](unifi-gateway.md)** — replacing the Proximus b-box with
  a UniFi Cloud Gateway (UCG-Max), retiring the self-hosted controller, an IoT VLAN
  reachable only from Home Assistant, and egress visibility and control. Hardware not
  bought yet.
- **[Post-quantum SOPS and a private secrets repo](sops-post-quantum.md)** — moving the
  SOPS files to a private repo mounted as a submodule, re-encrypting them to PQ-only age
  recipients still derived from the SSH host keys, and rotating the long-lived secrets
  left in public history. Not started.
- **[Data retention](retention.md)** — inventory of every store that grows on its own
  (logs, metrics, recordings, caches, backups), what already has a retention policy, and
  the policy to add where none exists. Inventory done.
- **[Streaming stack overhaul](streaming-overhaul.md)** — torrents removed once their
  media leaves the library, stuck-download cleanup, the switch to qBittorrent (for
  qbit_manage and decluttarr), and declarative
  \*arr configuration (Configarr). Tools evaluated, qBittorrent chosen.
- **[Recursive DNS on ingress](dns-recursion-ingress.md)** — replacing Technitium's
  Cloudflare forwarder (gone for Belgium on 2027-01-02) with Unbound recursing on the
  Gandi VPS, reached over DoT in the tailnet, so neither the ISP nor a public resolver
  sees or controls lookups. Not started; due before 2027-01-02.
