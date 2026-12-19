{
  description = "A monorepo containing all of snyssen's infra";

  # Add all your dependencies here
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    blueprint.url = "github:numtide/blueprint";
    blueprint.inputs.nixpkgs.follows = "nixpkgs";

    home-manager.url = "github:nix-community/home-manager/release-26.11";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    nix-vscode-extensions.url = "github:nix-community/nix-vscode-extensions";
    nix-vscode-extensions.inputs.nixpkgs.follows = "nixpkgs";

    firefox-addons.url = "gitlab:rycee/nur-expressions?dir=pkgs/firefox-addons";
    firefox-addons.inputs.nixpkgs.follows = "nixpkgs";

    nixos-hardware.url = "github:nixos/nixos-hardware";
    nixos-hardware.inputs.nixpkgs.follows = "nixpkgs";

    stylix.url = "github:nix-community/stylix/release-26.11";
    stylix.inputs.nixpkgs.follows = "nixpkgs";

    # Use raw scheme files directly to avoid eval-time package realization.
    tinted-schemes = {
      url = "github:tinted-theming/schemes";
      flake = false;
    };

    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    nixcord.url = "github:FlameFlag/nixcord";
    nixcord.inputs.nixpkgs.follows = "nixpkgs";

    argunix.url = "git+https://codeberg.org/tfc/argunix";
    argunix.inputs.nixpkgs.follows = "nixpkgs";
    argunix.inputs.disko.follows = "disko";
    comin.url = "github:nlewo/comin";
    comin.inputs.nixpkgs.follows = "nixpkgs";
    # Not only to save a nixpkgs copy: unfollowed, treefmt-nix's own nixpkgs
    # (nixpkgs-unstable) takes the `nixpkgs` node name in flake.lock and pushes ours to
    # `nixpkgs_2`. Renovate resolves inputs by node name, so it then reads our nixpkgs as
    # a floating nixpkgs-unstable ref and never proposes the next NixOS release.
    comin.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";

    # Traefik plugin sources, pinned here so ingress's Traefik can load them from disk
    # instead of downloading them at startup — see the plugin note in
    # nix/hosts/ingress/traefik-configuration.nix. `flake = false` because this is a
    # plain Go source tree consumed as a store path, exactly like tinted-schemes above.
    # A flake input rather than fetchFromGitHub, so no hash to fix up by hand. The tag
    # is bumped by the regex custom manager in renovate.json5 (the nix manager alone
    # only re-locks the current tag); Nix re-locks the input itself after a bump.
    crowdsec-bouncer-traefik-plugin = {
      url = "github:maxlerebourg/crowdsec-bouncer-traefik-plugin/v1.8.4";
      flake = false;
    };
  };

  # Load the blueprint
  outputs =
    inputs:
    let
      flakeOutputs = inputs.blueprint {
        inherit inputs;
        prefix = "nix/";
        nixpkgs.config.allowUnfree = true;
        nixpkgs.overlays = [
          inputs.nix-vscode-extensions.overlays.default
          inputs.argunix.overlays.default
          (final: _: {
            # this allows you to access `pkgs.unstable` anywhere in your config
            unstable = import inputs.nixpkgs-unstable {
              inherit (final.stdenv.hostPlatform) system;
              inherit (final) config;
            };
          })
        ];
      };

      # Argunix already evaluates `nixosConfigurations` directly.
      # Dropping host-closure duplicates from `checks` reduces CI eval fan-out.
      pruneHostClosureChecks =
        checksForSystem:
        let
          namesToDrop = builtins.filter (name: builtins.match "^(nixos|darwin|system)-.*" name != null) (
            builtins.attrNames checksForSystem
          );
        in
        builtins.removeAttrs checksForSystem namesToDrop;
    in
    flakeOutputs
    // {
      checks = builtins.mapAttrs (_: pruneHostClosureChecks) flakeOutputs.checks;
    };
}
