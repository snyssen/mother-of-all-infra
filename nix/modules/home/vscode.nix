{
  config,
  pkgs,
  lib,
  osConfig,
  ...
}:
let
  cfg = config.vscode;
in
{
  options.vscode = {
    useUnstable = pkgs.lib.mkEnableOption "Use vscode from nixpkgs-unstable";
    gitlens.enable = pkgs.lib.mkEnableOption "GitLens extension";
  };

  config = {
    home.packages = with pkgs; [
      # Required by todo-tree extension
      ripgrep
    ];
    programs.vscode = {
      enable = true;
      package = if cfg.useUnstable then pkgs.unstable.vscode.fhs else pkgs.vscode.fhs;
      mutableExtensionsDir = false;
      profiles =
        let
          # Take from same nixpkgs as vscode itself as versions need to be aligned
          versionAlignedExtensions =
            if cfg.useUnstable then
              # nixpkgs-unstable dropped both on 2026-12-11: Copilot Chat now ships
              # inside VS Code itself and the standalone Copilot extension is deprecated.
              [ ]
            else
              [
                pkgs.vscode-extensions.github.copilot
                pkgs.vscode-extensions.github.copilot-chat
              ];
          gitExtensions =
            with pkgs.vscode-marketplace;
            if cfg.gitlens.enable then
              [
                eamodio.gitlens
                mhutchie.git-graph # Keeping it for now as I don't remember if gitlens provides the same functionality or not
              ]
            else
              [
                mk12.better-git-line-blame
                mhutchie.git-graph
              ];
          defaultExtensions =
            with pkgs.vscode-marketplace;
            [
              mkhl.direnv
              jnoortheen.nix-ide
              aaron-bond.better-comments
              streetsidesoftware.code-spell-checker

              oderwat.indent-rainbow
              pomdtr.excalidraw-editor
              yzhang.markdown-all-in-one
              davidanson.vscode-markdownlint
              yutengjing.open-in-external-app
              johnpapa.vscode-peacock
              gruntfuggly.todo-tree
              vscode-icons-team.vscode-icons
              skellock.just
              signageos.signageos-vscode-sops
              github.vscode-github-actions
              github.vscode-pull-request-github
              ms-azuretools.vscode-containers
              ms-vscode-remote.remote-containers
              ms-vscode-remote.remote-ssh
              mechatroner.rainbow-csv
            ]
            ++ versionAlignedExtensions
            ++ gitExtensions
            ++ lib.lists.optional osConfig.services.tailscale.enable pkgs.vscode-marketplace.tailscale.vscode-tailscale
            ++ lib.lists.optional (
              builtins.hasAttr "ai" osConfig && osConfig.ai.claude.enable
            ) pkgs.vscode-marketplace.anthropic.claude-code;
          defaultUserSettings = {
            "git.autofetch" = "all";
            "git.enableSmartCommit" = true;
            "git.confirmSync" = false;
            "editor.multiCursorModifier" = "ctrlCmd";
            "editor.formatOnSave" = true;
            "workbench.iconTheme" = "vscode-icons";
            "vsicons.dontShowNewVersionMessage" = true;
            "diffEditor.ignoreTrimWhitespace" = false;
            "workbench.editorAssociations" = {
              "*.md" = "vscode.markdown.preview.editor";
            };
            "files.associations" = {
              ".envrc.*" = "shellscript";
            };
            "chat.viewSessions.orientation" = "stacked";
            "chat.tools.urls.autoApprove" = {
              "https://search.nixos.org" = {
                "approveRequest" = true;
                "approveResponse" = false;
              };
              "https://nixos.org" = {
                "approveRequest" = true;
                "approveResponse" = true;
              };
            };
            "chat.tools.terminal.autoApprove" = {
              "dotnet build" = true;
              "dotnet test" = true;
            };
            "github.copilot.nextEditSuggestions.enabled" = true;
            "editor.inlineSuggest.minShowDelay" = 200;
            "remote.autoForwardPorts" = false;
            "remote.autoForwardPortsSource" = "hybrid";
            "resharper.region.region" = "Europe";
            "claudeCode.preferredLocation" = "panel";
            "json.schemaDownload.trustedDomains" = {
              "https://developer.microsoft.com/json-schemas/" = true;
              "https://docs.renovatebot.com/renovate-schema.json" = true;
              "https://json-schema.org/" = true;
              "https://json.schemastore.org/" = true;
              "https://raw.githubusercontent.com/devcontainers/spec/" = true;
              "https://raw.githubusercontent.com/googleapis/release-please/main/schemas/config.json" = true;
              "https://raw.githubusercontent.com/microsoft/vscode/" = true;
              "https://schemastore.azurewebsites.net/" = true;
              "https://spec.openapis.org/" = true;
              "https://www.schemastore.org/" = true;
            };
          };
          defaultKeybindings = [
            # Browser-like tab navigation, smth that should be the default let's be honest...
            {
              "key" = "ctrl+tab";
              "command" = "workbench.action.nextEditor";
            }
            {
              "key" = "ctrl+shift+tab";
              "command" = "workbench.action.previousEditor";
            }
            # Save all files
            {
              "key" = "ctrl+shift+s";
              "command" = "workbench.action.files.saveFiles";
            }
            # Copy lines up or down
            {
              "key" = "shift+alt+down";
              "command" = "editor.action.copyLinesDownAction";
              "when" = "editorTextFocus && !editorReadonly";
            }
            {
              "key" = "shift+alt+up";
              "command" = "editor.action.copyLinesUpAction";
              "when" = "editorTextFocus && !editorReadonly";
            }
            # Disable Ansible lightspeed hotkeys that conflict with VS Code defaults...
            {
              "key" = "tab";
              "command" = "-ansible.lightspeed.inlineSuggest.accept";
              "when" = "inlineSuggestionVisible && editorLangId == 'ansible'";
            }
            {
              "key" = "escape";
              "command" = "-ansible.lightspeed.inlineSuggest.hide";
              "when" = "inlineSuggestionVisible && editorLangId == 'ansible'";
            }
          ];
        in
        {
          default = {
            extensions = defaultExtensions;
            userSettings = defaultUserSettings;
            keybindings = defaultKeybindings;
          };
          ansible = {
            extensions =
              with pkgs.vscode-marketplace;
              [
                ms-python.python
                redhat.vscode-commons
                redhat.ansible
                redhat.vscode-yaml
                ms-azuretools.vscode-containers
                grafana.grafana-alloy
                timonwong.shellcheck
                bmalehorn.shell-syntax
                hashicorp.terraform
              ]
              ++ defaultExtensions;
            userSettings = lib.mkMerge [
              {
                "redhat.telemetry.enabled" = false;
                "yaml.disableSchemaDetection" = [
                  "**/.github/workflows/*.yml"
                  "**/.github/workflows/*.yaml"
                  "**/.gitea/workflows/*.yml"
                  "**/.gitea/workflows/*.yaml"
                  "**/.forgejo/workflows/*.yml"
                  "**/.forgejo/workflows/*.yaml"
                ];
              }
              defaultUserSettings
            ];
            keybindings = defaultKeybindings;
          };
          astro = {
            extensions =
              with pkgs.vscode-marketplace;
              [
                astro-build.astro-vscode
                dbaeumer.vscode-eslint
                whtouche.vscode-js-console-utils
                unifiedjs.vscode-mdx
                bradlc.vscode-tailwindcss
              ]
              ++ defaultExtensions;
            userSettings = defaultUserSettings;
            keybindings = defaultKeybindings;
          };
        };

    };
    stylix.targets.vscode.profileNames = [
      "default"
      "ansible"
      "astro"
    ];
  };
}
