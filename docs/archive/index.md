# Archive

> [!WARNING]
> Everything in this section is **obsolete**. It is kept because it records why the
> infrastructure looks the way it does, not as instructions. Hosts, paths and commands in
> it may no longer exist.

- **[apps VM migration plan](apps-migration-plan.md)** — the architecture decisions and
  per-stack record of moving the Ansible-managed bare-metal apps server (`snyssen.be`)
  onto the NixOS VM that became `apps-01`. The place to look for *why* a stack was set up
  the way it is.
- **[Phase B — production cutover](apps-migration-phase-b.md)** — the runbook for the
  cutover itself (completed 2026-11-23): reinstalling the old box as `hypervisor-01`,
  importing production's data and switching over.
- **[Streaming stack overhaul](streaming-overhaul.md)** — the switch from Transmission
  to qBittorrent, decluttarr and qbit_manage for the torrent lifecycle, Configarr for
  the \*arr settings, and the truncated-music investigation (closed 2026-12-18). The
  stack as it is: [Streaming](../services/streaming.md).
- **[Data retention](retention.md)** — the inventory of every store that grows on its
  own, and the retention policy given to each: Loki, Prometheus's size cap, Synapse
  remote and bridged media, the binary cache, ingress's Traefik logs, backup depth
  (closed 2026-12-20). The one step left, forgetting the last autorestic snapshots, is in
  [Backups](../operations/backups.md#forgetting-old-snapshots-by-hand).

A plan from [Plans](../plans/index.md) that has been carried out lands here if its
record is worth keeping; otherwise it is deleted.

The legacy Ansible code (the `container_*` roles, backup playbooks, inventories) was
removed after the cutover; it is in the git history before that removal.
