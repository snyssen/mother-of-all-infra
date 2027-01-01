{ lib, config, ... }:
let
  cfg = config.grub;
in
{
  options.grub = {
    timeout = lib.mkOption {
      default = 5;
      description = ''
        Duration (in seconds) until grub boots in default menu item.
      '';
    };
  };

  config = {
    boot.loader = {
      timeout = cfg.timeout;
      # efi.canTouchEfiVariables = true;
      grub = {
        enable = true;
        # GRUB copies every generation's kernel + initrd onto the ESP (512M in our
        # disko layouts, ~75M each) and only prunes on bootloader install, after copying
        # the new ones; 3 matches nh clean --keep 3 and leaves room for that copy.
        configurationLimit = lib.mkDefault 3;
        device = "nodev";
        useOSProber = true;
        efiSupport = true;
        efiInstallAsRemovable = true;
      };
    };
  };
}
