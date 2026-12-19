{
  lib,
  config,
  pkgs,
  ...
}:
# The Backrest service itself, and the declarative config rendered from
# backrest.{repos,plans,users}.
#
# Backrest runs in its "external config" mode (1.15+): it reads the rendered file as the
# authoritative, read-only source for instance, repos, plans and users, never writes it
# back, and refuses config edits from its web UI or API. What it still needs to keep for
# itself (its multihost identity, a config version counter) goes in a separate, small
# runtime file, runtimeConfigPath. Neither file holds data: backups live in the restic
# repositories, and the operation log in dataDir.
let
  cfg = config.backrest;
  inherit (import ./paths.nix) dataDir externalConfigPath runtimeConfigPath;

  bindPort = lib.toInt (lib.last (lib.splitString ":" cfg.bindAddress));

  # A secret by reference: Backrest reads the sops-nix file itself, at runtime, so the
  # rendered config holds no secret and can live in the Nix store. Backrest runs as root
  # and reads /run/secrets directly. A value containing a literal "${" would be read as
  # a reference (see docs/operations/backups.md for the check).
  secretRef = secretPath: "\${file:${config.sops.secrets.${secretPath}.path}}";

  mkEnvList = env: lib.mapAttrsToList (name: secretPath: "${name}=${secretRef secretPath}") env;

  # guid is pinned rather than left for Backrest to discover: the operation log is keyed
  # by it, and a pinned guid is what lets a repo's uri change without Backrest refusing
  # the change.
  renderRepo =
    repo:
    {
      inherit (repo) id uri guid;
      password = secretRef repo.passwordSecret;
    }
    // lib.optionalAttrs (repo.env != { }) { env = mkEnvList repo.env; }
    // lib.optionalAttrs (repo.prunePolicy != null) { prunePolicy = repo.prunePolicy; }
    // lib.optionalAttrs (repo.checkPolicy != null) { checkPolicy = repo.checkPolicy; }
    // lib.optionalAttrs (repo.forgetPolicy != null) { forgetPolicy = repo.forgetPolicy; }
    // lib.optionalAttrs (repo.hooks != [ ]) { inherit (repo) hooks; };

  # Note what is *not* forwarded: stopUnits and mirrorOf. They are this repo's own
  # additions for the restore commands, and Backrest's config schema would reject them.
  renderPlan =
    plan:
    {
      inherit (plan)
        id
        repo
        paths
        retention
        schedule
        ;
    }
    // lib.optionalAttrs (plan.excludes != [ ]) { excludes = plan.excludes; }
    // lib.optionalAttrs (plan.hooks != [ ]) { hooks = plan.hooks; };

  renderUser = user: {
    inherit (user) name;
    passwordBcrypt = secretRef user.passwordHashSecret;
  };

  # No `version`, `modno` or `sync`: in external mode Backrest owns those and rejects a
  # file that sets the first two. It generates its sync identity once and keeps it in
  # the runtime file.
  externalConfig = pkgs.writeText "backrest-config.json" (
    builtins.toJSON (
      {
        inherit (cfg) instance;
        repos = lib.mapAttrsToList (_: renderRepo) cfg.repos;
      }
      // lib.optionalAttrs (cfg.plans != { }) {
        plans = lib.mapAttrsToList (_: renderPlan) cfg.plans;
      }
      // lib.optionalAttrs (cfg.users != { }) {
        auth.users = lib.mapAttrsToList (_: renderUser) cfg.users;
      }
    )
  );

  # Backrest's own offline check of the rendered file, run at build time so a config it
  # would reject fails the build instead of the deploy. It matters more than before: a
  # reload with an invalid file is only logged, and Backrest keeps running the old one.
  # The check parses the file strictly (unknown fields are errors) and checks the
  # syntax of the ${file:...} references without reading them, so it needs no secrets.
  externalConfigChecked = pkgs.runCommand "backrest-config-checked" { } ''
    HOME=$TMPDIR ${pkgs.backrest}/bin/backrest --validate-config --external-config ${externalConfig}
    ln -s ${externalConfig} $out
  '';
in
{
  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      # Backrest's own state (oplog db, restic cache) — created once, never
      # Nix-managed content. Confirmed disposable (Backrest re-indexes snapshot
      # history straight from the repo on loss), but no reason to churn it.
      "d ${dataDir} 0700 root root -"
      # The config.json sops-nix rendered here before external config mode, a symlink
      # to /run/secrets/rendered holding every secret in clear. Removed so nothing
      # mistakes it for the live config.
      "r /var/lib/backrest/config/config.json"
    ];

    # A fixed path rather than the store path itself: the service's environment then
    # never changes with the config, so a config change reloads Backrest (reloadTriggers
    # below) instead of restarting it and killing a running backup.
    environment.etc."backrest/config.json".source = externalConfigChecked;

    system.checks = [ externalConfigChecked ];

    networking.firewall.allowedTCPPorts = lib.optionals cfg.openFirewall [ bindPort ];

    # Native systemd service, not a compose-stacks container: Backrest needs broad
    # read access across every stack's data directories, each owned by a different
    # container's own uid (postgres 999, jellyfin 33, peertube 999, ...) — running it
    # as root sidesteps bind-mounting every single directory with matching ownership
    # into a container for zero real isolation benefit. Matches this repo's existing
    # pragmatic-root precedent (virtualisation.libvirtd.qemu.runAsRoot in libvirtd.nix).
    # The sops file holding the repository passwords is the host's to add.
    systemd.services.backrest = {
      description = "Backrest (restic backup web UI and orchestrator)";
      after = [ "network-online.target" ];
      requires = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      # SIGHUP re-reads the external config. If the new file is invalid, Backrest logs
      # it and keeps the previous one; the build-time check above makes that unlikely.
      # A new Backrest package still restarts the service: ExecStart changes.
      reloadTriggers = [ externalConfig ];
      environment = {
        BACKREST_EXTERNAL_CONFIG = externalConfigPath;
        BACKREST_CONFIG = runtimeConfigPath;
        BACKREST_DATA = dataDir;
        BACKREST_PORT = cfg.bindAddress;
        # See the comment in paths.nix for why this matters beyond performance.
        HOME = dataDir;
      };
      serviceConfig = {
        ExecStart = "${pkgs.backrest}/bin/backrest";
        ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
        Restart = "on-failure";
      };
    };
  };
}
