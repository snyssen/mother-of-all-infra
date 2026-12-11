{ config, lib, ... }:
let
  cfg = config.traefik;
in
{
  options.traefik = {
    ping.enable = lib.mkEnableOption "the ping endpoint for health checks.";
    metrics = {
      enable = lib.mkEnableOption "Prometheus metrics, on a loopback-only entrypoint";
      port = lib.mkOption {
        type = lib.types.port;
        default = 8082;
        description = ''
          Port of the `metrics` entrypoint, bound to 127.0.0.1 only: the host's own
          Grafana Alloy scrapes it (see grafana-alloy.traefikMetrics) and pushes the
          series on, so nothing outside the host needs to reach it.
        '';
      };
    };
    letsencrypt = {
      email = lib.mkOption {
        default = "admin@snyssen.be";
      };
      challengeType = lib.mkOption {
        type = lib.types.enum [
          "http"
          "dns"
        ];
        default = "http";
      };
      dnsChallenge = {
        resolvers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "9.9.9.9" ];
        };
        apiKeyPath = lib.mkOption {
          description = ''
            Path to API key file for DNS challenge, REQUIRED if challengeType is "dns". Should be provided using a SOPS secret.
          '';
        };
        domains = lib.mkOption {
          default = [ "snyssen.be" ];
        };
      };
    };
    tcpEntrypoints = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            port = lib.mkOption {
              type = lib.types.port;
            };
          };
        }
      );
      default = { };
    };
    udpEntrypoints = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            port = lib.mkOption {
              type = lib.types.port;
            };
          };
        }
      );
      default = { };
    };
  };

  config =
    let
      overlappingNames = lib.lists.intersectLists (builtins.attrNames cfg.tcpEntrypoints) (
        builtins.attrNames cfg.udpEntrypoints
      );
    in
    {
      assertions = [
        {
          assertion = lib.lists.length overlappingNames == 0;
          message = "traefik: tcpEntrypoints and udpEntrypoints have overlapping names: '${lib.strings.concatStringsSep "', '" overlappingNames}'. Please use unique names for each entrypoint.";
        }
      ];

      systemd.services.traefik.environment = lib.mkIf (cfg.letsencrypt.challengeType == "dns") {
        DYNU_API_KEY_FILE = cfg.letsencrypt.dnsChallenge.apiKeyPath;
      };
      # Both logs go to stdout, so to the journal: journald's size cap is their
      # retention, and Alloy's journald collector ships them on to Loki as
      # {unit="traefik.service"} (docs/plans/retention.md, "Ingress Traefik logs"). They
      # used to be files under /var/log/traefik, which nothing rotated.
      #
      # No rate limit: journald's default (10,000 lines per 30 s per service) would drop
      # access log lines exactly when a scanner hammers the host, which is when they
      # matter.
      systemd.services.traefik.serviceConfig.LogRateLimitIntervalSec = 0;

      services.traefik = {
        enable = true;
        staticConfigOptions = {
          entrypoints = lib.mkMerge [
            {
              web = {
                address = ":80";
                asDefault = true;
                http.redirections.entrypoint = {
                  to = "websecure";
                  scheme = "https";
                };
              };

              websecure = {
                address = ":443";
                asDefault = true;
                http.tls.certResolver = "letsencrypt";
                http.tls.domains = lib.mkIf (cfg.letsencrypt.challengeType == "dns") (
                  lib.lists.map (domain: {
                    main = "${domain}";
                    sans = [ "*.${domain}" ];
                  }) cfg.letsencrypt.dnsChallenge.domains
                );
              };
            }
            # Not asDefault, so no router attaches to it by accident.
            (lib.mkIf cfg.metrics.enable {
              metrics.address = "127.0.0.1:${builtins.toString cfg.metrics.port}";
            })
            (builtins.mapAttrs (entrypointName: entrypoint: {
              address = ":${builtins.toString entrypoint.port}/tcp";
            }) cfg.tcpEntrypoints)
            (builtins.mapAttrs (entrypointName: entrypoint: {
              address = ":${builtins.toString entrypoint.port}/udp";
            }) cfg.udpEntrypoints)
          ];
          certificatesResolvers.letsencrypt.acme = lib.mkMerge [
            {
              email = cfg.letsencrypt.email;
              storage = "${config.services.traefik.dataDir}/acme.json";
            }
            (lib.mkIf (cfg.letsencrypt.challengeType == "http") {
              httpChallenge.entrypoint = "web";
            })
            (lib.mkIf (cfg.letsencrypt.challengeType == "dns") {
              dnsChallenge.provider = "dynu";
              dnsChallenge.resolvers = cfg.letsencrypt.dnsChallenge.resolvers;
            })
          ];
          api.dashboard = true;
          ping = lib.mkIf cfg.ping.enable {
            entryPoint = "websecure";
          };
          metrics.prometheus = lib.mkIf cfg.metrics.enable {
            entryPoint = "metrics";
            # Per-router series too, not just per entrypoint and service: one router per
            # proxied hostname, so this is what shows which public routes get traffic.
            addRoutersLabels = true;
            # Finer than the default 0.1/0.3/1.2/5 s, which cannot show a change of a few
            # tens of ms (e.g. the latency CrowdSec AppSec adds on ingress).
            buckets = [
              0.005
              0.01
              0.025
              0.05
              0.1
              0.25
              0.5
              1
              2.5
              5
            ];
          };
          # JSON for both: they share one stream, and `| json` tells them apart (access
          # lines have RouterName, Traefik's own lines level/msg).
          accesslog.format = "json";
          log = {
            level = "INFO";
            format = "json";
          };
        };
      };
    };
}
