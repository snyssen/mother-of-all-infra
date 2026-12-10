# Backrest declarative config — plan

Status: **Waiting on nixpkgs (2026-12-10).** Backrest 1.15.0 shipped on 2026-12-10. The
nixpkgs bump, [nixpkgs#600245](https://github.com/NixOS/nixpkgs/pull/600245), is still
open, and every input this flake uses is on 1.14.1.

## Goal

Move apps-01's Backrest to the *external config* mode added in 1.15.0:

- The config Nix renders is the only config. Backrest reads it and never writes it back,
  and the web UI can no longer edit repos, plans or users.
- Secrets are referenced by path (`${file:/run/secrets/...}`), not rendered into a
  `sops.templates` file. The config itself has no secrets, so it can live in the Nix store
  and be checked at build time.
- A config change reloads Backrest (`SIGHUP`) instead of restarting it, so a deploy no
  longer kills a backup that is running.

What stays the same: the options and generated commands of `nix/modules/nixos/backrest/`
(`backrest.repos`/`plans`/`users`, `backrest-restore`, `backrest-forget`, `mirrorOf`,
`stopUnits`) and apps-01's repos and plans in `nix/hosts/apps-01/backrest.nix`. Only how
`service.nix` hands the config to Backrest changes.

## Why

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

## What 1.15.0 provides

Checked against the `v1.15.0` tag: `internal/env/environment.go` and
`docs/src/cookbooks/declarative-config.md`. Note that PR #1465, which the release notes
link to, names the variable `BACKREST_EXTERNAL_CONFIG_PATH`. The code that shipped uses
`BACKREST_EXTERNAL_CONFIG`.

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

Also in 1.15.0, but not used here:

- New `/healthz` and `/readyz` endpoints.
- Renamed Prometheus metrics. We don't scrape Backrest's metrics.
- Bundled restic 0.20.0. The nixpkgs package always uses nixpkgs' `restic` instead.
- Docker container discovery, and the experimental rustic engine.

## Upstream Nix module: not waiting for it

The release says official Nix packaging is in progress. No NixOS module exists in nixpkgs,
and the request upstream ([backrest#816](https://github.com/garethgeorge/backrest/issues/816))
is open. The upstream docs do give a NixOS example: `pkgs.writeText` plus
`BACKREST_EXTERNAL_CONFIG` plus `${file:...}` plus `ExecReload`. That example is what
Phase 2 does.

An upstream module would only replace the `systemd.services.backrest` part of
`service.nix`. Our options, and the restore and forget commands built from them, would
stay on top either way. When one lands, consider having `service.nix` feed it instead of
defining the unit. That is not a reason to wait.

## Phase 0 — 1.15.0 available to the flake

How a nixpkgs change reaches each input of this flake:

1. **Merged to `master`.** The PR notification covers this. Nothing in the flake uses
   `master`.
2. **`nixos-unstable`** (`nixpkgs-unstable` input, `pkgs.unstable`): the channel
   advances only after Hydra builds the whole release set and its tests pass. That
   usually takes a few days and sometimes longer. Then Renovate's lock-file maintenance
   bumps `flake.lock`, so `pkgs.unstable.backrest` becomes 1.15.0 without any action from
   us.
3. **Stable** (`nixpkgs` input, `nixos-26.05`, giving `pkgs.backrest`): only through a
   separate *backport* PR to the release branch. It is opened when someone adds a
   `backport release-XX.YY` label to the original PR, or by hand. The label is often
   added by the package maintainer, but not always. nixpkgs#600245 carries none yet.
   Two things lower the chances:
   - 1.15.0 changes behaviour (stricter `${` handling), which makes reviewers hesitant
     about a backport.
   - 26.05 reaches end of life at the end of December 2026, so it is unlikely to get
     non-security backports at all. A backport, if any, would go to `release-26.11`.

**How to tell where it is:** open
[nixpk.gs/pr-tracker.html?pr=600245](https://nixpk.gs/pr-tracker.html?pr=600245). It
lists every branch and channel the merged commit has reached: `master`, `staging`,
`nixos-unstable-small`, `nixpkgs-unstable`, `nixos-unstable`, and, for a backport, the
`release-XX.YY` and `nixos-XX.YY` entries. For the backport itself, look for a
`[Backport release-26.11] backrest: 1.14.1 -> 1.15.0` PR. A check from the repo:

```sh
nix eval --raw .#nixosConfigurations.apps-01.pkgs.unstable.backrest.version   # after a lock bump
nix eval --raw .#nixosConfigurations.apps-01.pkgs.backrest.version
```

**Decision to make:** take Backrest from `pkgs.unstable` (one line in `service.nix`, and
it pulls in unstable's restic 0.20.0 through the wrapper), or wait for stable. Waiting for
stable probably means moving the flake to 26.11 first, which is a separate piece of work.
Leaning towards `pkgs.unstable.backrest`. Backrest is a standalone Go binary, and the
restore and forget commands keep using stable's `restic`. Both restic versions read the
same repository format.

## Phase 1 — bump without changing the mode

Ship the version bump alone first, so a problem in 1.15.0 can't be mistaken for a problem
in the new mode.

- Point `ExecStart` at 1.15.0 (Phase 0's decision). Change nothing else.
- Safe as is: our rendered file says `version = 6`, so Backrest runs its migration 007
  on start. It escapes any literal `${` in the secret fields, and nothing we store
  changes meaning.
- Verify:
  - The service starts.
  - A plan's backup runs.
  - The weekly check and prune heartbeats keep arriving in Gatus.
  - `backrest-restore --check` passes.

## Phase 2 — external config

All in `nix/modules/nixos/backrest/`, mostly in `service.nix`:

1. **Render with `pkgs.writeText` instead of `sops.templates`.** Where the code now uses
   `config.sops.placeholder.<secret>`, write `"\${file:${config.sops.secrets.<secret>.path}}"`.
   Every repo `password`, every `env` entry (`"B2_ACCOUNT_ID=\${file:...}"`), and each
   user's `passwordBcrypt`. Backrest runs as root, so it reads `/run/secrets` directly and
   needs no `LoadCredential`.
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
   `backrest --validate-config --external-config <file>`, and have the service depend on
   it, e.g. through `ExecStartPre` or a `system.checks` entry, so `nix build` fails on a
   config Backrest would reject. Without this check, an invalid file loaded by `SIGHUP`
   is only logged, and the old config keeps running unnoticed. To confirm: that it runs in
   the build sandbox without the `/run/secrets` files existing. The docs say this holds
   for `${file:...}` references, but only spell it out for `sync.identity`.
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

### Deploy and verify

1. `just nix-build apps-01`, which also runs the validation from step 6.
2. `just nix-remote-install switch apps-01`.
3. On apps-01:
   - `systemctl status backrest` is running.
   - `/var/lib/backrest/config/runtime.json` holds only `version`, `modno`,
     `externalConfigState` and the generated `sync.identity`. No secrets.
   - The old `config.json` symlink is gone.
4. In the UI:
   - The repos and plans are listed and the edit forms are disabled.
   - Snapshot history is still there: the oplog is keyed by the pinned GUIDs.
5. Run a plan's backup by hand. Its Gatus heartbeat should arrive.
6. Make a harmless config change, e.g. an exclude. Deploy it and confirm in the journal
   that Backrest *reloaded*, not restarted.
7. `backrest-restore --check`.

### Rollback

Revert the commit and redeploy. Before Backrest starts again in normal mode, delete
`/var/lib/backrest/config/runtime.json`: Backrest refuses that file without
`--external-config`. Phase 1's path (`config.json`, rendered by sops) comes back with the
revert. Nothing in either file is data: backups live in the restic repositories, and the
oplog in the data directory is kept.

## Optional follow-ups

- Point the Gatus check (`nix/hosts/apps-01/compose/monitoring/gatus-config.nix`,
  `gated "backrest" ...`) at `/readyz`, which checks that the oplog answers, instead of
  the UI root.
- Store the UI user's password as a plain bcrypt hash and drop the base64 step.
- If an upstream NixOS module lands, see whether `service.nix` can feed it rather than
  define the unit.

## Open questions

- **Minimum restic version.** Does 1.15.0 refuse restic older than a minimum? It matters
  only if Backrest ends up wrapped with stable's restic 0.18.1. Phase 1's build and first
  backup answer it.
- **Validation in the sandbox.** Does `--validate-config` accept `${file:...}` paths
  that don't exist at build time, for every field and not just `sync.identity`?
- **Old config on first start.** On the first external-mode start, does Backrest copy
  anything from an existing full `config.json`? Pointing `BACKREST_CONFIG` at a fresh
  path avoids the question.
