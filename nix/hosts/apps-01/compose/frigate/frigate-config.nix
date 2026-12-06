{
  lib,
  cameras,
  envVar,
}:
# Frigate's config.yml, as an attribute set rendered to block-style YAML by default.nix
# (not JSON: see the comment there). Written against Frigate 0.18's schema; the docs at the matching tag are the
# reference: https://github.com/blakeblackshear/frigate/tree/v0.18.3/docs/docs/configuration
#
# No secret appears here: Frigate substitutes `{FRIGATE_*}` placeholders from its
# environment at startup (the env file built in default.nix), in the places its docs
# allow it, go2rtc stream sources and the MQTT credentials included.
let
  # A Reolink camera's two streams, as go2rtc sources: `main` at full resolution, for
  # recording, and `sub` at low resolution, for detection. Two ways to fetch them, chosen
  # per camera (`stream` in default.nix):
  #
  # - rtsp: what every Reolink model serves, and the default. go2rtc reads it directly.
  # - flv: http-flv, which Frigate's docs recommend for wired Reolink cameras of 5 MP or
  #   less, whose RTSP server can drop out (see "Reolink Cameras" in
  #   camera_specific.md). Not every model serves it: the E1-series E330 (living_room)
  #   accepts the connection and then sends nothing, which go2rtc reports as
  #   `exec: timeout`.
  #
  # The audio is copied, and also offered as Opus for WebRTC live view.
  credentials = id: "{${envVar id "USER"}}:{${envVar id "PASSWORD"}}";
  sources =
    id: cam:
    {
      rtsp = {
        main = "rtsp://${credentials id}@${cam.host}:554/Preview_01_main";
        sub = "rtsp://${credentials id}@${cam.host}:554/Preview_01_sub";
      };
      flv =
        let
          flv =
            stream:
            "ffmpeg:http://${cam.host}/flv?port=1935&app=bcs&stream=channel0_${stream}.bcs"
            + "&user={${envVar id "USER"}}&password={${envVar id "PASSWORD"}}";
        in
        {
          main = "${flv "main"}#video=copy#audio=copy#audio=opus";
          sub = flv "ext";
        };
    }
    .${cam.stream or "rtsp"};

  # Every camera's config, before its own `settings` are merged over it.
  cameraConfig =
    id: cam:
    # Basic PTZ only: no Reolink camera has the ONVIF support Frigate's autotracking
    # needs (see "Does autotracking work with Reolink PTZ cameras?" in autotracking.md).
    lib.optionalAttrs (cam.ptz or false) {
      onvif = {
        host = cam.host;
        port = 8000;
        user = "{${envVar id "USER"}}";
        password = "{${envVar id "PASSWORD"}}";
      };
    }
    // {
      friendly_name = cam.name;
      ffmpeg.inputs = [
        {
          path = "rtsp://127.0.0.1:8554/${id}";
          input_args = "preset-rtsp-restream";
          roles = [ "record" ];
        }
        {
          path = "rtsp://127.0.0.1:8554/${id}_sub";
          input_args = "preset-rtsp-restream";
          roles = [ "detect" ];
        }
      ];
      # Frigate reads the detect resolution off the sub stream; 5 fps is its recommended
      # rate, plenty to track a person or a cat.
      detect = {
        enabled = true;
        fps = 5;
      };
      # Per camera, since Frigate defines profile overrides on each camera. At home only
      # the cat is worth keeping: only it raises alerts (people are us), and only alerts'
      # footage is kept, none for plain motion or for detections (people). Recording
      # itself stays on: Frigate sets up a camera's recording stream only at startup, and
      # only if its base config records, so a profile can't turn it back on later.
      # Away is the base config: motion and everyone tracked.
      profiles = {
        home = {
          record = {
            motion.days = 0;
            detections.retain.days = 0;
          };
          review.alerts.labels = [ "cat" ];
        };
        away = { };
      };
    };
in
{
  # The schema version this file is written for. Frigate migrates (and rewrites) the
  # config whenever this is behind its own, and default.nix installs a fresh copy on
  # every start, so a stale value means a migration on every start. When Renovate moves
  # Frigate to a new minor, check its release notes and bump this along with any
  # schema change.
  version = "0.18-0";

  # The Mosquitto add-on on haos, which Valetudo already uses. This is what carries the
  # Home Assistant integration's switches and the home/away profile below.
  mqtt = {
    enabled = true;
    host = "192.168.1.12";
    port = 1883;
    user = "{FRIGATE_MQTT_USER}";
    password = "{FRIGATE_MQTT_PASSWORD}";
  };

  # Traefik terminates TLS (see default.nix), so Frigate's own self-signed TLS on 8971
  # is off. Traefik is the only proxy in front of it; trusting the Docker pool lets
  # Frigate's login rate limiting see the real client address in X-Forwarded-For
  # instead of rate limiting Traefik itself.
  tls.enabled = false;
  auth.trusted_proxies = [ "172.16.0.0/12" ];

  # Renovate owns the version; no need for Frigate to check GitHub for updates.
  telemetry.version_check = false;

  # The iGPU passed through to this VM (see configuration.nix): VAAPI decoding, and
  # OpenVINO object detection with the model the image ships.
  ffmpeg.hwaccel_args = "preset-vaapi";
  detectors.ov = {
    type = "openvino";
    device = "GPU";
  };
  model = {
    width = 300;
    height = 300;
    input_tensor = "nhwc";
    input_pixel_format = "bgr";
    path = "/openvino-model/ssdlite_mobilenet_v2.xml";
    labelmap_path = "/openvino-model/coco_91cl_bkgr.txt";
  };

  # Kept: footage with motion for 3 days, and footage around tracked objects for longer
  # (alerts are review.alerts' labels; detections everything else tracked). Nothing is
  # recorded continuously. Frigate also deletes the oldest recordings on its own when
  # /media/frigate's filesystem (the bulk pool) gets close to full.
  record = {
    enabled = true;
    motion.days = 3;
    alerts.retain = {
      days = 30;
      mode = "motion";
    };
    detections.retain = {
      days = 14;
      mode = "motion";
    };
  };
  snapshots = {
    enabled = true;
    retain.default = 30;
  };

  # Indoor cameras: the cat is what is worth recording, and a person while we are away.
  objects.track = [
    "person"
    "cat"
  ];
  review.alerts.labels = [
    "person"
    "cat"
  ];

  # Home/away, switched at runtime (no restart) from Home Assistant: publish `home` or
  # `away` to `frigate/profile/set`. Frigate keeps the active profile across restarts
  # (in /config/.profiles). With no profile active, each camera's base settings apply,
  # the same as away.
  profiles = {
    home.friendly_name = "Home";
    away.friendly_name = "Away";
  };

  go2rtc.streams = lib.concatMapAttrs (id: cam: {
    ${id} = [
      (sources id cam).main
    ]
    # RTSP sources are read directly, so Opus for WebRTC comes from a second,
    # transcoding source on the same stream (flv's ffmpeg source does both at once).
    ++ lib.optional ((cam.stream or "rtsp") == "rtsp") "ffmpeg:${id}#audio=opus";
    "${id}_sub" = [ (sources id cam).sub ];
  }) cameras;

  cameras = lib.mapAttrs (
    id: cam: lib.recursiveUpdate (cameraConfig id cam) (cam.settings or { })
  ) cameras;
}
