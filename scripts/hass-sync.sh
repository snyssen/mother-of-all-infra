#!/usr/bin/env bash
# hass-sync.sh
# Keep part of Home Assistant's configuration in this repo, under homeassistant/, and push
# it to the haos VM. Driven by the `hass-*` recipes (homeassistant/homeassistant.just);
# see docs/operations/home-assistant.md.
#
# Usage: ./scripts/hass-sync.sh pull
#        ./scripts/hass-sync.sh diff
#        ./scripts/hass-sync.sh deploy [reload|restart]
#
# The repo owns:
# - the paths in OWNED below, from homeassistant/config/. A deploy replaces them on haos
#   as a whole, so a file deleted here is deleted there too;
# - secrets.yaml, once homeassistant/secrets.sops.yaml exists. A deploy decrypts it here
#   and writes it there, whole.
# Everything else in Home Assistant's config directory is left alone, what the UI writes
# in particular (.storage, automations.yaml, scripts.yaml, scenes.yaml).
#
# Secret values never touch this machine's disk, and are never printed: they go through
# pipes only, from haos into sops on `pull`, from sops to haos on `deploy`. Diffs compare
# a hash of each value and show only key names.
#
# Files go over SSH to the Terminal & SSH add-on (HASS_SSH, root@192.168.1.12 by
# default; HASS_CONFIG_DIR, /homeassistant by default). The config check and the reload
# go through Home Assistant's REST API (HASS_URL from .envrc, HASS_TOKEN from
# .envrc.private: `just hass-setup`).
set -euo pipefail

OWNED=(configuration.yaml packages dashboards)

SSH_TARGET=${HASS_SSH:-root@192.168.1.12}
REMOTE_DIR=${HASS_CONFIG_DIR:-/homeassistant}

