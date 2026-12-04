alias nhr := nix-remote-install
alias nhra := nix-remote-install-all
alias nb := nix-build
alias nbc := nix-build-cache
alias nbcs := nix-build-cache-sign

# Build NixOS configuration
nix-build host=hostname:
  nh os build -H {{host}}

# Setup credentials for pushing to the S3 binary cache (s3.snyssen.be): stored as AWS_*, which nix copy reads
nix-cache-setup:
  scripts/set-private-var.sh AWS_ACCESS_KEY_ID
  scripts/set-private-var.sh AWS_SECRET_ACCESS_KEY

# Build NixOS configuration and push result to the S3 binary cache
nix-build-cache host=hostname:
  nh os build -H {{host}}
  nix copy --to 's3://cache?endpoint=https://s3.snyssen.be&region=home' ./result

# Build NixOS configuration and push result to the S3 binary cache, signing the build with a private key
nix-build-cache-sign host=hostname keyFile="/run/secrets/nix-caches/cache_snyssen_be/signing_key":
  nh os build -H {{host}}
  nix copy --to 's3://cache?endpoint=https://s3.snyssen.be&region=home' --option secret-key-files "{{keyFile}}" ./result

# Refuse to deploy while files under nix/ (or any *.nix) are untracked: a flake only
# sees files git tracks, so they would be silently left out of the build. A file
# referenced from Nix fails the build, but one inside a folder a compose stack mounts
# whole (acquis.d/, say) only shows up as missing on the host. Bypass once with
# ALLOW_UNTRACKED=1 just nix-remote-install ...
[private]
nix-check-untracked:
  #!/usr/bin/env bash
  set -euo pipefail
  untracked=$(git ls-files --others --exclude-standard -- nix ':(glob)**/*.nix')
  [ -z "$untracked" ] && exit 0
  echo "Untracked files, which the flake build would leave out:" >&2
  sed 's/^/  /' <<<"$untracked" >&2
  if [ "${ALLOW_UNTRACKED:-0}" = "1" ]; then
    echo "ALLOW_UNTRACKED=1: deploying without them." >&2
    exit 0
  fi
  echo "Stage them (git add) or delete them. To deploy without them anyway: ALLOW_UNTRACKED=1 just ..." >&2
  exit 1

# Update NixOS configuration on a remote host using nh (requires tailscale for DNS and root SSH access). Refuses while files under nix/ are untracked; ALLOW_UNTRACKED=1 overrides
nix-remote-install action host ip=host: nix-check-untracked
  nh os {{action}} -H {{host}} --target-host=root@{{ip}}

# Run nix-remote-install on every NixOS host but this one (use `nh os switch` here), skipping any given as extra args or unreachable over SSH
nix-remote-install-all action *exclude: nix-check-untracked
  #!/usr/bin/env bash
  set -uo pipefail
  skip=" {{hostname}} {{exclude}} "
  # Hypervisors last, so their VMs are already done if switching one disturbs them.
  hosts=$(nix eval --raw .#nixosConfigurations --apply 'c: builtins.concatStringsSep "\n" (builtins.attrNames c)' | awk '/^hypervisor/ { last = last $0 "\n"; next } { print } END { printf "%s", last }')
  ok=() failed=() unreachable=()
  for host in $hosts; do
    [[ "$skip" == *" $host "* ]] && continue
    if ! ssh -o BatchMode=yes -o ConnectTimeout=5 "root@$host" true 2>/dev/null; then
      echo ">>> $host: unreachable over SSH, skipping"
      unreachable+=("$host")
      continue
    fi
    echo ">>> $host: nh os {{action}}"
    if {{just_executable()}} nix-remote-install {{action}} "$host"; then
      ok+=("$host")
    else
      failed+=("$host")
    fi
  done
  echo
  echo "ok:          ${ok[*]:-none}"
  echo "failed:      ${failed[*]:-none}"
  echo "unreachable: ${unreachable[*]:-none}"
  [[ ${#failed[@]} -eq 0 ]]

# Check that flake builds correctly
nix-check:
  nix flake check
