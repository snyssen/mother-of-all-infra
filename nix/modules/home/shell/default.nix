{
  lib,
  osConfig,
  pkgs,
  ...
}:
{
  imports = [
    ./zsh.nix
    ./fish.nix
  ];

  config = {
    shell.zsh = lib.mkIf (osConfig.shell.default == "zsh") {
      enable = true;
      fzf.enable = lib.mkDefault true;
      intelli-shell.enable = lib.mkDefault false;
      direnv.enable = lib.mkDefault true;
      starship.enable = lib.mkDefault true;
      just.enable = lib.mkDefault true;
      dua.enable = lib.mkDefault true;
      zellij.enable = lib.mkDefault true;
      zellij.autoStart = lib.mkDefault false;
    };
    shell.fish = lib.mkIf (osConfig.shell.default == "fish") {
      enable = true;
      fzf.enable = lib.mkDefault true;
      intelli-shell.enable = lib.mkDefault false;
      direnv.enable = lib.mkDefault true;
      starship.enable = lib.mkDefault true;
      dua.enable = lib.mkDefault true;
      zellij.enable = lib.mkDefault true;
      zellij.autoStart = lib.mkDefault false;
    };
  };
}
