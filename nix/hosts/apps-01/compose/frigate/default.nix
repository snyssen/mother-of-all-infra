{
  config,
  lib,
  pkgs,
  ...
}:
let
  composeFile = "${./.}/docker-compose.yaml";

  # The cameras. Adding or removing one is an entry here plus its two secrets in
  # data/frigate.yaml, under compose-stacks/frigate/cameras/<id>/{user,password}.
  #
  # The attribute name is the camera's id: Frigate's camera name, and with it the Home
  # Assistant entity ids (camera.<id>, switch.<id>_recordings…) and the recordings'
  # paths, so pick it once. Lowercase letters, digits and underscores. `name` is what
  # the UIs show. `host` is the camera's LAN address, reached over the LAN as
  # hypervisor-01's NFS mount is. `stream` (optional) is how its video is fetched,
  # "rtsp" (the default) or "flv": see `sources` in frigate-config.nix for which suits
  # which model. `ptz = true` (optional) connects Frigate to the camera over ONVIF (port
  # 8000, same credentials), for its pan/tilt/zoom controls, in Frigate's UI and in Home
  # Assistant's camera card; the camera must have ONVIF enabled. `settings` (optional) is
  # merged over the camera's generated config in frigate-config.nix, for anything one
  # camera does differently (objects, masks, zones, a profile override).
  cameras = {
    # Reolink E1-series E330, on Wi-Fi: RTSP only, its http-flv endpoint sends nothing.
    living_room = {
      name = "Living Room";
      host = "192.168.1.21";
      ptz = true;
    };
  };

  # A camera's credentials, as Frigate's `{FRIGATE_*}` placeholders see them.
  envVar = id: key: "FRIGATE_CAMERA_${lib.toUpper id}_${key}";
  secret = id: key: "compose-stacks/frigate/cameras/${id}/${key}";

  # Block-style YAML, not JSON. Frigate loads config.yml with ruamel's round-trip
  # loader, which keeps the style it read, and writes go2rtc's config from it in that
  # same style. JSON reads as flow style, which made it
  # `streams: {cam: [ffmpeg:http://…]}`, with the URLs left unquoted. go2rtc's parser
  # rejects that (`did not find expected ',' or ']'`), so it started with no streams.
  frigateConfig = (pkgs.formats.yaml { }).generate "frigate-config.yml" (
    import ./frigate-config.nix { inherit lib cameras envVar; }
  );

  # The container's environment, each value single-quoted: Compose reads those
  # literally, where it would expand a `$` in an unquoted or double-quoted one. A
  # value can therefore hold anything but a single quote.
  secretsEnv = "compose-frigate-secrets.env";
  secretLine = var: name: "${var}='${config.sops.placeholder.${name}}'";
