{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.gaming;
in
{
  imports = [
    ./steam.nix
    ./heroic.nix
  ];

  options.gaming = {
    enable = lib.mkEnableOption "Gaming configuration" // {
      default = true;
    };
    user = lib.mkOption {
      default = "snyssen";
    };
    steam = {
      enable = lib.mkEnableOption "Steam client" // {
        default = true;
      };
      autostartBigPicture = lib.mkEnableOption "starting Steam in Big Picture mode at graphical login";
    };
    heroic = {
      enable = lib.mkEnableOption "Heroic Games Launcher" // {
        default = true;
      };
    };
    minecraft = {
      enable = lib.mkEnableOption "Minecraft" // {
        default = true;
      };
    };
    retroarch = {
      enable = lib.mkEnableOption "RetroArch" // {
        default = true;
      };
    };
    inputRemapper = {
      enable = lib.mkEnableOption "input-remapper, to remap and merge input devices (e.g. a split HOTAS) into one virtual gamepad";
    };
    extraPkgs = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
    };
  };

  config = lib.mkIf cfg.enable {
    programs.gamemode.enable = true;
    programs.gamescope.enable = true;

    # Presets are made per user in input-remapper-gtk and stored in
    # ~/.config/input-remapper-2/; they are autoloaded at login.
    services.input-remapper = {
      enable = cfg.inputRemapper.enable;
      # Drop the patch once upstream handles joystick (HOTAS) axes; see the patch header.
      package = pkgs.input-remapper.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./input-remapper-joystick-axes.patch ];
      });
    };

    environment.systemPackages =
      with pkgs;
      [ protontricks ]
      ++ cfg.extraPkgs
      ++ lib.lists.optional cfg.minecraft.enable prismlauncher
      ++ lib.lists.optional cfg.retroarch.enable (
        retroarch.withCores (
          cores: with cores; [
            beetle-psx-hw # PS1
            pcsx2 # PS2
          ]
        )
      );
  };
}
