#!/usr/bin/env bash
# hass-sync.sh
# Keep part of Home Assistant's configuration in this repo, under homeassistant/<instance>/,
# and push it to that Home Assistant instance. Driven by the `hass-*` recipes
# (homeassistant/homeassistant.just); see docs/operations/home-assistant.md.
#
# Usage: ./scripts/hass-sync.sh <instance> setup
#        ./scripts/hass-sync.sh <instance> pull
#        ./scripts/hass-sync.sh <instance> diff
#        ./scripts/hass-sync.sh <instance> deploy [reload|restart]
#
# An instance is a folder under homeassistant/ (`home` is the haos VM). For each, the
# repo owns:
# - the paths in OWNED below, from homeassistant/<instance>/config/. A deploy replaces
#   them on the instance as a whole, so a file deleted here is deleted there too;
# - secrets.yaml, once homeassistant/<instance>/secrets.sops.yaml exists. A deploy
#   decrypts it here and writes it there, whole.
# Everything else in Home Assistant's config directory is left alone, what the UI writes
# in particular (.storage, automations.yaml, scripts.yaml, scenes.yaml).
#
# Secret values never touch this machine's disk, and are never printed: they go through
# pipes only, from the instance into sops on `pull`, from sops to it on `deploy`. Diffs compare
# a hash of each value and show only key names.
#
# Files go over SSH to the Terminal & SSH add-on (<prefix>SSH; <prefix>CONFIG_DIR,
# /homeassistant by default). The config check and the reload go through Home
# Assistant's REST API (<prefix>URL, from .envrc; <prefix>TOKEN, from .envrc.private:
# `just hass-setup [instance]`). The prefix is HASS_ for `home`, so its variables keep
# their original names (HASS_SSH defaults to root@192.168.1.12 there), and
# HASS_<INSTANCE>_ for any other: HASS_PARENTS_URL for `parents`, say.
set -euo pipefail

OWNED=(configuration.yaml packages dashboards)

cd "$(git rev-parse --show-toplevel)"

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
  echo "Usage: $0 <instance> setup | pull | diff | deploy [reload|restart]" >&2
  exit 2
}

INSTANCE=${1:-}
cmd=${2:-}
shift 2 || usage
# Lowercase letters, digits and underscores only: the name becomes part of variable names.
[[ "$INSTANCE" =~ ^[a-z][a-z0-9_]*$ ]] || die "Not an instance name: '$INSTANCE' (lowercase letters, digits and _ only)."

LOCAL_DIR=homeassistant/$INSTANCE/config
SECRETS_FILE=homeassistant/$INSTANCE/secrets.sops.yaml

if [ "$INSTANCE" = home ]; then
  PREFIX=HASS_
else
  PREFIX=HASS_${INSTANCE^^}_
fi
# The value of this instance's <prefix>$1, empty when unset.
setting() {
  local name=$PREFIX$1
  printf '%s' "${!name:-}"
}
URL_VAR=${PREFIX}URL
TOKEN_VAR=${PREFIX}TOKEN
SSH_VAR=${PREFIX}SSH
HASS_URL=$(setting URL)
HASS_TOKEN=$(setting TOKEN)
SSH_TARGET=$(setting SSH)
if [ "$INSTANCE" = home ]; then
  SSH_TARGET=${SSH_TARGET:-root@192.168.1.12}
fi
REMOTE_DIR=$(setting CONFIG_DIR)
REMOTE_DIR=${REMOTE_DIR:-/homeassistant}

# Runs a script on the instance, under sh (the add-on's busybox), from Home Assistant's config
# directory. The script is one argument to `sh -c`, so it reaches the far side as
# written, with the directory as $0.
remote() {
  local script=$1
  # shellcheck disable=SC2029 # expanded here on purpose: the quoting is for the far side
  ssh "$SSH_TARGET" "sh -c $(printf '%q' "$script") $(printf '%q' "$REMOTE_DIR")"
}

# The OWNED paths that exist on the instance, as a tar stream, extracted into $1.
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

# The instance's secrets.yaml on stdout (nothing when it has none).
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
  [ -n "$HASS_URL" ] || die "$URL_VAR is not set: enter the devshell (direnv) first, or add it to .envrc."
  [ -n "$HASS_TOKEN" ] || die "$TOKEN_VAR is not set: run \`just hass-setup $INSTANCE\` first."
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

# Puts back what the last deploy replaced, from the copy it kept on the instance.
restore_live() {
  remote "set -e; cd \"\$0\"; for p in ${OWNED[*]}; do rm -rf \"\$p\"; done; cp -a .repo-backup/. ."
}

if [ "$cmd" = setup ]; then
  [ $# -eq 0 ] || usage
  exec scripts/set-private-var.sh "$TOKEN_VAR"
fi

case "$cmd" in pull | diff | deploy) ;; *) usage ;; esac
[ "$cmd" = pull ] || [ -d "homeassistant/$INSTANCE" ] ||
  die "No homeassistant/$INSTANCE: adopt the instance's configuration first with \`just hass-pull $INSTANCE\`."
[ -n "$SSH_TARGET" ] || die "$SSH_VAR is not set: add it to .envrc (e.g. root@<host>), or .envrc.private."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

case "$cmd" in
pull)
  # One-time adoption: what the instance has now becomes the repo's starting point. Each part is
  # adopted once, and skipped when the repo already owns it.
  [ $# -eq 0 ] || usage
  adopted=0

  if [ -e "$LOCAL_DIR/configuration.yaml" ]; then
    echo "configuration: already in the repo, skipped (\`just hass-diff $INSTANCE\` compares)."
  else
    mkdir -p "$LOCAL_DIR"
    fetch_live "$TMP"
    [ -e "$TMP/configuration.yaml" ] || die "No configuration.yaml in $REMOTE_DIR on $INSTANCE. Wrong ${PREFIX}CONFIG_DIR?"
    for p in "${OWNED[@]}"; do
      if [ -e "$TMP/$p" ]; then
        # Repo files (the Frigate package, say) win over a same-named one from the instance.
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
    echo "secrets: $INSTANCE has no secrets.yaml. Create $SECRETS_FILE with \`just sops-update $SECRETS_FILE\` when you need one."
  else
    # Straight from the instance into sops: the plaintext is never written here. A partial file
    # is never left behind either.
    live_secrets | sops encrypt --filename-override "$SECRETS_FILE" /dev/stdin >"$SECRETS_FILE.tmp" ||
      {
        rm -f "$SECRETS_FILE.tmp"
        die "Encrypting $INSTANCE's secrets.yaml failed."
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
  [ "$same" = 0 ] || echo "$INSTANCE already matches the repo."
  ;;

deploy)
  action=${1:-reload}
  [ $# -le 1 ] || usage
  case "$action" in reload | restart) ;; *) usage ;; esac
  [ -e "$LOCAL_DIR/configuration.yaml" ] ||
    die "No $LOCAL_DIR/configuration.yaml: adopt the instance's first with \`just hass-pull $INSTANCE\`."
  # Fail on a missing token, or an undecryptable secrets file, before touching anything.
  api GET /api/ >/dev/null || die "Home Assistant's API refused $TOKEN_VAR, or $HASS_URL is unreachable."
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
    echo "$INSTANCE already matches the repo: nothing to deploy."
    exit 0
  fi

  echo
  read -r -p "Deploy this to Home Assistant ($INSTANCE), then $action? [y/N] " confirm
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
    echo "doesn't reload needs \`just hass-deploy restart $INSTANCE\`."
    echo "Changed YAML dashboards show after Refresh in the dashboard's ⋮ menu."
  fi
  ;;

*) usage ;;
esac
