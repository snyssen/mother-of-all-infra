# NixOS 26.11 and Backrest 1.15 — plan

Status: **Waiting on nixpkgs (2026-12-12).** The work is ready to start once Backrest
1.15 reaches the `nixos-26.11` channel. NixOS 26.11 came out on 2026-12-03. Backrest
1.15.1 is in nixpkgs `master` ([nixpkgs#600245](https://github.com/NixOS/nixpkgs/pull/600245),
merged 2026-12-12). Its backport to 26.11,
[nixpkgs#601399](https://github.com/NixOS/nixpkgs/pull/601399), is still open, so
`nixos-26.11` still ships 1.14.1.

## Goal

One change, made once 1.15 is in 26.11:

1. **Move the flake from NixOS 26.05 to 26.11** (nixpkgs, home-manager, stylix). 26.05
   reaches end of life at the end of December 2026.
2. **Move apps-01's Backrest to the *external config* mode added in 1.15**, which 26.11
   brings in:
   - The config Nix renders is the only config. Backrest reads it and never writes it
     back, and the web UI can no longer edit repos, plans or users.
   - Secrets are referenced by path (`${file:/run/secrets/...}`), not rendered into a
     `sops.templates` file. The config itself has no secrets, so it can live in the Nix
     store and be checked at build time.
   - A config change reloads Backrest (`SIGHUP`) instead of restarting it, so a deploy no
     longer kills a backup that is running.

Why together: the Backrest upgrade arrives with the NixOS bump, and 1.15 is the version
the new mode needs. Doing both in one change means Backrest never runs 1.15 in its old
mode, and apps-01 takes a single deploy.

What stays the same: the options and generated commands of `nix/modules/nixos/backrest/`
(`backrest.repos`/`plans`/`users`, `backrest-restore`, `backrest-forget`, `mirrorOf`,
`stopUnits`) and apps-01's repos and plans in `nix/hosts/apps-01/backrest.nix`. Only how
`service.nix` hands the config to Backrest changes.

## Phase 0 — wait for Backrest 1.15 in `nixos-26.11`

### The Renovate PR

Renovate opened the 26.05 bump itself (#218, branch `renovate/nixpkgs-26.x`), moving
nixpkgs, home-manager and stylix in one commit. It stopped seeing new NixOS releases in
July 2026, when `comin` came in:

- `comin` pulls in `treefmt-nix`, which has its own nixpkgs on `nixpkgs-unstable` that
  doesn't follow ours.
- In `flake.lock`, that copy took the node name `nixpkgs`, and ours became `nixpkgs_2`.
- Renovate looks inputs up by node name, so it read our nixpkgs as a moving
  `nixpkgs-unstable` ref with no release to propose. The dependency dashboard showed
  exactly that: `nixpkgs nixpkgs-unstable`.

Fixed on 2026-12-12 with `comin.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs"` in
`flake.nix`. Expect the 26.11 PR shortly after that fix is merged.

- **Not before 1.15 is in.** Leave the PR open until the backport has reached the
  channel (below).
- **It may come inside the non-major group.** 26.05 → 26.11 is not a major bump, so under
  `group:allNonMajor` it may land in the routine "update all non-major dependencies" PR
  rather than a PR of its own. If it does, take it out of that group, for instance with a
  `packageRules` entry for the three inputs, so the routine group stays mergeable.

### When 1.15 reaches `nixos-26.11`

A nixpkgs change reaches a channel in stages:

1. **The release branch.** Here, merging #601399 into `release-26.11`.
2. **The channel.** `nixos-26.11` moves forward only after Hydra has built the release set
   and its tests pass. That usually takes a few days.
3. **Our lock file.** Renovate's next run (or the 26.11 PR, rebased) picks up the new
   revision.

Open [nixpk.gs/pr-tracker.html?pr=601399](https://nixpk.gs/pr-tracker.html?pr=601399): it
lists every branch and channel the merged commit has reached. Ready when it shows
`nixos-26.11`. On the PR's branch:

```sh
nix eval --raw .#nixosConfigurations.apps-01.pkgs.backrest.version   # 1.15.1 or later
```

## Part 1 — NixOS 26.11

Assessed on 2026-12-12: all nine hosts evaluated against `nixos-26.11` plus home-manager
and stylix `release-26.11`, in a scratch copy of the repo, without touching our lock
file.

### Changes

- **`flake.nix`:**
  - nixpkgs: `nixos-26.05` → `nixos-26.11`.
  - home-manager: `release-26.05` → `release-26.11`.
  - stylix: `release-26.05` → `release-26.11`. Also change the URL from
    `github:danth/stylix` to `github:nix-community/stylix`. The project moved and the old
    URL only works through a redirect.
- **`sweethome3d.application` → `sweethome3d`** in `nix/hosts/gaming/users/snyssen.nix`
  and `nix/hosts/purplehaze/users/snyssen.nix`. The old name now errors, and it is the
  only thing stopping those two hosts from evaluating.

With those changes, every host evaluates with no new warnings. purplehaze's stylix
warning about Qt (`platform` other than `qtct`) already appears on 26.05. An apps-01
dry-run build fetches everything from the binary cache (1.5 GiB), apart from our own
`argunix` and the per-host config files.

### Release notes: what touches us

From the backward-incompatibilities section, the entries for options we use. None of
them failed evaluation. The first two only show at run time:

- **CrowdSec module rewritten.** We only use `services.crowdsec-firewall-bouncer` (module
  `crowdsec-firewall-bouncer.nix`, on apps-01 and ingress). After deploying, check that
  the bouncer is connected to the LAPI and its decisions still land in the firewall.
- **Syncthing** (`services.syncthing`, apps-01) now applies settings with partial
  updates instead of full replacements. Upstream calls it a fix. Check the merged config
  is unchanged after deploying.
- **`dhcpcd` hardening.** No impact: gaming disables `dhcpcd`, and hypervisor-01 uses
  systemd-networkd.

26.11 also brings restic 0.20.0 (from 0.18.1). That covers the restic Backrest is wrapped
with and the one `backrest-restore` and `backrest-forget` use, so both run the same
version. The repository format is unchanged.

## Part 2 — Backrest external config

### What 1.15 provides

Checked against the `v1.15.0` tag: `internal/env/environment.go` and
`docs/src/cookbooks/declarative-config.md`. Note that PR #1465, which the release notes
link to, names the variable `BACKREST_EXTERNAL_CONFIG_PATH`. The code that shipped uses
`BACKREST_EXTERNAL_CONFIG`. Recheck against the 1.15.1 changelog before starting.

- **`BACKREST_EXTERNAL_CONFIG`** (or `--external-config <file>`): path to an
  authoritative JSON file. Backrest never writes to it.
- **Who owns which field:**

  | Mode | Fields | In our file? |
  |---|---|---|
  | External only | `instance`, `repos`, `plans`, `auth`, `sync.authorizedClients`, `sync.knownHosts` | Yes: everything we declare today |
  | Runtime only | `version`, `modno`, `externalConfigState` | **Must not appear**, or the file is rejected |
  | Pinnable | `sync.identity`, `repos[].guid`, Docker runtime metadata | Optional. If set, it wins and is read-only. If not, Backrest generates it and keeps it in `config.json` |
  | Forbidden | `sync.pairingTokens`, `repos[].originInstanceId`, `sync.knownHosts[].initialPairingSecret` | No |

- **`config.json` (`BACKREST_CONFIG`)** keeps only the runtime fields. Once Backrest has
  started in external mode, it refuses to start from that `config.json` without
  `--external-config`.
- **Read-only UI and API.** The calls that change config (`SetConfig`, `AddRepo`,
  `RemoveRepo`, pairing) are refused. Still allowed: running backups, checks, prunes,
  forgets and restores, browsing snapshots, viewing logs, and pausing a plan until the
  next restart.
- **Secrets by reference** on `repos[].uri`, `password`, `env`, `flags`,
  `auth.users[].passwordBcrypt`, `sync.identity.ed25519priv` and hook URLs and tokens:
  - `${VAR}` reads an environment variable.
  - `${file:/path}` reads a file, at most 1 MiB, with the trailing newline trimmed.
  - `$${` writes a literal `${`.
  - A reference that cannot be resolved fails that repo, and values are redacted from
    logs. Hook *commands* are not expanded.
- **`passwordBcrypt` accepts a raw `$2b$...` hash.** The base64-of-bcrypt encoding the
  module documents today still works.
- **`backrest --validate-config --external-config <file>`** checks the file offline.
  `SIGHUP` reloads it. If the new file is invalid, Backrest logs the error and keeps
  running on the old one.
- **Pinned repo GUIDs.** With `guid` set, a repo's `uri` can change. Without it,
  changing a URI fails on purpose. We already pin every `guid`.

Also in 1.15, but not used here:

- New `/healthz` and `/readyz` endpoints (see the follow-ups).
- Renamed Prometheus metrics. We don't scrape Backrest's metrics.
- Docker container discovery, and the experimental rustic engine.

### Why change

How it works today (`service.nix`): the repos, plans and users are rendered into
`/var/lib/backrest/config/config.json` through `sops.templates`, which puts the secrets
in the file. Backrest treats that file as its own:

- It rewrites the file on every start, for instance adding its multihost `sync`
  identity.
- Its UI can edit repos and plans. The edits hold until the next deploy silently
  overwrites them.
- A config change restarts the service (`restartTriggers`), killing any backup in
  progress.
- A config Backrest rejects shows up only when the service fails to start on apps-01.

### Upstream Nix module: not waiting for it

The release says official Nix packaging is in progress. No NixOS module exists in nixpkgs,
and the request upstream ([backrest#816](https://github.com/garethgeorge/backrest/issues/816))
is open. The upstream docs do give a NixOS example: `pkgs.writeText` plus
`BACKREST_EXTERNAL_CONFIG` plus `${file:...}` plus `ExecReload`. That example is what
the changes below do.

An upstream module would only replace the `systemd.services.backrest` part of
`service.nix`. Our options, and the restore and forget commands built from them, would
stay on top either way. When one lands, consider having `service.nix` feed it instead of
defining the unit.

### Changes

All in `nix/modules/nixos/backrest/`, mostly in `service.nix`:

1. **Render with `pkgs.writeText` instead of `sops.templates`.** Where the code now uses
   `config.sops.placeholder.<secret>`, write `"\${file:${config.sops.secrets.<secret>.path}}"`.
   That covers every repo `password`, every `env` entry (`"B2_ACCOUNT_ID=\${file:...}"`),
   and each user's `passwordBcrypt`. Backrest runs as root, so it reads `/run/secrets`
   directly and needs no `LoadCredential`.
2. **Drop `version = 6`** from the rendered file. It is a runtime-only field and would be
   rejected.
3. **Keep `instance` and each repo's `guid`** in the file. `guid` is pinnable, and pinning
   it is what lets the backup server plan change the on-site repo's URI. Leave
   `sync.identity` unset: we don't use multihost, and Backrest keeps the identity it
   generates in `config.json`.
4. **Environment:**
   - `BACKREST_EXTERNAL_CONFIG = <rendered file>`.
   - `BACKREST_CONFIG` moves to a new path in `paths.nix`, e.g.
     `/var/lib/backrest/config/runtime.json`, so Backrest starts with a fresh runtime file.
   - The old `config.json` path is a symlink sops-nix pointed at
     `/run/secrets/rendered/`. Check that it is gone after the switch, and delete it if it
     is still there.
5. **Reload, don't restart:**
   - Replace `restartTriggers` with `reloadTriggers = [ <rendered file> ]`.
   - Add `ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID"`.
   - A change of package still needs a restart. Keep `restartTriggers` on the package, or
     rely on the `ExecStart` path change, which NixOS already treats as a restart.
6. **Validate at build time.** Add a `runCommand` that runs
   `backrest --validate-config --external-config <file>`, and make the host depend on it,
   e.g. through a `system.checks` entry, so `nix build` fails on a config Backrest would
   reject. Without this check, an invalid file loaded by `SIGHUP` is only logged, and the
   old config keeps running unnoticed. To confirm: that it runs in the build sandbox
   without the `/run/secrets` files existing. The docs say so for `${file:...}`
   references, but only spell it out for `sync.identity`.
7. **Clean up the documentation:**
   - Remove the "Backrest rewrites config.json" comments in `default.nix` and
     `service.nix`.
   - Update the `sops.templates` wording in `docs/operations/backups.md` ("Backrest on
     apps-01"), and note that the UI is read-only for config.
   - Optionally simplify the `passwordHashSecret` description (a raw bcrypt hash now
     works). Changing the stored secret is a separate, optional step.

`restore.nix` and `forget.nix` don't change. They read the sops secret paths directly,
never the rendered config.

### Pre-flight: `${` in existing secrets

In external mode nothing escapes our values: a `${` inside a repo password, a B2 key or
the user hash would be read as a reference and fail. Secrets made with `sops-gen-secret`
are alphanumeric. The repo passwords and B2 keys inherited from autorestic are the ones to
check, without printing them:

```sh
sops decrypt --extract '["backrest"]' nix/hosts/apps-01/data/common.yaml | grep -c '\${'
```

`0` is the expected result. If not, write that `${` as `$${` in the rendered value, or
rotate the secret.

## Deploy and verify

1. Build every host: `just nix-build <host>` for each of them. On apps-01 this also runs
   the Backrest config validation.
2. Deploy the hosts with the least at stake first: the desktops and
   `technitium-secondary`, then ingress, then apps-01.
   `just nix-remote-install switch <host>` for the servers.
3. **Every host:** it boots, and `systemctl --failed` is empty.
4. **ingress and apps-01:** the CrowdSec bouncer is connected to the LAPI and its
   decisions are in the firewall.
5. **apps-01, Syncthing:** folders and devices are unchanged and syncing.
6. **apps-01, Backrest:**
   - `systemctl status backrest` is running, and `backrest --version` reports 1.15.x.
   - `/var/lib/backrest/config/runtime.json` holds only `version`, `modno`,
     `externalConfigState` and the generated `sync.identity`. No secrets.
   - The old `config.json` symlink is gone.
   - In the UI, the repos and plans are listed and the edit forms are disabled. Snapshot
     history is still there: the oplog is keyed by the pinned GUIDs.
   - Run a plan's backup by hand. Its Gatus heartbeat should arrive.
   - Make a harmless config change, e.g. an exclude. Deploy it and confirm in the journal
     that Backrest *reloaded*, not restarted.
   - `backrest-restore --check`.
   - Over the following week, the check and prune heartbeats keep arriving in Gatus.

## Rollback

- **A whole host:** boot the previous generation, or revert the commit and redeploy.
- **apps-01 back to the old Backrest mode:** before Backrest starts again in that mode,
  delete `/var/lib/backrest/config/runtime.json`, because Backrest refuses that file
  without `--external-config`. The sops-rendered `config.json` comes back with the
  revert.

Nothing in either Backrest file is data: backups live in the restic repositories, and the
oplog in the data directory is kept.

## Optional follow-ups

- Point the Gatus check (`nix/hosts/apps-01/compose/monitoring/gatus-config.nix`,
  `gated "backrest" ...`) at `/readyz`, which checks that the oplog answers, instead of
  the UI root.
- Store the UI user's password as a plain bcrypt hash and drop the base64 step.
- If an upstream NixOS module lands, see whether `service.nix` can feed it rather than
  define the unit.

## Open questions

- **Validation in the sandbox.** Does `--validate-config` accept `${file:...}` paths
  that don't exist at build time, for every field and not just `sync.identity`?
- **Old config on first start.** On the first external-mode start, does Backrest copy
  anything from an existing full `config.json`? Pointing `BACKREST_CONFIG` at a fresh
  path avoids the question.
- **How Renovate groups the 26.11 PR.** Its own PR or inside the non-major group (see
  Phase 0).
