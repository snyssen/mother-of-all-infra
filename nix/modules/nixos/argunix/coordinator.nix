{
  config,
  lib,
  pkgs,
  flake,
  ...
}:
let
  cfg = config.argunix.coordinator;
in
{
  imports = [
    flake.inputs.argunix.nixosModules.default
  ];

  options = {
    argunix.coordinator = {
      enable = lib.mkEnableOption "Argunix coordinator configuration";
      api = {
        listenIp = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
        };
        listenPort = lib.mkOption {
          type = lib.types.int;
          default = 8080;
        };
        openFirewall = lib.mkOption {
          type = lib.types.bool;
          default =
            config.argunix.coordinator.api.listenIp == "0.0.0.0"
            || config.argunix.coordinator.api.listenIp == "[::]";
        };
        externalUrl = lib.mkOption {
          type = lib.types.str;
          default = "https://argunix.snyssen.be";
        };
      };
      builderEnrollment = {
        listenIp = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
        };
        listenPort = lib.mkOption {
          type = lib.types.int;
          default = 45678;
        };
        openFirewall = lib.mkOption {
          type = lib.types.bool;
          default =
            config.argunix.coordinator.builderEnrollment.listenIp == "0.0.0.0"
            || config.argunix.coordinator.builderEnrollment.listenIp == "[::]";
        };
        tokenFile = lib.mkOption {
          type = lib.types.path;
          default = "/run/secrets/argunix/builder_enrollment/token";
        };
      };
      forges = {
        github = {
          enable = lib.mkEnableOption "GitHub integration" // {
            default = true;
          };
          tokenFile = lib.mkOption {
            type = lib.types.path;
            default = "/run/secrets/argunix/forges/github/token";
          };
          repos = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  pr_allowlist = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ "renovate[bot]" ];
                  };
                  watched_branches = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ "main" ];
                  };
                };
              }
            );
          };
        };
      };
      caches = {
        cache_snyssen_be = {
          enable = lib.mkEnableOption "Self-hosted S3 cache" // {
            default = true;
          };
          push_url = lib.mkOption {
            type = lib.types.str;
            default = "s3://cache?endpoint=https://s3.snyssen.be&region=home";
          };
          public_url = lib.mkOption {
            type = lib.types.str;
            default = "https://cache.snyssen.be";
          };
          public_key = lib.mkOption {
            type = lib.types.str;
            default = "cache.snyssen.be:YbGmg46EztCHAFVaMztDfW/tuSuqVjLlYeG67R3VhGY=";
          };
          signing_key_file = lib.mkOption {
            type = lib.types.path;
            default = "/run/secrets/argunix/caches/cache_snyssen_be/signing_key";
          };
        };
      };
      environmentFile = {
        enable =
          lib.mkEnableOption "Environment file for Argunix service, mainly used to provide s3 credentials"
          // {
            default = true;
          };
        path = lib.mkOption {
          type = lib.types.path;
          default = "/run/secrets/argunix/caches/cache_snyssen_be/s3_credentials";
        };
      };
    };
  };

  config = lib.mkIf cfg.enable {
    services.argunix = {
      enable = true;
      listen = "${cfg.api.listenIp}:${toString cfg.api.listenPort}";
      settings = {
        external_url = cfg.api.externalUrl;
        builder_enrollment = {
          listen = "${cfg.builderEnrollment.listenIp}:${toString cfg.builderEnrollment.listenPort}";
          token_path = cfg.builderEnrollment.tokenFile;
        };
        forges.github = lib.mkIf cfg.forges.github.enable {
          kind = "github";
          web_url = "https://github.com";
          token_path = cfg.forges.github.tokenFile;
          repos = cfg.forges.github.repos;
        };
        binary_caches =
          [ ]
          ++ lib.lists.optional cfg.caches.cache_snyssen_be.enable {
            push_url = cfg.caches.cache_snyssen_be.push_url;
            public_url = cfg.caches.cache_snyssen_be.public_url;
            public_key = cfg.caches.cache_snyssen_be.public_key;
            signing_key_path = cfg.caches.cache_snyssen_be.signing_key_file;
          };
        eval = {
          timeout_seconds = 3600;
          # Without these, argunix sizes the nix-eval-jobs pool as if it owned the host
          # (RAM minus 1.5 GiB, one worker per CPU): ~46 GB on apps-01, on top of its
          # ~26 GB of services. That OOMed prod on 2026-11-23.
          #
          # memory_max is NOT a ceiling: argunix only splits it into a per-worker
          # `--max-memory-size`, which nix-eval-jobs checks *between* jobs. One job here
          # is a whole NixOS host, so a worker's peak is what it carried over (< the
          # per-worker limit) plus one host. Hosts are far from equal, because every
          # specialisation is a full second NixOS + Home Manager eval. Measured
          # 2026-12-02, after trimming specialisations and the manuals: servers ~0.7 GB,
          # sninful 1.2, gaming 1.6, blackfog and purplehaze 2.7 (1 spec each; they
          # were 4.5 and 5.7 GB with 2-3 specs). With 4 workers a normal eval already
          # peaked at ~10.5 GB, and PRs that move flake.lock went past the unit's old
          # MemoryHigh and livelocked until the eval timeout (evals 242, 244, 252, 257,
          # 259). 2 workers x 3 GiB carry-over keeps even blackfog + purplehaze at once
          # under MemoryMax below; eval time is bounded by purplehaze (~1.5 min) anyway.
          memory_max = lib.mkDefault "6G";
          workers = lib.mkDefault 2;
        };
      };
    };

    networking.firewall.allowedTCPPorts =
      [ ]
      ++ lib.lists.optional cfg.api.openFirewall cfg.api.listenPort
      ++ lib.lists.optional cfg.builderEnrollment.openFirewall cfg.builderEnrollment.listenPort;

    systemd.services.argunix = {
      environment = {
        RUST_LOG = "argunix=debug,argunix_daemon=debug,warn";
        RUST_BACKTRACE = "1";
      };
      serviceConfig = {
        EnvironmentFile = lib.mkIf cfg.caches.cache_snyssen_be.enable cfg.environmentFile.path;
        # Backstop for the eval budget above: nix-eval-jobs runs inside this unit, so if
        # the budget is ever wrong, the kernel kills here, not in prod.
        #
        # No MemoryHigh on purpose: crossing it throttles the whole cgroup instead of
        # killing anything, so an oversized eval sat in reclaim for the full eval timeout
        # while the daemon's own SQLite queries took minutes. A hard MemoryMax fails fast.
        MemoryMax = lib.mkDefault "16G";
        OOMScoreAdjust = lib.mkDefault 500;
        # The OOM victim is the biggest process, i.e. an eval worker: let that fail the
        # eval rather than have systemd's default (stop) take the whole daemon down.
        OOMPolicy = lib.mkDefault "continue";
      };
    };
  };
}
