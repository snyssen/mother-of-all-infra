# Post-quantum SOPS and a private secrets repo — plan

Status: **Not started (2026-12-12).** Facts checked on that date are marked as such.

## Goal

Every SOPS file in this repo is encrypted only to classical X25519 age recipients, and
the repo is **public**. Anyone can already copy every ciphertext in its history and keep
it until X25519 can be broken ("harvest now, decrypt later"). This plan:

1. **Moves the encrypted files to a private repo**, mounted here as a git submodule at
   `secrets/`. Future ciphertexts, and the secret *names*, which SOPS stores in
   plaintext, stop being published.
2. **Re-encrypts everything to post-quantum (PQ) age recipients only**, using age's
   hybrid ML-KEM-768 + X25519 keys (`age1pq1…`).
3. **Keeps hosts' decryption keys derived from their SSH host keys**, as today, so there
   is still one key per host to manage. The derivation changes, because the current one
   cannot give a PQ key (see [Phase 2](#phase-2-ssh-derived-pq-age-keys)).
4. **Rotates the secrets that would still do harm years from now.** Steps 1–3 cannot
   protect the ciphertexts already in public history.

### Why now, and how urgent

On 2026-12-02 the NSA, CISA and ONCD said AI models had made "discoveries that impact
the security of some cryptography currently in use". They named no algorithm and said
there is no "immediate and widespread threat". The same day, eight companies, including
Anthropic, Cloudflare and Google, backed moving to the NIST PQ standards as soon as
possible. Separately, Cloudflare explains that a lattice attack published on 2026-11-30
is impractical against ML-KEM and ML-DSA. So: move off classical key exchange, without
panic. Encryption and key exchange come first, because they can be broken after the
fact. Signatures can wait.

The rest of the infrastructure was checked on 2026-12-03. Public HTTPS already negotiates
`X25519MLKEM768`, and OpenSSH 10.6 defaults to `mlkem768x25519-sha256`. SOPS is the one
weak spot that can be fixed. Tailscale (WireGuard) and providers' TLS are at risk too,
but only their vendors can change them.

## What was checked (2026-12-12)

| Fact | Result |
|---|---|
| age / sops in the pinned nixpkgs | 1.3.2 / 3.13.3. A local `age-keygen -pq` key round-trips through `sops -e`/`-d` |
| sops-nix's `sops-install-secrets` | Contains age's PQ identity parser (the `AGE-SECRET-KEY-PQ-` prefix is in the binary). Decryption on a real host is still untested |
| Nix 2.34 and submodules | Tested with throwaway repos, see [Renovate and CI](#renovate-and-ci). `inputs.self.submodules = true` breaks locking in CI. Asking for `.?submodules=1` at build time does not |
| OpenSSH 10.6 | Has a PQ key type, `ssh-mldsa44-ed25519`, but it only signs and cannot yield an encryption key |
| `cache.snyssen.be` | Not reachable from the internet: ingress has no route for it (`nix/hosts/ingress/traefik-configuration.nix`). Even on the LAN and tailnet it doesn't list its contents (S3 `list-type=2` → `NoSuchKey`). The encrypted files that sops-nix copies into host closures therefore stay internal |
| Encrypted files | 44: 39 under `nix/hosts/*/data/` (28 of them apps-01's), 4 under `ansible/hosts/host_vars/*/`, 1 under `homeassistant/home/` |
| `.sops.yaml` | 11 recipients, all X25519 age. The `pgp:` lists are empty |
| References | 177 `sopsFile`-style references under `nix/`, all relative paths (`./data/…`, `../../data/…`) |

Background reading: [sighery's write-up](https://sighery.com/posts/migrating-sops-nix-secrets-to-post-quantum-cryptography/)
of the same migration, and the posts it links. It uses standalone `age-keygen -pq` host
keys, which this plan avoids. It keeps the secrets in a private flake input; this plan
uses a submodule instead.

## Decisions

- **A submodule, not a flake input.** Secrets stay in the working tree, so `just sops-*`
  and editing in place keep working, and the gitlink pins the commit. A flake input would
  need either `--override-input` for local work or a `flake.lock` bump for every change.
  Both options need two commits per secret change. A flake input also breaks Renovate's
  lock file maintenance (see below).
- **No `inputs.self.submodules = true`. Builds ask for submodules explicitly**
  (`.?submodules=1`), so anything that only locks or reads `flake.lock` never needs the
  private repo. See [Renovate and CI](#renovate-and-ci).
- **Hosted on GitHub as a private repo, not on Forgejo.** Forgejo runs on apps-01.
  Rebuilding apps-01 would then need apps-01 running just to fetch its own secrets.
- **`.sops.yaml` stays in the public repo.** It only holds public keys and path rules,
  and `sops` finds it by walking up from the current directory, so running from the repo
  root keeps working.
- **No history rewrite.** Forks, clones and archives (GH Archive, Software Heritage)
  already hold the old ciphertexts. Rotation ([Phase 4](#phase-4-rotation)) is what
  actually makes them worthless.
- **PQ-only recipients.** SOPS wraps the data key once per recipient. A single X25519
  recipient left on a file makes the whole file breakable again, so files never mix
  recipient types for longer than a single deploy.
- **The breakglass key is a plain `age-keygen -pq` key**, kept in the password manager.
  It is the offline fallback, so it must not depend on any SSH key.

### Renovate and CI

Renovate and the GitHub workflows must keep working **without** access to the private
repo. They should never get that access. Tested on 2026-12-12 with throwaway repos: a
public flake, a dependency input to re-lock, and a "private" submodule made unreachable
before cloning without submodules, as Renovate and `actions/checkout` do.

| Setup | `nix flake update` (Renovate lock maintenance) | `nix flake lock` (`renovate-relock.yml`) | Local build |
|---|---|---|---|
| Submodule + `inputs.self.submodules = true` | ❌ fetches the submodule, fails | ❌ same | ✅ |
| **Submodule, built with `.?submodules=1`** (chosen) | ✅ | ✅ | ✅ A plain `.` fails loudly ("not tracked by Git"), never silently without secrets |
| Private flake input (`flake = false`) | ❌ tries to update it, fails | ✅ | ✅ |

With the chosen setup:

- **Hosted Renovate**: clones without submodules (`cloneSubmodules` defaults to `false`;
  leave it). The `nix` manager, `lockFileMaintenance`, and the regex manager for flake
  tags keep working. Its `git-submodules` manager is off by default, and must stay off:
  it would try to bump the gitlink, which needs access.
- **`renovate-relock.yml`**: runs `nix flake lock` on a checkout without submodules.
  Works as is.
- **`nix.yml`** (flake-checker): only reads `flake.lock`. Unaffected.
- **argunix**: evaluates `nixosConfigurations`, so it *does* need the secrets: it must
  evaluate with `?submodules=1` and credentials for the private repo. Open question, see
  [Phase 0](#phase-0-prerequisites).
- **comin**: its module exists (`nix/modules/nixos/comin.nix`) but no host enables it
  (checked 2026-12-12). If one ever does, it needs a token for the private repo, and it
  has to build with submodules.

## Phase 0: prerequisites

- [ ] Create the private repo (e.g. `snyssen/mother-of-all-infra-secrets`).
- [ ] **argunix**: check that its GitHub forge token can read the private repo, and that it
      can evaluate with submodules (`?submodules=1`, or its own submodule option). If the
      token can't read the repo, give argunix a read-only deploy key. Until this works,
      CI fails on every evaluation. Blocking: if argunix can't do this at all, rethink
      before Phase 1.
- [ ] Every machine that builds or deploys (workstations, argunix builders) needs read
      access, over SSH or `gh` auth.

## Phase 1: move the files to a submodule

No cryptographic change. The ciphertexts move as they are.

**Layout.** The submodule mirrors today's paths, so moving files is mechanical and
`path_regex` rules change only by prefix:

```text
secrets/
  nix/hosts/<host>/data/*.yaml
  ansible/host_vars/<host>/secrets.sops.yaml
  homeassistant/<instance>/secrets.sops.yaml
```

**Steps.**

1. Copy the files into the new repo with the layout above, then push.
2. In this repo, as one commit:
   - `git submodule add <url> secrets`. **Do not** set `inputs.self.submodules` (see
     [Renovate and CI](#renovate-and-ci)).
   - Make every build use `.?submodules=1`: the `nix-build`, `nix-build-cache*`,
     `nix-remote-install*` and `nix-check` recipes (with nh, give the installable, e.g.
     `nh os build '.?submodules=1' -H <host>`, which is untested), and local
     `nh os switch` (an alias or a `NH_FLAKE` value). Evaluating only attribute names,
     as `nix-remote-install-all` does, doesn't need it.
   - `git rm` the old files.
   - Replace the 177 relative references with a per-host directory. For example, add an
     option `sops.hostSecretsDir` to `nix/modules/nixos/sops.nix`, defaulting to
     `../../../secrets/nix/hosts/${config.system.name}/data`, and write
     `config.sops.hostSecretsDir + "/common.yaml"`. Keep them as **paths, not strings**:
     a path to a file with the same contents and name lands at the same store path.
   - Rewrite the `.sops.yaml` `path_regex` rules to the `secrets/…` prefixes.
   - Ansible: point `ansible/hosts/host_vars/<host>/secrets.sops.yaml` at the submodule
     with relative symlinks, so `community.sops` still finds them by location. If it
     doesn't follow symlinks, switch to explicit `vars_files`.
   - Paths in scripts: `scripts/hass-sync.sh` (`SECRETS_FILE`), `hypervisor/hypervisor.just`
     (`sops-set-stdin … ansible/hosts/host_vars/{{host}}/…`), and
     `scripts/sops-update-keys-all.sh`. That last one lists files with `git ls-files`,
     which does not descend into submodules; it needs `--recurse-submodules`.
   - Guards: extend `nix-check-untracked` in `nix/nix.just` and
     `scripts/git-main-safety-check.sh` to refuse when the submodule is dirty, when its
     `HEAD` differs from the gitlink, or when its `HEAD` isn't on a remote branch. A
     public commit pointing at an unpushed secrets commit breaks CI and fresh clones.
   - Docs: `AGENTS.md` (Layout, Secrets) and the README clone instructions
     (`git clone --recurse-submodules`, `git config submodule.recurse true`).

**Acceptance.**

- [ ] For every host, `nix eval --raw '.?submodules=1#nixosConfigurations.<host>.config.system.build.toplevel.drvPath'`
      gives the same result as `.#…` did before the move. If the references stayed paths,
      nothing should change at all.
- [ ] Same check from a fresh `git clone --recurse-submodules`, and from a clone
      *without* it. The second must fail loudly, not build without secrets.
- [ ] On a clone without the submodule (as Renovate sees it): `nix flake lock` and
      `nix flake update` both succeed.
- [ ] The next Renovate lock-maintenance PR and a flake-tag bump PR (relock workflow)
      both go green.
- [ ] `ansible-inventory --host <host>` shows decrypted values for all four Ansible hosts.
- [ ] `just hass-deploy` dry-run finds `secrets.sops.yaml`.
- [ ] argunix evaluates green.

## Phase 2: SSH-derived PQ age keys

### Why the current derivation can't simply be upgraded

`ssh-to-age` turns an Ed25519 *public* key into an X25519 recipient, using a property
specific to Curve25519. ML-KEM has no such link to any signature key, not even to
`ssh-mldsa44-ed25519`. So a PQ recipient can no longer be computed from the public SSH
key. The PQ identity has to be derived from the **private** key, on the machine that
holds it.

### The helper

A small Go program packaged in the flake (`nix/packages/sops-pq-key/`). Its spec:

1. Read an unencrypted OpenSSH Ed25519 private key (host:
   `/etc/ssh/ssh_host_ed25519_key`). For an operator's `~/.ssh/id_ed25519`, prompt for
   the passphrase.
2. Take the **32-byte seed** (`ed25519.PrivateKey.Seed()` after
   `ssh.ParseRawPrivateKey`).
3. Compute `HKDF-SHA256(ikm = seed, salt = "", info = "mother-of-all-infra/sops-age-pq/v1", L = 32)`.
4. Bech32-encode the result with the HRP `AGE-SECRET-KEY-PQ-` (upper case, 77
   characters), and check it with age's own identity parser.
5. Print the identity, or with `--public`, its `age1pq1…` recipient.

The key file is never stored on disk: it is recomputed at every activation.

!!! danger "Derive from the seed, never from the scalar"
    `ssh-to-age -private-key` outputs the Ed25519 **secret scalar**. Shor's algorithm
    recovers that scalar from the *public* SSH key, which `ssh-keyscan` hands to anyone,
    so anything derived from it is classical in disguise. The seed sits behind SHA-512,
    which Shor does not reverse. Check this with a test vector: a throwaway key with a
    known seed and its expected identity, committed alongside the helper.

### Host wiring (`nix/modules/nixos/sops.nix`)

- An activation script that runs before `setupSecretsForUsers` and `setupSecrets` (both
  are needed: blackfog, purplehaze and technitium-primary have `neededForUsers` secrets).
  It writes the identity to `/run/sops-nix-pq/key` (tmpfs, `0400 root`).
- `sops.age.keyFile = "/run/sops-nix-pq/key";` and `sops.age.generateKey = false;`.
  `generateKey` is `true` today, and with `keyFile` set it would write a classical key
  there.
- **Keep `sops.age.sshKeyPaths` during the transition.** sops-nix tries every identity it
  has, so a host decrypts both old and new files.
- Like today, the SSH host key has to exist before activation. Fresh hosts are no
  different from now.

### Recipes (replacing the `ssh-to-age` ones in `justfile`)

- `just sops-pq-recipient <host>`: runs the helper with `--public` on the host over SSH.
- `just sops-gen-privkey`: same signature as today, now runs the helper on
  `~/.ssh/id_ed25519` and writes `~/.config/sops/age/keys.txt`.
- `just sops-get-pubkey`: `age-keygen -y` already handles PQ identities.

### Real-world test on one host

**sninful** is a good first target: one secrets file holding one paperless API token.

1. Deploy the Phase-2 module there, with both identities.
2. Re-encrypt **only** `secrets/nix/hosts/sninful/data/secrets.yaml` to sninful's PQ
   recipient plus the operators' PQ keys.
3. Redeploy. Confirm the secret appears under `/run/secrets` and that activation logs
   no decryption errors.
4. Reboot. Confirm it comes back after a cold start (tmpfs key recomputed).

This is the step that confirms sops-nix decrypts `age1pq` keys on our pins. Stop here if
it doesn't.

## Phase 3: everything PQ-only

1. Deploy Phase 2 to every host: `just nix-remote-install-all switch`.
2. Generate operator keys with the helper, on each workstation. Generate the breakglass
   key with `age-keygen -pq` and store it in the password manager.
3. Collect host recipients with `just sops-pq-recipient <host>`.
4. Replace the 11 `.sops.yaml` anchors with their PQ recipients (each is about 2 kB,
   which is fine).
5. `just sops-update-keys-all` (interactive, no `--yes`), then one commit in the secrets
   repo and a submodule bump here.
6. Deploy everything. Check Gatus and activation logs, `ansible-inventory --host`, and
   `just hass-deploy`.
7. Remove `sshKeyPaths` (set `[ ]`) and the `ssh-to-age` recipes, then deploy again.

Rollback until step 7: revert the secrets repo to the classical commit and redeploy.
Hosts still hold both identities.

## Phase 4: rotation

All the old ciphertexts remain in public history, encrypted to X25519. Re-encryption
doesn't change that. Only replacing the **values** does. Prioritise by what would still
cause harm years from now. There is no deadline in days: no machine that breaks X25519
exists yet.

**Tier 1 — protects data long-term. Rotate, knowing what rotating actually changes:**

- **restic repo passwords** (`backrest/repos/*`, blackfog's `restic/<host>/password`).
  `restic key add/remove` doesn't change the repo's master key: anyone holding the old
  password *and* an old copy of the repo or its key files can still decrypt. B2 isn't
  public, so `key add` + `key remove` is the practical step. Full protection means a new
  repo filled with `restic copy`.
- **LUKS keys** (`libvirt_vm_luks_keys` in hypervisor-01's Ansible secrets). Changing a
  keyslot leaves the volume key untouched. `cryptsetup reencrypt` changes it online.
- **Keys that encrypt data at rest**: Authelia's `storage_encryption_key`, the mautrix
  bridges' `pickle_key`, paperless/nextcloud `secret_key`/`passwordsalt` (check each
  app's rotation procedure first; some invalidate sessions or data).
- **Long-lived identities**: Syncthing device keys (rotating means re-pairing), Synapse's
  `signing_key` (keep the old one under `old_signing_keys`), Authelia's
  `issuer_private_key`, the Nix cache `signing_key` (add the new public key to
  `cache.nix` before removing the old one).

**Tier 2 — credentials for outside systems.** Revoke at the provider, then replace:
B2, Porkbun, Dynu, GitHub tokens, Tailscale auth keys, the ProtonVPN WireGuard key, the
Proton SMTP token, Garage/S3 credentials, OpenWeather and NZB indexer keys. DNS API keys
come first, since they can be used to get certificates issued.

**Tier 3 — internal credentials.** OIDC client secrets, database passwords, inter-service
tokens. Many are only reachable from inside the network. Rotate in passing, stack by
stack. The `passwordHash` values are hashes of login passwords: change those passwords,
since harvested hashes can be cracked offline at leisure.

Track progress here, one checkbox per tier, once Phase 3 is done.

## Out of scope

- **PQ SSH keys** (`ssh-mldsa44-ed25519`). They protect authentication only, which isn't
  exposed retroactively, and clients, Tailscale SSH included, need to support them. If
  host keys move to them later, keep the Ed25519 host key alongside: it is the derivation
  input, and replacing it changes every recipient.
- **Tailscale, ProtonVPN, providers' TLS.** Nothing to change on our side.
- **age ≥ 1.4** reportedly makes PQ the default and deprecates classical keys (per
  sighery's write-up, unverified). It arrives through Renovate; nothing here depends on it.

## Open questions

- Can argunix evaluate with submodules, and with which credentials? (Phase 0, blocking)
- Does nh 4.4 pass `.?submodules=1` through as the installable for `os build`/`switch`,
  `--target-host` included? Plain `nix eval '.?submodules=1#…'` works (2026-12-12).
- Does `community.sops` follow symlinked `host_vars` files? (Phase 1)