in
{
  assertions = lib.concatLists (
    lib.mapAttrsToList (id: cam: [
      {
        assertion = builtins.match "[a-z0-9_]+" id != null;
        message = "frigate: camera id `${id}` must be lowercase letters, digits and underscores.";
      }
      {
        assertion = builtins.elem (cam.stream or "rtsp") [
          "rtsp"
          "flv"
        ];
        message = "frigate: camera `${id}`: stream must be \"rtsp\" or \"flv\".";
      }
    ]) cameras
  );

  systemd.tmpfiles.rules = [
    "d /var/lib/app-data/frigate 0755 root root -"
    "d /var/lib/app-data/frigate/config 0755 root root -"
  ];

  # Per camera, a user on the camera itself. Its password goes into the camera's stream
  # URL as is, so any character other than letters, digits and `-._~` must be stored
  # percent-encoded (`&` as %26, `#` as %23, and so on). The MQTT user is one on haos's
  # Mosquitto add-on.
  sops.secrets = {
    "compose-stacks/frigate/mqtt/user".sopsFile = ../../data/frigate.yaml;
    "compose-stacks/frigate/mqtt/password".sopsFile = ../../data/frigate.yaml;
  }
  // lib.concatMapAttrs (id: _: {
    ${secret id "user"}.sopsFile = ../../data/frigate.yaml;
    ${secret id "password"}.sopsFile = ../../data/frigate.yaml;
  }) cameras;

  # Handed to the container whole, through `env_file`, so a new camera needs no change
  # to docker-compose.yaml.
  sops.templates.${secretsEnv}.content = lib.concatLines (
    [
      (secretLine "FRIGATE_MQTT_USER" "compose-stacks/frigate/mqtt/user")
      (secretLine "FRIGATE_MQTT_PASSWORD" "compose-stacks/frigate/mqtt/password")
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (id: _: [
        (secretLine (envVar id "USER") (secret id "user"))
        (secretLine (envVar id "PASSWORD") (secret id "password"))
      ]) cameras
    )
  );

  # Frigate rewrites config.yml itself (edits saved from its UI, schema migrations), so
  # it can't be mounted read-only from the store. It is copied in before every start of
  # the stack instead, as streaming does for sabnzbd.ini: PartOf ties this to the stack,
  # so the repo's version always wins over edits made in the UI. Masks and zones drawn
  # in the UI therefore last until the next restart: copy their coordinates from the
  # UI's config editor into the camera's `settings` above to keep them.
  systemd.services.frigate-config = {
    description = "Install Frigate's configuration";
    before = [ "compose-frigate.service" ];
    requiredBy = [ "compose-frigate.service" ];
    partOf = [ "compose-frigate.service" ];
    restartTriggers = [ frigateConfig ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/install -m 0644 ${frigateConfig} /var/lib/app-data/frigate/config/config.yml";
    };
  };

  # /mnt/bulk subpaths can't go through ordinary tmpfiles rules, which run before the
  # NFS mount is up (see streaming-storage-dirs in compose/streaming).
  systemd.services.frigate-storage-dirs = {
    description = "Create the /mnt/bulk directory the frigate stack expects";
    after = [ "mnt-bulk.mount" ];
    requires = [ "mnt-bulk.mount" ];
    before = [ "compose-frigate.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/install -d -m 0750 -o 0 -g 0 /mnt/bulk/frigate";
    };
  };

  # LAN and tailnet only, never on ingress: Home Assistant reaches it from haos over
  # the LAN, and its integration proxies clips and snapshots to the phone app, so
  # Frigate needs no public route. No Authelia either: Frigate has its own login on
  # 8971 (as Jellyfin and ntfy have theirs), and Home Assistant's integration logs in
  # with a Frigate user, which Authelia's forwardAuth would block. Port 5000, which has
  # no login, is reached only over the Docker networks (Prometheus, Gatus).
  reverseProxy.dynamicConfig.frigate = ''
    http:
      routers:
        frigate:
          rule: "Host(`frigate.${config.domains.main}`)"
          entryPoints:
            - websecure
          service: frigate
          middlewares:
            - lan-whitelist
          tls:
            certResolver: le_main
      services:
        frigate:
          loadBalancer:
            servers:
              - url: "http://frigate:8971"
  '';

  # Recordings are not backed up: no Backrest plan covers /mnt/bulk/frigate (plans
  # list their paths, see ../../backrest.nix), and days-old camera footage isn't worth
  # the repo space. Nor is /var/lib/app-data/frigate: config.yml comes from this repo,
  # and the database is only the index of recordings that are not kept either.
  compose-stacks.stacks.frigate = {
    restartTriggers = [
      ../../data/frigate.yaml
      config.sops.templates.${secretsEnv}.content
      frigateConfig
    ];
    inherit composeFile;
    # Not secret: only where the secrets are, for docker-compose.yaml's `env_file`.
    environmentFile = pkgs.writeText "compose-frigate.env" ''
      FRIGATE_SECRETS_ENV_FILE=${config.sops.templates.${secretsEnv}.path}
    '';
    dockerNetworks = [
      "web"
      "monitoring"
    ];
    extraAfter = [
      "reverse-proxy-dynamic-config.service"
      "mnt-bulk.mount"
      "frigate-storage-dirs.service"
      "frigate-config.service"
    ];
  };
}
