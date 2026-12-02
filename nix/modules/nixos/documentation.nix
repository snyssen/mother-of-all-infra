# Skip generating the NixOS and Home Manager manuals (`man configuration.nix`,
# `man home-configuration.nix`, `nixos-help`). Building them means rendering the
# description of every option of both module systems, which costs hundreds of MB per
# evaluation of a desktop host (more on hosts with specialisations, each of which
# re-evaluates everything) — and argunix evaluates every host on every PR. The
# options are searchable online (search.nixos.org, home-manager-options.extranix.com).
# Package man pages (`documentation.man`) are unaffected.
{ lib, options, ... }:
{
  config = {
    documentation.nixos.enable = false;
  }
  # Every host has Home Manager today; the guard only keeps this module importable
  # on one that doesn't.
  // lib.optionalAttrs (options ? home-manager) {
    home-manager.sharedModules = [
      {
        manual.manpages.enable = false;
        manual.html.enable = false;
        manual.json.enable = false;
      }
    ];
  };
}
