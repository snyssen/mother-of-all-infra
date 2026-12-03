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
      # Auto-start is done by our own snippet in initContent below.
      enableZshIntegration = false;
      settings = lib.mkMerge [
        # Open the scrollback (Ctrl+s, then e) in VS Code. Zellij runs this as
        # a single program with the dump file as its argument, so --wait needs
        # a wrapper; --wait keeps the edit open until the VS Code tab closes.
        (lib.mkIf config.programs.vscode.enable {
          scrollback_editor = "${pkgs.writeShellScript "zellij-scrollback-editor" ''
            exec code --wait "$@"
          ''}";
        })
        (lib.mkIf cfg.zellij.autoStart { on_force_close = "quit"; })
      ];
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
          # One Zellij session per terminal window, deleted when the window
          # closes. on_force_close alone is not enough: when the terminal goes
          # away, the client can crash on the dead tty (EIO in stdin_pump)
          # before it tells the server to quit, leaving the session running.
          # So we name the session after this shell, and a detached watcher
          # force-deletes it once this shell is gone, however it ended (exit,
          # client crash, window closed). Same slot (200) as Home Manager's own
          # Zellij integration.
          zellijAutoStart =
            let
              zellij = lib.getExe config.programs.zellij.package;
            in
            lib.mkOrder 200 ''
              if [[ -z "$ZELLIJ" && -t 0 && -t 1 ]]; then
                _zellij_session="term-$$"
                ${zellij} delete-session --force "$_zellij_session" &>/dev/null
                ${pkgs.util-linux}/bin/setsid -f ${pkgs.bash}/bin/sh -c \
                  '${pkgs.coreutils}/bin/tail --pid="$1" -f /dev/null; ${zellij} delete-session --force "$2"' \
                  _ $$ "$_zellij_session" </dev/null &>/dev/null
                ${zellij} --session "$_zellij_session"
                exit
              fi
            '';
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
          (lib.mkIf (cfg.zellij.enable && cfg.zellij.autoStart) zellijAutoStart)
          envVars
          keybindings
          (lib.mkIf cfg.atuin.enable atuin)
        ];
    };
  };
}
