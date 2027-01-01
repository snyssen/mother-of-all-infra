{ pkgs, config, ... }:
let
  user = config.services.jellyfin.user;
  home = config.users.users.${user}.home;
in
{
  config = {
    services.jellyfin = {
      enable = true; # Will be available on http://localhost:8096/
      openFirewall = false; # This is for local use
      # Runs as the desktop user so it can read media in their (0700) home directory.
      user = "snyssen";
      # Intel Quick Sync transcoding. Written to encoding.xml on first start only;
      # after that the dashboard owns it (see services.jellyfin.forceEncodingConfig).
      hardwareAcceleration = {
        enable = true;
        type = "qsv";
        device = "/dev/dri/renderD128";
      };
    };

    # Offline movie library: copy files here, then add it as a library in the dashboard.
    # (~/Videos listed too, else tmpfiles would create a missing parent as root.)
    systemd.tmpfiles.settings.jellyfinMedia =
      let
        dir = {
          d = {
            inherit user;
            group = config.users.users.${user}.group;
            mode = "0755";
          };
        };
      in
      {
        "${home}/Videos" = dir;
        "${home}/Videos/movies" = dir;
      };

    systemd.services.jellyfin.environment.LIBVA_DRIVER_NAME = "iHD"; # or i965 for older GPUs
    environment.sessionVariables = {
      LIBVA_DRIVER_NAME = "iHD";
    };

    hardware.graphics = {
      enable = true;

      extraPackages = with pkgs; [
        intel-ocl # Generic OpenCL support

        # For Broadwell and newer (ca. 2014+), use with LIBVA_DRIVER_NAME=iHD:
        intel-media-driver

        # For 13th gen and newer:
        intel-compute-runtime

        # For 11th gen and newer:
        vpl-gpu-rt
      ];
    };
  };
}