cd "$(git rev-parse --show-toplevel)"
LOCAL_DIR=homeassistant/config
SECRETS_FILE=homeassistant/secrets.sops.yaml

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[0;33m'
BOLD='\033[1m'
NC='\033[0m'

die() {
  echo -e "${RED}$*${NC}" >&2
  exit 1
}

usage() {
  echo "Usage: $0 pull | diff | deploy [reload|restart]" >&2
  exit 2
}

# Runs a script on haos, under sh (the add-on's busybox), from Home Assistant's config
# directory. The script is one argument to `sh -c`, so it reaches the far side as
# written, with the directory as $0.
remote() {
  local script=$1
  # shellcheck disable=SC2029 # expanded here on purpose: the quoting is for the far side
  ssh "$SSH_TARGET" "sh -c $(printf '%q' "$script") $(printf '%q' "$REMOTE_DIR")"
}

# The OWNED paths that exist on haos, as a tar stream, extracted into $1.
fetch_live() {
  local dest=$1
  remote "set -e; cd \"\$0\"; set --; for p in ${OWNED[*]}; do [ -e \"\$p\" ] && set -- \"\$@\" \"\$p\"; done; [ \$# -eq 0 ] || tar -cf - \"\$@\"" |
    tar -C "$dest" -xf -
}

# The OWNED paths that exist here.
local_owned() {
  local p
  for p in "${OWNED[@]}"; do
    [ -e "$LOCAL_DIR/$p" ] && printf '%s\n' "$p"
  done
  return 0
}

secrets_managed() { [ -e "$SECRETS_FILE" ]; }

# haos's secrets.yaml on stdout (nothing when it has none).
live_secrets() {
  remote "cd \"\$0\"; if [ -e secrets.yaml ]; then cat secrets.yaml; fi"
}

# Reads a secrets.yaml on stdin; prints one `key<TAB>hash of its value` line per key,
# sorted. The values only ever live in this pipeline.
fingerprints() {
  yq -o=json '. // {}' |
    yq -p json -r 'to_entries[] | .key + "\t" + (.value | @json)' |
    while IFS=$'\t' read -r key value; do
      printf '%s\t%s\n' "$key" "$(printf '%s' "$value" | sha256sum | cut -c1-16)"
    done |
    LC_ALL=C sort
}

api() {
  local method=$1 path=$2
  [ -n "${HASS_URL:-}" ] || die "HASS_URL is not set: enter the devshell (direnv) first."
  [ -n "${HASS_TOKEN:-}" ] || die "HASS_TOKEN is not set: run \`just hass-setup\` first."
  curl -fsS -X "$method" -H "Authorization: Bearer $HASS_TOKEN" \
    -H "Content-Type: application/json" "$HASS_URL$path"
}

# Shows how $TMP/repo differs from $TMP/live; returns 0 when it doesn't.
show_diff() {
  # --no-index: a plain diff of two directories, with git's colours. Run from $TMP, so
  # the paths read live/… and repo/….
  (cd "$TMP" && git --no-pager diff --no-index --stat --patch live repo) && return 0
  # 1 means "differences", anything above an error.
  [ $? -eq 1 ] && return 1
  die "diff failed"
}

# Shows which secrets a deploy would add, change or remove, by name only; returns 0
# when there is nothing to do (or the repo doesn't manage them).
show_secrets_diff() {
  secrets_managed || return 0
  live_secrets | fingerprints >"$TMP/secrets.live"
  sops decrypt "$SECRETS_FILE" | fingerprints >"$TMP/secrets.repo"
  local changes
  changes=$(LC_ALL=C join -t $'\t' -a 1 -a 2 -e '-' -o 0,1.2,2.2 "$TMP/secrets.live" "$TMP/secrets.repo" |
    while IFS=$'\t' read -r key live repo; do
      if [ "$live" = - ]; then
        echo -e "  ${GREEN}+ $key${NC}"
      elif [ "$repo" = - ]; then
        echo -e "  ${RED}- $key${NC}"
      elif [ "$live" != "$repo" ]; then
        echo -e "  ${YELLOW}~ $key${NC} (value changed)"
      fi
    done)
  [ -z "$changes" ] && return 0
  echo -e "${BOLD}secrets.yaml${NC} (names only):"
  echo "$changes"
  return 1
}

# Puts back what the last deploy replaced, from the copy it kept on haos.
restore_live() {
  remote "set -e; cd \"\$0\"; for p in ${OWNED[*]}; do rm -rf \"\$p\"; done; cp -a .repo-backup/. ."
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cmd=${1:-}
shift || true

case "$cmd" in
pull)
  # One-time adoption: what haos has now becomes the repo's starting point. Each part is
  # adopted once, and skipped when the repo already owns it.
  [ $# -eq 0 ] || usage
  adopted=0

  if [ -e "$LOCAL_DIR/configuration.yaml" ]; then
    echo "configuration: already in the repo, skipped (\`just hass-diff\` compares)."
  else
    mkdir -p "$LOCAL_DIR"
    fetch_live "$TMP"
    [ -e "$TMP/configuration.yaml" ] || die "No configuration.yaml in $REMOTE_DIR on haos. Wrong HASS_CONFIG_DIR?"
    for p in "${OWNED[@]}"; do
      if [ -e "$TMP/$p" ]; then
        # Repo files (the Frigate package, say) win over a same-named one from haos.
        cp -an "$TMP/$p" "$LOCAL_DIR/"
        echo -e "${GREEN}✓${NC} pulled ${BOLD}$p${NC}"
      fi
    done
    adopted=1
    echo "Review $LOCAL_DIR before committing: any password or token written inline"
    echo "belongs in secrets.yaml instead, referenced with !secret."
  fi

  if secrets_managed; then
    echo "secrets: $SECRETS_FILE already exists, skipped."
  elif ! remote "[ -e \"\$0/secrets.yaml\" ]"; then
    echo "secrets: haos has no secrets.yaml. Create $SECRETS_FILE with \`just sops-update $SECRETS_FILE\` when you need one."
  else
    # Straight from haos into sops: the plaintext is never written here. A partial file
    # is never left behind either.
    live_secrets | sops encrypt --filename-override "$SECRETS_FILE" /dev/stdin >"$SECRETS_FILE.tmp" ||
      {
        rm -f "$SECRETS_FILE.tmp"
        die "Encrypting haos's secrets.yaml failed."
      }
    mv "$SECRETS_FILE.tmp" "$SECRETS_FILE"
    echo -e "${GREEN}✓${NC} pulled ${BOLD}secrets.yaml${NC} into $SECRETS_FILE ($(sops decrypt "$SECRETS_FILE" | fingerprints | wc -l) keys)"
    adopted=1
  fi

  [ "$adopted" = 1 ] || echo "Nothing left to adopt."
  ;;

diff)
  [ $# -eq 0 ] || usage
  mkdir -p "$TMP/live" "$TMP/repo"
  fetch_live "$TMP/live"
  mapfile -t present < <(local_owned)
  [ ${#present[@]} -eq 0 ] || cp -a "${present[@]/#/$LOCAL_DIR/}" "$TMP/repo/"
  same=1
  show_diff || same=0
  show_secrets_diff || same=0
  [ "$same" = 0 ] || echo "haos already matches the repo."
  ;;

deploy)
  action=${1:-reload}
  [ $# -le 1 ] || usage
  case "$action" in reload | restart) ;; *) usage ;; esac
  [ -e "$LOCAL_DIR/configuration.yaml" ] ||
    die "No $LOCAL_DIR/configuration.yaml: adopt haos's first with \`just hass-pull\`."
  # Fail on a missing token, or an undecryptable secrets file, before touching anything.
  api GET /api/ >/dev/null || die "Home Assistant's API refused the token, or $HASS_URL is unreachable."
  if secrets_managed; then
    sops decrypt "$SECRETS_FILE" >/dev/null || die "Can't decrypt $SECRETS_FILE with your keys."
  fi

  mkdir -p "$TMP/live" "$TMP/repo"
  fetch_live "$TMP/live"
  mapfile -t present < <(local_owned)
  cp -a "${present[@]/#/$LOCAL_DIR/}" "$TMP/repo/"
  same=1
  show_diff || same=0
  show_secrets_diff || same=0
  if [ "$same" = 1 ]; then
    echo "haos already matches the repo: nothing to deploy."
    exit 0
  fi

  echo
  read -r -p "Deploy this to Home Assistant, then $action? [y/N] " confirm
  case "$confirm" in [yY] | [yY][eE][sS]) ;; *)
    echo "Aborted."
    exit 0
    ;;
  esac

  # Keep the live copy aside (secrets.yaml included, so the backup is owner-only), then
  # replace the owned paths whole.
  tar -C "$LOCAL_DIR" -cf - "${present[@]}" |
    remote "set -e; cd \"\$0\"; rm -rf .repo-backup; mkdir -m 700 .repo-backup; for p in ${OWNED[*]} secrets.yaml; do if [ -e \"\$p\" ]; then cp -a \"\$p\" .repo-backup/; fi; done; for p in ${OWNED[*]}; do rm -rf \"\$p\"; done; tar -xf -"
  echo -e "${GREEN}✓${NC} files copied"

  if secrets_managed; then
    # Written aside and moved into place, so Home Assistant never reads half a file.
    if ! sops decrypt "$SECRETS_FILE" |
      remote "set -e; cd \"\$0\"; umask 077; cat > secrets.yaml.new; mv secrets.yaml.new secrets.yaml"; then
      restore_live
      die "Writing secrets.yaml failed; restored the previous configuration."
    fi
    echo -e "${GREEN}✓${NC} secrets written"
  fi

  # Home Assistant checks the files now on disk. If they don't pass, the live copy goes
  # back before anything reloads them.
  result=$(api POST /api/config/core/check_config)
  if [ "$(yq -p json -r '.result' <<<"$result")" != "valid" ]; then
    echo -e "${RED}Home Assistant rejected the configuration:${NC}" >&2
    yq -p json -r '.errors' <<<"$result" >&2
    restore_live
    die "Restored the previous configuration; nothing was reloaded."
  fi
  echo -e "${GREEN}✓${NC} configuration valid"

  if [ "$action" = restart ]; then
    # Home Assistant goes down while answering this call, so the reply is often an
    # error from the proxy in front of it (a 502) or a dropped connection, even though
    # the restart is under way. Ignore the reply; waiting for the API to come back is
    # the real check.
    api POST /api/services/homeassistant/restart >/dev/null 2>&1 || true
    echo -e "${GREEN}✓${NC} restart requested"
    # Give it time to actually stop, so the first poll doesn't catch it still up.
    sleep 10
    for _ in $(seq 60); do
      if api GET /api/ >/dev/null 2>&1; then
        echo -e "${GREEN}✓${NC} Home Assistant is back"
        exit 0
      fi
      sleep 5
    done
    die "Home Assistant hasn't come back after 5 minutes: check it in the UI, or its logs (Settings → System → Logs)."
  else
    api POST /api/services/homeassistant/reload_all >/dev/null
    echo -e "${GREEN}✓${NC} YAML configuration reloaded"
    echo "A new package that sets up an integration, a new dashboard, a change to"
    echo "configuration.yaml's own top-level keys, or a secret used by something that"
    echo "doesn't reload needs \`just hass-deploy restart\`."
    echo "Changed YAML dashboards show after Refresh in the dashboard's ⋮ menu."
  fi
  ;;

*) usage ;;
esac
