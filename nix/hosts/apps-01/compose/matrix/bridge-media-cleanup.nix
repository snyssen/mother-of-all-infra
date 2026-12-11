{
  lib,
  config,
  pkgs,
  ...
}:
let
  gatusPush = import ../monitoring/gatus-push.nix { inherit config pkgs; };

  # Retention for bridged media (docs/plans/retention.md, "Synapse: bridged media"), per
  # bridge. Synapse's own `local_media_lifetime` is server-wide, so it can't give one
  # bridge a shorter lifetime than the rest.
  #
  # - lifetimeDays: media older than this (by upload date) is deleted.
  # - dryRun: list what would go (count and size) and delete nothing. Start every new
  #   bridge with it, and turn it off once a run's output has been checked.
  #
  # Only media uploaded by the bridge's ghost users (the other side of a chat) is
  # covered. What we send from the bridged app arrives through double puppeting as our
  # own user, mixed with our own uploads; and Signal, WhatsApp and Meta rooms are
  # encrypted, so the server can't tell which room a file belongs to.
  bridges = {
    discord = {
      lifetimeDays = 183;
      dryRun = false;
    };
  };

  serverName = "matrix.snyssen.be";
  tokenPath = config.sops.secrets."compose-stacks/matrix/synapse/media_cleanup_token".path;

  # One bridge's media: uploaded by its ghost users (each bridge's username_template is
  # `<bridge>_{{.}}`, see config/<bridge>-config.yaml; the bridge bot, @<bridge>bot,
  # never matches), created more than `lifetimeDays` ago. Never quarantined or protected
  # media, and never anything still used as an avatar: the same four checks as
  # Synapse's own `keep_profiles` (get_local_media_ids in
  # synapse/storage/databases/main/media_repository.py), so a ghost's profile picture
  # survives however old it is. Age is `created_ts`, not last access: this is about how
  # far back the history goes, not what is still being looked at.
  selection =
    name: bridge:
    let
      mxc = "'mxc://${serverName}/' || lmr.media_id";
    in
    ''
      FROM local_media_repository AS lmr
      WHERE lmr.user_id LIKE '@${name}\_%'
        AND lmr.created_ts < (extract(epoch FROM now() - interval '${toString bridge.lifetimeDays} days') * 1000)::bigint
        AND lmr.quarantined_by IS NULL
        AND NOT lmr.safe_from_quarantine
        AND NOT EXISTS (SELECT 1 FROM profiles p WHERE p.avatar_url = ${mxc})
        AND NOT EXISTS (SELECT 1 FROM room_memberships rm WHERE rm.avatar_url = ${mxc})
        AND NOT EXISTS (SELECT 1 FROM user_directory ud WHERE ud.avatar_url = ${mxc})
        AND NOT EXISTS (SELECT 1 FROM room_stats_state rss WHERE rss.avatar = ${mxc})
    '';

  # Deletes one bridge's selection through the admin API. Run inside the Synapse
  # container against localhost:8008, so a first run's thousands of deletes don't go
  # through Traefik and CrowdSec. The token reaches that shell on stdin, ahead of the
  # IDs, so it never shows in a process list.
  cleanBridge =
    name: bridge:
    ''
      echo "${name} (${toString bridge.lifetimeDays} days):"
      psql -F ' ' -c "SELECT count(*), pg_size_pretty(coalesce(sum(lmr.media_length), 0)) ${selection name bridge}" \
        | { read -r count size; echo "  selected: $count files, $size"; } || return 1
    ''
    + (
      if bridge.dryRun then
        ''
          echo "  dry run: nothing deleted"
        ''
      else
        ''
          ids="$(psql -c "SELECT lmr.media_id ${selection name bridge} ORDER BY lmr.created_ts")" || return 1
          if [ -n "$ids" ]; then
            { printf '%s\n' "$(cat ${tokenPath})" "$ids"; } \
              | docker exec -i "$synapse" sh -c '
                  read -r token
                  deleted=0 failed=0
                  while read -r id; do
                    if printf "Authorization: Bearer %s\n" "$token" \
                         | curl -fsS -m 30 --retry 3 -o /dev/null -H @- -X DELETE \
                             "http://localhost:8008/_synapse/admin/v1/media/${serverName}/$id"; then
                      deleted=$((deleted + 1))
                    else
                      failed=$((failed + 1))
                      echo "  failed: $id" >&2
                    fi
                  done
                  echo "  deleted: $deleted, failed: $failed"
                  [ "$failed" -eq 0 ]
                ' || return 1
          fi
        ''
    );
in
{
  # An admin compatibility token, issued by MAS (it never expires):
  #   docker exec -it <matrix_mas container> mas-cli manage issue-compatibility-token \
  #     snyssen MEDIA_CLEANUP --yes-i-want-to-grant-synapse-admin-privileges
  # It shows as the device MEDIA_CLEANUP in the account's sessions; signing that device
  # out revokes it, and the job then fails (and its Gatus check goes red).
  sops.secrets."compose-stacks/matrix/synapse/media_cleanup_token".sopsFile = ../../data/matrix.yaml;

  # Reads each bridge's selection from Postgres (read-only), then deletes each file
  # through Synapse's admin API, which removes the file, its thumbnails and its database
  # rows together. Never delete from media_store or local_media_repository by hand: the
  # other half would be left behind. A failing bridge doesn't stop the others; the run
  # fails at the end.
  systemd.services.matrix-bridge-media-cleanup = {
    description = "Delete old bridged media (${lib.concatStringsSep ", " (lib.attrNames bridges)})";
    after = [ "compose-matrix.service" ];
    serviceConfig.Type = "oneshot";
    path = [ pkgs.docker ];
    script = ''
      set -uo pipefail

      container() {
        docker ps -q --filter "label=com.docker.compose.project=$1" \
          --filter "label=com.docker.compose.service=$2"
      }
      postgres="$(container databases postgres)"
      synapse="$(container matrix synapse)"
      psql() {
        docker exec -i "$postgres" psql -v ON_ERROR_STOP=1 -U postgres -d matrix -tAq "$@"
      }

      run() {
        if [ -z "$postgres" ] || [ -z "$synapse" ]; then
          echo "the databases stack's postgres or the matrix stack's synapse is not running" >&2
          return 1
        fi
        local status=0 ids
    ''
    + lib.concatStrings (
      lib.mapAttrsToList (name: bridge: ''
        clean_${name}() {
        ${cleanBridge name bridge}
        }
        clean_${name} || status=1
      '') bridges
    )
    + ''
        return "$status"
      }

      if run; then
        ${gatusPush} jobs_matrix-bridge-media-cleanup true
      else
        ${gatusPush} jobs_matrix-bridge-media-cleanup false
        exit 1
      fi
    '';
  };

  systemd.timers.matrix-bridge-media-cleanup = {
    description = "Weekly cleanup of old bridged media";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # Mondays at 04:30: clear of the 00:30 and 03:30 backups.
      OnCalendar = "Mon *-*-* 04:30:00";
      Persistent = true;
    };
  };
}
