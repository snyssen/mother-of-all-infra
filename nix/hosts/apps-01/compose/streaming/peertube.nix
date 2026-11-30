{
  lib,
  config,
  pkgs,
  ...
}:
let
  composeFile = "${./.}/docker-compose.yaml";

  # PeerTube has no config key or env var for plugins. They are installed into
  # /data/plugins by its own install script, and their settings live in Postgres: one
  # row per plugin in the `plugin` table, keyed by the npm name without its
  # `peertube-plugin-` prefix, with the settings as a jsonb object. peertube-plugins
  # below installs the version given here, and replaces the stored settings with these
  # whenever they differ, so edits made in the admin UI do not survive a restart of the
  # stack. A setting left out falls back to the plugin's own default. Plugins installed
  # through the UI and not listed here are left alone.
  #
  # Versions are pinned by hand: Renovate does not see these.
  plugins = {
    # A chat next to videos and lives, for viewers as much as the streamer, served by
    # its own embedded Prosody. Its settings stay with the admin UI.
    livechat.version = "14.0.2";
    auth-openid-connect = {
      version = "1.0.3";
      settings = {
        auth-display-name = "Login with Authelia";
        discover-url = "https://auth.${config.domains.main}/.well-known/openid-configuration";
        client-id = config.sops.placeholder."compose-stacks/streaming/peertube/oidc/client_id";
        client-secret = config.sops.placeholder."compose-stacks/streaming/peertube/oidc/client_secret";
        # `groups` is not in the plugin's default scope, and Authelia only sends the
        # claim when it is requested. `peertube` is Authelia's custom scope carrying
        # peertube_role.
        scope = "openid email profile groups peertube";
        username-property = "preferred_username";
        mail-property = "email";
        display-name-property = "name";
        # Administrator for sysadmin members, user for everyone else: computed by
        # Authelia (definitions.user_attributes in auth/authelia-configuration.nix).
        # Only read when PeerTube creates the account, so it never promotes or demotes
        # an existing one.
        role-property = "peertube_role";
        # Authelia's media_policy already lets only media_viewer through; checking it
        # here too keeps a user out even if that policy is ever loosened. The claim is
        # `groups`, plural: with anything else the plugin finds no array and refuses
        # the login, logging why at debug level only.
        group-property = "groups";
        allowed-group = "media_viewer";
      };
    };
  };

  # Instance settings, the ones the admin UI edits. The UI saves all of them to
  # /config/local-production.json, which overrides both the image's YAML and the
  # PEERTUBE_* env vars, so env vars cannot set them reliably. These are deep-merged
  # into that file instead (snake_case keys, as in PeerTube's production.yaml): what is
  # set here wins, everything else stays as the UI left it.
  localConfig = {
    # SepiaSearch, Framasoft's index of most public PeerTube instances, as an extra
    # search mode: content from anywhere without following its instance. Local search
    # stays the default.
    search.search_index = {
      enabled = true;
      url = "https://sepiasearch.org";
    };
  };
  localConfigFile = pkgs.writeText "peertube-local-config.json" (builtins.toJSON localConfig);
  localConfigPath = "/var/lib/app-data/peertube/config/local-production.json";

  npmName = name: "peertube-plugin-${name}";
  sqlTemplateName = name: "peertube-plugin-${name}-settings.sql";

  # Every value is dollar-quoted, so a secret containing quotes or backslashes cannot
  # break the statement. Prints the number of rows changed: 0 when the stored settings
  # already match, so nothing is restarted for nothing.
  settingsSql =
    name: settings:
    let
      quote = value: "$peertube_setting$" + value + "$peertube_setting$";
      pairs = lib.mapAttrsToList (key: value: "    '${key}', ${quote value}") settings;
    in
    ''
      WITH desired AS (
        SELECT jsonb_build_object(
      ${lib.concatStringsSep ",\n" pairs}
        ) AS settings
      ), updated AS (
        UPDATE plugin
        SET settings = desired.settings, "updatedAt" = now()
        FROM desired
        WHERE plugin.name = '${name}'
          AND plugin.type = 1
          AND plugin.settings IS DISTINCT FROM desired.settings
        RETURNING 1
      )
      SELECT count(*) FROM updated;
    '';

  pluginsWithSettings = lib.filterAttrs (_: plugin: plugin ? settings) plugins;
