{
  lib,
  config,
  osConfig,
  pkgs,
  ...
}:
let
  cfg = config.shell.zsh;
in
{
  options.shell.zsh = {
    enable = lib.mkEnableOption "Zsh shell";
    atuin.enable = lib.mkEnableOption "atuin history manager";
    fzf.enable = lib.mkEnableOption "fzf history manager";
    intelli-shell.enable = lib.mkEnableOption "intelli-shell";
    direnv.enable = lib.mkEnableOption "direnv integration";
    starship.enable = lib.mkEnableOption "starship prompt";
    just.enable = lib.mkEnableOption "just command runner and completions";
    dua.enable = lib.mkEnableOption "dua-cli integration";
    zellij = {
      enable = lib.mkEnableOption "Zellij terminal multiplexer";
      autoStart = lib.mkEnableOption "starting Zellij automatically in every interactive shell, one session per terminal window that ends when the window closes";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages =
      [ ]
      ++ lib.lists.optional cfg.atuin.enable pkgs.atuin
      ++ lib.lists.optional cfg.just.enable pkgs.just
      ++ lib.lists.optional cfg.dua.enable pkgs.dua;

    programs.fzf = lib.mkIf cfg.fzf.enable {
      enable = true;
      enableZshIntegration = true;
    };

    programs.intelli-shell = lib.mkIf cfg.intelli-shell.enable {
      enable = true;
      enableZshIntegration = true;
      # settings = {};
      # shellHotkeys = {};
    };

    programs.direnv = lib.mkIf cfg.direnv.enable {
      enable = true;
      enableZshIntegration = true;
      nix-direnv.enable = true;
    };

    programs.zellij = lib.mkIf cfg.zellij.enable {
      enable = true;
      enableZshIntegration = cfg.zellij.autoStart;
      # Auto-started sessions are per window: closing the window quits the
      # session instead of detaching it, and quitting Zellij closes the window.
      exitShellOnExit = cfg.zellij.autoStart;
      settings = lib.mkIf cfg.zellij.autoStart {
        on_force_close = "quit";
      };
    };

    programs.starship = lib.mkIf cfg.starship.enable {
      enable = true;
      enableZshIntegration = true;
    };

    programs.zsh = {
      enable = true;
      autosuggestion.enable = true;
      autosuggestion.strategy = [
        "history"
        "completion"
      ];
      enableCompletion = true;
      syntaxHighlighting.enable = true;
      zsh-abbr = {
        enable = true;
        abbreviations = {
          cat = lib.mkIf config.programs.bat.enable "bat";
          vsc = lib.mkIf config.programs.vscode.enable "code";
          vscd = lib.mkIf config.programs.vscode.enable "code --diff";
          ts = lib.mkIf osConfig.services.tailscale.enable "tailscale";
          tsst = lib.mkIf osConfig.services.tailscale.enable "tailscale status";
          tssh = lib.mkIf osConfig.services.tailscale.enable "tailscale ssh";
        };
      };

      # orders from https://nix-community.github.io/home-manager/options.xhtml#opt-programs.zsh.initContent
      initContent =
        let
          envVars = lib.mkOrder 1000 ''
            EDITOR="code --wait"

            # Make word motions split on path/dash/dot separators.
            WORDCHARS="''${WORDCHARS//[-\/.]/}"
          '';
          keybindings = lib.mkOrder 1100 ''
            # zsh-autosuggestions maps forward-word as partial-accept.
            bindkey '^[[1;5C' forward-word
            bindkey '^[[1;5D' backward-word
            bindkey '^[[5C'   forward-word
            bindkey '^[[5D'   backward-word
            bindkey '^[[1;3C' forward-word
            bindkey '^[[1;3D' backward-word
            bindkey "$terminfo[kRIT]" forward-word
            bindkey "$terminfo[kLFT]" backward-word

            # Ctrl+Delete should delete the next word.
            bindkey '^[[3;5~' kill-word
            bindkey "$terminfo[kDC5]" kill-word
          '';
          atuin = lib.mkOrder 1500 ''
            eval "$(atuin init zsh)"
          '';
        in
        lib.mkMerge [
          envVars
          keybindings
          (lib.mkIf cfg.atuin.enable atuin)
        ];
    };
  };
}
