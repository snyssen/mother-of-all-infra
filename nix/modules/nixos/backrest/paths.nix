# Plain attrset, not a NixOS module — imported directly by service.nix and restore.nix
# so the two agree on these paths without either having to reach into the other.
#
# dataDir doubles as $HOME for everything that shells out to restic: systemd services
# get no $HOME, and without one restic cannot place its metadata cache. That is not
# just a slowdown — restic prints the "unable to open cache" warning as *plain text*
# before its --json output starts, which desyncs any JSON parsing downstream.
#
# externalConfigPath is the declarative config Nix renders (read-only, no secrets);
# runtimeConfigPath is the small file Backrest keeps for itself in external config
# mode. A new name rather than the old config.json: Backrest starts from a clean
# runtime file, and once it has written one it refuses to start without the external
# config, so that file must not be mistaken for the pre-1.15 config.
{
  dataDir = "/var/lib/backrest/data";
  externalConfigPath = "/etc/backrest/config.json";
  runtimeConfigPath = "/var/lib/backrest/config/runtime.json";
}