in
{
  sops.templates = lib.mapAttrs' (
    name: plugin:
    lib.nameValuePair (sqlTemplateName name) { content = settingsSql name plugin.settings; }
  ) pluginsWithSettings;

  # Runs after the stack, not before it: on an empty database PeerTube only creates its
  # tables, `plugin` among them, on its first start, and the install script needs them.
  # Wanted by the stack rather than required, so a failure here (npm unreachable for a
  # version bump, say) leaves PeerTube running with what it had, instead of keeping all
  # of the streaming stack down. PartOf, so a restart of the stack runs it again.
  #
  # Also wanted by multi-user.target: a deploy usually *reloads* the stack (the module's
  # reloadIfChanged), and a reload does not pull in its Wants, so a new or failed unit
  # would not run until the next full restart. switch-to-configuration starts the active
  # targets again, which does pull it in.
  systemd.services.peertube-plugins = {
    description = "Install PeerTube's plugins and apply their and the instance's settings";
    after = [
      "compose-streaming.service"
      "compose-databases.service"
    ];
    wants = [ "compose-databases.service" ];
    wantedBy = [
      "compose-streaming.service"
      "multi-user.target"
    ];
    partOf = [ "compose-streaming.service" ];
    # The client secret lives in streaming.yaml; the templates' own text covers the rest.
    # A version change alters ExecStart, which restarts the unit by itself.
    restartTriggers = [
      ../../data/streaming.yaml
    ]
    ++ lib.mapAttrsToList (
      name: _: config.sops.templates.${sqlTemplateName name}.content
    ) pluginsWithSettings;
    path = [
      pkgs.docker
      pkgs.jq
      pkgs.gnugrep
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # `docker compose run` needs the same variables the stack was started with.
      EnvironmentFile = config.sops.templates."compose-streaming.env".path;
      # Waiting for a first start's migrations, then possibly an npm install.
      TimeoutStartSec = "15min";
      ExecStart = pkgs.writeShellScript "peertube-plugins" ''
        set -euo pipefail

        compose() {
          docker compose --project-name streaming -f ${composeFile} "$@"
        }

        # Through the postgres container's own socket, where the image trusts local
        # connections: no password to pass around.
        postgres="$(docker ps -q \
          --filter label=com.docker.compose.project=databases \
          --filter label=com.docker.compose.service=postgres)"
        if [ -z "$postgres" ]; then
          echo "the databases stack's postgres container is not running" >&2
          exit 1
        fi
        psql() {
          docker exec -i "$postgres" psql -v ON_ERROR_STOP=1 -U postgres -d peertube -tAq "$@"
        }

        for _ in $(seq 60); do
          [ "$(psql -c "SELECT to_regclass('public.plugin') IS NOT NULL")" = t ] && break
          sleep 5
        done
        if [ "$(psql -c "SELECT to_regclass('public.plugin') IS NOT NULL")" != t ]; then
          echo "PeerTube's plugin table still does not exist after 5 minutes" >&2
          exit 1
        fi

        changed=0
        ${lib.concatStrings (
          lib.mapAttrsToList (
            name: plugin:
            ''

              # ${npmName name}
              package_json=/mnt/bulk/streaming/peertube/data/plugins/node_modules/${npmName name}/package.json
              installed="$(jq -r .version "$package_json" 2>/dev/null || true)"
              if [ "$installed" != ${lib.escapeShellArg plugin.version} ]; then
                echo "Installing ${npmName name} ${plugin.version} (found: ''${installed:-none})"
                # The image's entrypoint runs anything but `node` as given. Without redis:
                # the script only touches the database and /data/plugins.
                compose run --rm --no-deps -T --user peertube peertube \
                  npm run plugin:install -- \
                  --npm-name ${npmName name} --plugin-version ${lib.escapeShellArg plugin.version}
                changed=1
              fi
            ''
            + lib.optionalString (plugin ? settings) ''
              if [ "$(psql -c "SELECT count(*) FROM plugin WHERE name = '${name}' AND type = 1 AND NOT uninstalled")" != 1 ]; then
                echo "${npmName name} is not registered in PeerTube's database" >&2
                exit 1
              fi
              if [ "$(psql < ${config.sops.templates.${sqlTemplateName name}.path})" != 0 ]; then
                echo "Updated the settings of ${npmName name}"
                changed=1
              fi
            ''
          ) plugins
        )}

        # Rewritten in place, not replaced, so it keeps the owner (the container's
        # peertube user) and mode PeerTube gave it. Absent on an instance whose
        # settings were never saved from the UI; PeerTube reads a partial one fine.
        current="$(cat ${localConfigPath} 2>/dev/null || echo '{}')"
        merged="$(jq -S --slurpfile wanted ${localConfigFile} '. * $wanted[0]' <<<"$current")"
        if [ "$merged" != "$(jq -S . <<<"$current")" ]; then
          echo "Updated ${localConfigPath}"
          if [ ! -e ${localConfigPath} ]; then
            install -m 0644 -o 999 -g 999 /dev/null ${localConfigPath}
          fi
          printf '%s\n' "$merged" > ${localConfigPath}
          changed=1
        fi

        # Plugins are registered, and read their settings, when PeerTube starts; so is
        # local-production.json read.
        if [ "$changed" = 1 ] && compose ps --status running --services | grep -qx peertube; then
          echo "Restarting PeerTube to apply the changes"
          compose restart peertube
        fi
      '';
    };
  };
}
