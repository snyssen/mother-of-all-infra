{ lib, ... }:
# Host-wide guard against a runaway container, in place of per-container memory limits.
#
# The compose stacks set no `mem_limit`. A limit sized from a guess starves the container
# into swap long before it protects anything (the dashboard spent weeks answering in ~2s
# that way), while a missing one lets a leak drag the whole host into swap. systemd-oomd
# covers the second case without the first: it watches memory pressure (PSI) on
# system.slice, which holds every container (as docker-<id>.scope) and every system
# service. Once the slice spends more than 80% of its time stalled on memory for 30s,
# it kills the descendant cgroup with the most reclaim activity: one whole container,
# which Docker then restarts (`restart: unless-stopped`).
#
# Only pressure-based killing. Swap-based (ManagedOOMSwap, on the root slice) would fire
# at 90% swap used, and this host routinely keeps most of its swap full of idle pages
# with gigabytes of RAM still free.
#
# Alerts: SystemdOomdKill (Loki) for these kills, KernelOomKill (Prometheus) for the
# kernel's own OOM killer, if things ever get that far.
let
  # What keeps the host reachable and observable: never chosen as the victim.
  protectedUnits = [
    "docker" # killing it would take every container down at once
    "sshd"
    "tailscaled"
    "systemd-journald"
    "alloy" # ships the logs and metrics that show what happened
  ];
in
{
  systemd.oomd = {
    enable = true;
    enableSystemSlice = true; # ManagedOOMMemoryPressure=kill, limit 80%
    settings.OOM.DefaultMemoryPressureDurationSec = "30s";
  };

  systemd.services = lib.genAttrs protectedUnits (_: {
    serviceConfig.ManagedOOMPreference = "omit";
  });
}
