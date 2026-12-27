{
  pkgs,
  lib,
  config,
  ...
}:
let
  cfg = config.gaming.steam;
  user = config.gaming.user;
in
{
  config = lib.mkIf cfg.enable {
    programs.steam = {
      enable = true;
      gamescopeSession.enable = true;
      remotePlay.openFirewall = true; # Open ports in the firewall for Steam Remote Play
      localNetworkGameTransfers.openFirewall = true; # Open ports in the firewall for Steam Local Network Game Transfers
      protontricks.enable = true;
    };
    environment = {
      systemPackages =
        with pkgs;
        [
          mangohud
          protonup-ng
        ]
        # COSMIC floats Steam by default: its built-in tiling exceptions contain
        # (appid: "", titles: ["Steam"]), and as these are unanchored regexes that matches
        # every window whose title contains "Steam". A custom exception with the same
        # appid/title and `enabled: false` switches that default off (the Steam Guard/login
        # dialog exception stays). Shipped as the system default of the custom list, so
        # cosmic-comp reads it while the user has none of their own; one made in COSMIC
        # Settings writes a user file that takes precedence over this one.
        ++ lib.optional config.services.desktopManager.cosmic.enable (
          writeTextDir "share/cosmic/com.system76.CosmicSettings.WindowRules/v1/tiling_exception_custom" ''
            [
                (appid: "", title: "Steam", enabled: false),
            ]
          ''
        );
      # For using protonup
      # Simply run "protonup" in a terminal and it will install the latest ProtonGE and integrate it with Steam
      # Steam will keep the version up to date afterward
      sessionVariables = {
        STEAM_EXTRA_COMPAT_TOOLS_PATHS = "/home/${user}/.steam/root/compatibilitytools.d";
      };
      # System-wide XDG autostart entry, run by the desktop session (e.g. cosmic-session) at login.
      # Untick Steam's own "Run Steam when my computer starts", or it launches a second time.
      etc."xdg/autostart/steam-bigpicture.desktop" = lib.mkIf cfg.autostartBigPicture {
        text = ''
          [Desktop Entry]
          Type=Application
          Name=Steam (Big Picture)
          Exec=${lib.getExe config.programs.steam.package} -bigpicture
          Icon=steam
          X-GNOME-Autostart-enabled=true
        '';
      };
    };
  };
}
